#if APP_STORE
import StoreKit
import SwiftUI
import PulseCore

@MainActor final class StorePurchases: ObservableObject {
    static let products = ["com.chimebar.mac.pro.year", "com.chimebar.mac.pro.month"]
    @Published var offers: [Product] = []
    @Published private(set) var offerError: String?
    @Published var busy = false
    @Published var message: String?
    private var listener: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var identity: UUID?
    private var submitting: Set<UInt64> = []

    func start(_ controller: Controller) {
        listener?.cancel()
        retry?.cancel()
        identity = nil
        offerError = nil
        message = nil
        offers = []
        guard let account = controller.collectorAccess else { return }
        listener = Task { [weak self, weak controller] in
            for await result in StoreKit.Transaction.updates {
                guard let self, let controller, !Task.isCancelled else { return }
                await self.verify(result, controller: controller, account: account)
            }
        }
        retry = Task { [weak self, weak controller] in
            guard let self, let controller else { return }
            for await result in StoreKit.Transaction.currentEntitlements {
                guard !Task.isCancelled else { return }
                await verify(result, controller: controller, account: account)
            }
        }
    }

    func load() async {
        offerError = nil
        do {
            let products = try await Product.products(for: Self.products)
            guard !Task.isCancelled else { return }
            offers = Self.products.compactMap { id in products.first { $0.id == id && $0.type == .autoRenewable } }
            if offers.isEmpty { offerError = "Subscriptions aren’t available in this storefront yet." }
        } catch {
            guard !Task.isCancelled else { return }
            offers = []
            offerError = "Couldn’t load App Store prices. Try again."
        }
    }

    func purchase(_ product: Product, controller: Controller) async {
        guard !busy, let account = controller.collectorAccess else { return }
        busy = true
        defer { busy = false }
        message = nil
        do {
            let token = try await account.purchaseIdentity()
            guard controller.collectorAccess?.deviceID == account.deviceID else { return }
            identity = token
            switch try await product.purchase(options: [.appAccountToken(token)]) {
            case .success(let result): await verify(result, controller: controller, account: account)
            case .pending: message = "Waiting for purchase approval."
            case .userCancelled: break
            @unknown default: message = "Check your subscription in the App Store."
            }
        } catch { message = "Couldn’t start the purchase. Check your account and try again." }
    }

    func restore(_ controller: Controller) async {
        guard !busy, let account = controller.collectorAccess else { return }
        busy = true
        defer { busy = false }
        do {
            try await AppStore.sync()
            message = "No active Chimebar subscription found."
            for await result in StoreKit.Transaction.currentEntitlements {
                await verify(result, controller: controller, account: account)
            }
            controller.checkDevices()
        } catch { message = "Couldn’t restore purchases. Check your Apple Account." }
    }

    private func verify(_ result: VerificationResult<StoreKit.Transaction>, controller: Controller, account: AccountAccess) async {
        guard case .verified(let purchase) = result else { message = "Apple couldn’t verify the transaction."; return }
        guard Self.products.contains(purchase.productID), controller.collectorAccess?.deviceID == account.deviceID,
              submitting.insert(purchase.id).inserted else { return }
        defer { submitting.remove(purchase.id) }
        do {
            if identity == nil {
                let value = try await account.purchaseIdentity()
                guard controller.collectorAccess?.deviceID == account.deviceID else { return }
                identity = value
            }
            guard let identity, purchase.appAccountToken == identity else {
                message = "Sign in to the original Chimebar account to restore this subscription."
                return
            }
            let plan = try await account.verifyPurchase(purchase.id)
            guard controller.collectorAccess?.deviceID == account.deviceID else { return }
            await purchase.finish()
            message = plan.syncPaused ? "This subscription is no longer active." : nil
            controller.checkDevices()
        } catch { message = "Couldn’t confirm access yet. Use Restore Purchases to retry." }
    }
}

struct PlanView: View {
    @ObservedObject var controller: Controller
    let machines: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProHeader(status: controller.plan?.state == .owner ? "Lifetime" : nil)
            if controller.signedIn && controller.plan?.state == .owner {
                Text("Your account includes lifetime Pro access. No payment or renewal is required.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage Machines", action: machines).buttonStyle(PulseAction(primary: true))
            } else if controller.signedIn {
                StoreOffers(controller: controller, store: controller.storePurchases)
            } else {
                Text("Local monitoring is free. Sign in to share activity across devices or restore a subscription.")
                Button("Sign In…", action: controller.showAccount).buttonStyle(PulseAction(primary: true))
            }
            HStack {
                Link("Privacy", destination: URL(string: "https://chimebar.com/privacy.html")!)
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
            }.font(.callout)
        }
    }
}

private struct StoreOffers: View {
    @ObservedObject var controller: Controller
    @ObservedObject var store: StorePurchases
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let plan = controller.plan {
                if plan.showsStoreOffers {
                    ForEach(store.offers, id: \.id) { product in
                        HStack {
                            Text(product.id.hasSuffix(".year") ? "Annual" : "Monthly").fontWeight(.semibold)
                            Spacer()
                            Button("Subscribe · " + product.displayPrice + (product.id.hasSuffix(".year") ? " / year" : " / month")) {
                                Task { await store.purchase(product, controller: controller) }
                            }.buttonStyle(PulseAction(primary: true))
                        }
                    }
                    if let error = store.offerError {
                        Text(error).font(.callout).foregroundStyle(.secondary)
                    } else if !store.offers.isEmpty {
                        Text("Your Apple Account is charged at confirmation. Subscriptions renew automatically unless canceled at least 24 hours before the next billing date.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else if plan.syncPaused {
                    Text("Sync is paused. Check the account you used to subscribe.")
                } else {
                    Text("Pro is active. Your approved machines can sync.")
                }
            } else {
                Text(controller.planError ?? "Checking your plan…")
                Button("Refresh", action: controller.checkDevices)
            }
            if let message = store.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("Restore Purchases") { Task { await store.restore(controller) } }.buttonStyle(PulseAction())
                Link("Manage Subscriptions", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                if store.busy { ProgressView().controlSize(.small) }
            }
        }
        .disabled(store.busy)
        .task(id: controller.plan?.showsStoreOffers) {
            if controller.plan?.showsStoreOffers == true { await store.load() }
        }
    }
}
#endif
