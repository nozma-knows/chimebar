#if APP_STORE
import StoreKit
import SwiftUI
import PulseCore

@MainActor final class StorePurchases: ObservableObject {
    static let products = ["com.chimebar.mac.pro.year", "com.chimebar.mac.pro.month"]
    struct Offer: Identifiable {
        let id: String
        let displayPrice: String
        var annual: Bool { id.hasSuffix(".year") }
    }
    @Published var offers: [Offer] = []
    private var productsByID: [String: Product] = [:]
    @Published private(set) var offerError: String?
    @Published var busy = false
    @Published var message: String?
    private var listener: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var identity: UUID?
    private var submitting: [UInt64: Task<Verification, Never>] = [:]
    private var session = UUID()

    enum Verification: Equatable {
        case active, inactive, wrongAccount, unverified, unavailable, ignored

        var explanation: String? {
            switch self {
            case .active, .ignored: return nil
            case .inactive: return "This subscription is no longer active."
            case .wrongAccount: return "Sign in to the original Chimebar account to restore this subscription."
            case .unverified: return "Apple couldn’t verify the transaction."
            case .unavailable: return "Couldn’t confirm access yet. Use Restore Purchases to retry."
            }
        }

        static func restoreMessage(_ results: [Self]) -> String {
            if results.contains(.active) { return "Purchases restored. Pro is active." }
            return results.compactMap(\.explanation).first ?? "No active Chimebar subscription found."
        }
    }

    func start(_ controller: Controller) {
        listener?.cancel()
        retry?.cancel()
        session = UUID()
        busy = false
        for task in submitting.values { task.cancel() }
        submitting.removeAll()
        identity = nil
        offerError = nil
        message = nil
        offers = []
        productsByID = [:]
        guard let account = controller.collectorAccess else { return }
        listener = Task { [weak self, weak controller] in
            for await result in StoreKit.Transaction.updates {
                guard let self, let controller, !Task.isCancelled else { return }
                let outcome = await self.verify(result, controller: controller, account: account)
                if !Task.isCancelled, !self.busy, outcome != .ignored { self.message = outcome.explanation }
            }
        }
        retry = Task { [weak self, weak controller] in
            guard let self, let controller else { return }
            // StoreKit can redeliver an interrupted purchase through both sequences.
            var checked: Set<UInt64> = []
            for await result in StoreKit.Transaction.currentEntitlements {
                guard !Task.isCancelled else { return }
                if case .verified(let purchase) = result { checked.insert(purchase.id) }
                _ = await verify(result, controller: controller, account: account)
            }
            for await result in StoreKit.Transaction.unfinished {
                guard !Task.isCancelled else { return }
                if case .verified(let purchase) = result, checked.contains(purchase.id) { continue }
                _ = await verify(result, controller: controller, account: account)
            }
        }
    }

    func load() async {
        let current = session
        offerError = nil
        do {
            let products = try await Product.products(for: Self.products)
            guard !Task.isCancelled, session == current else { return }
            productsByID = Dictionary(uniqueKeysWithValues: products.filter { $0.type == .autoRenewable }.map { ($0.id, $0) })
            offers = Self.products.compactMap { id in
                productsByID[id].map { Offer(id: id, displayPrice: $0.displayPrice) }
            }
            if offers.isEmpty { offerError = "Subscriptions aren’t available in this storefront yet." }
        } catch {
            guard !Task.isCancelled, session == current else { return }
            offers = []
            offerError = "Couldn’t load App Store prices. Try again."
        }
    }

    func purchase(_ offer: Offer, controller: Controller) async {
        guard !busy, controller.plan?.showsStoreOffers == true, let account = controller.collectorAccess,
              let product = productsByID[offer.id], product.displayPrice == offer.displayPrice else { return }
        let current = session
        busy = true
        defer { if session == current { busy = false } }
        message = nil
        do {
            let token = try await account.purchaseIdentity()
            guard current == session, controller.plan?.showsStoreOffers == true else { return }
            identity = token
            let outcome = try await product.purchase(options: [.appAccountToken(token)])
            guard current == session else { return }
            switch outcome {
            case .success(let result):
                let verification = await verify(result, controller: controller, account: account)
                if current == session { message = verification.explanation }
            case .pending: message = "Waiting for purchase approval."
            case .userCancelled: break
            @unknown default: message = "Check your subscription in the App Store."
            }
        } catch {
            if current == session { message = "Couldn’t start the purchase. Check your account and try again." }
        }
    }

    func restore(_ controller: Controller) async {
        guard !busy, let account = controller.collectorAccess else { return }
        let current = session
        busy = true
        message = "Checking your App Store purchases…"
        defer { if current == session { busy = false } }
        do {
            try await AppStore.sync()
            var results: [Verification] = []
            for await result in StoreKit.Transaction.currentEntitlements {
                guard current == session else { return }
                results.append(await verify(result, controller: controller, account: account))
            }
            guard current == session else { return }
            message = Verification.restoreMessage(results)
            controller.checkDevices()
        } catch {
            if current == session { message = "Couldn’t restore purchases. Check your Apple Account." }
        }
    }

    private func verify(_ result: VerificationResult<StoreKit.Transaction>, controller: Controller,
                        account: AccountAccess) async -> Verification {
        guard case .verified(let purchase) = result else { return .unverified }
        guard Self.products.contains(purchase.productID), controller.collectorAccess?.deviceID == account.deviceID
        else { return .ignored }
        // The purchase sheet, updates and a manual restore can report the same transaction.
        if let pending = submitting[purchase.id] { return await pending.value }
        let current = session
        let task = Task<Verification, Never> {
            do {
                guard current == session else { return .ignored }
                if identity == nil {
                    let value = try await account.purchaseIdentity()
                    guard current == session else { return .ignored }
                    identity = value
                }
                guard let identity, purchase.appAccountToken == identity else { return .wrongAccount }
                let plan = try await account.verifyPurchase(purchase.id)
                guard current == session else { return .ignored }
                // Beta and lifetime access do not prove that Apple verified this purchase.
                guard plan.state == .pro || plan.state == .expired else { return .unavailable }
                controller.acceptVerifiedPlan(plan)
                await purchase.finish()
                return plan.state == .pro ? .active : .inactive
            } catch { return .unavailable }
        }
        submitting[purchase.id] = task
        let outcome = await task.value
        guard current == session else { return .ignored }
        submitting[purchase.id] = nil
        return outcome
    }
}

struct PlanView: View {
    @ObservedObject var controller: Controller
    let machines: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProHeader(status: controller.plan?.state == .owner ? "Lifetime" : nil)
            if controller.plan?.state == .owner {
                Text("Your account includes lifetime Pro access. No payment or renewal is required.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage Machines", action: machines).buttonStyle(PulseAction(primary: true))
            } else if controller.signedIn || controller.plan != nil {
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
                    if !store.offers.isEmpty {
                        SettingsGroup {
                            ForEach(store.offers) { offer in
                                if offer.id != store.offers.first?.id { Divider() }
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(offer.annual ? "Annual" : "Monthly").fontWeight(.semibold)
                                        Text(offer.annual ? "Billed once a year" : "Billed every month")
                                            .font(.callout).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(offer.displayPrice).font(.headline).monospacedDigit()
                                    Button("Subscribe") {
                                        Task { await store.purchase(offer, controller: controller) }
                                    }.buttonStyle(PulseAction(primary: offer.annual))
                                        .accessibilityLabel("Subscribe for \(offer.displayPrice) per \(offer.annual ? "year" : "month")")
                                }
                            }
                        }
                        Text("Apple charges your account at confirmation. Subscriptions renew automatically unless canceled at least 24 hours before renewal. Local monitoring stays free.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else if let error = store.offerError {
                        HStack {
                            Text(error).font(.callout).foregroundStyle(.secondary)
                            Button("Retry") { Task { await store.load() } }.buttonStyle(PulseAction())
                        }
                    } else {
                        ProgressView("Loading App Store prices…").controlSize(.small)
                    }
                } else if plan.state == .beta {
                    Text("Sync is included during the free beta. No payment is required.")
                } else if plan.syncPaused {
                    Text("Sync is paused. Check the account you used to subscribe.")
                } else {
                    Text("Pro is active. Your approved machines can sync.")
                    if let date = plan.endDate {
                        Label(plan.ending == true
                              ? "Access ends \(date.formatted(date: .long, time: .omitted))"
                              : "Current period ends \(date.formatted(date: .long, time: .omitted))",
                              systemImage: "calendar")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(controller.planError ?? "Checking your plan…")
                Button("Refresh", action: controller.checkDevices)
            }
            if let error = controller.planError, controller.plan != nil {
                HStack {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("Retry", action: controller.checkDevices).buttonStyle(PulseAction())
                }
            }
            if let message = store.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            if let plan = controller.plan, plan.state != .beta {
                HStack {
                    Button("Restore Purchases") { Task { await store.restore(controller) } }.buttonStyle(PulseAction())
                    Link("Manage Subscriptions", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                    if store.busy { ProgressView().controlSize(.small) }
                }
            }
        }
        .disabled(store.busy)
        .task(id: controller.plan?.showsStoreOffers) {
            if controller.signedIn && controller.plan?.showsStoreOffers == true { await store.load() }
        }
    }
}
#endif
