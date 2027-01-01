#if !APP_STORE
import AppKit
import SwiftUI
import PulseCore

// Only load payment details while the signed-in Mac is displaying a paid plan.
struct BillingView: View {
    @ObservedObject var controller: Controller
    let plan: AccountPlan
    @State private var details: BillingDetails?
    @State private var failed = false
    @State private var revision = 0
    @State private var lastLoad = Date.distantPast

    var body: some View {
        BillingSummary(plan: plan, details: details, failed: failed, busy: controller.billingBusy,
                       refresh: refresh, perform: controller.billing)
            .task(id: revision) {
                guard let access = controller.collectorAccess else { return }
                lastLoad = Date()
                do {
                    let next = try await access.billingDetails()
                    guard !Task.isCancelled else { return }
                    details = next
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    details = nil
                    failed = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if Date().timeIntervalSince(lastLoad) > 3 { revision += 1 }
            }
    }

    private func refresh() {
        controller.checkDevices()
        revision += 1
    }
}

struct BillingSummary: View {
    let plan: AccountPlan
    let details: BillingDetails?
    let failed: Bool
    let busy: Bool
    let refresh: () -> Void
    let perform: (BillingAction) -> Void
    @State private var showHistory = false
    @Environment(\.colorScheme) private var scheme

    private var tint: Color { scheme == .dark ? mint : Color(red: 0, green: 0.42, blue: 0.34) }
    private var payment: Bool { plan.state == .payment }
    private var ending: Bool { plan.ending == true }
    private var status: String { payment ? "Payment due" : ending ? "Ending" : "Active" }
    private var subtitle: String {
        if payment { return "Review your payment to resume sync." }
        let period = plan.interval == "year" ? ProInterval.annual : .monthly
        let price = "\(period.amount) / \(period.cadence)"
        guard let date = plan.endDate?.formatted(date: .abbreviated, time: .omitted) else { return price }
        return price + (ending ? "   ·   Ends " : "   ·   Renews ") + date
    }
    private var latest: String {
        guard let invoice = details?.invoices.first else { return "No recent invoices" }
        return "\(invoice.amount) \(invoice.paid ? "paid" : "due")  ·  \(invoice.date.formatted(date: .abbreviated, time: .omitted))"
    }

    var body: some View {
        VStack(spacing: 14) {
            ProHeader(status: status, attention: payment || ending, detail: subtitle)
            VStack(spacing: 0) {
                row("creditcard", "Payment method", details?.card?.label ?? "Managed by Stripe") {
                    // The Stripe update flow sets the customer's default. A subscription may have its own override.
                    if details?.card?.subscriptionDefault == true {
                        external("Add card", .payment)
                            .help("Add a card to your Stripe account. To change the card for this plan, use More billing options.")
                    } else {
                        external("Update", .payment)
                    }
                }
                Divider().padding(.leading, 50)
                row("doc.text", "Invoices", latest) {
                    if let invoices = details?.invoices, invoices.count == 1, let link = invoices.first?.link {
                        Button { NSWorkspace.shared.open(link) } label: {
                            HStack(spacing: 4) {
                                Text(invoices.first?.paid == true ? "View invoice" : "Review payment")
                                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
                            }
                        }.help("Open invoice in Stripe").clickable()
                    } else if let details, !details.invoices.isEmpty {
                        Button("View history") { showHistory = true }.clickable()
                    } else if failed || details != nil {
                        external("All invoices", .portal)
                    }
                }
            }
            .disabled(details == nil && !failed)
            .padding(.horizontal, 6)
            .overlay(alignment: .bottom) { Divider() }
            HStack(spacing: 12) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                        .help("Refresh billing details").accessibilityLabel("Refresh billing details").clickable()
                }
                external("More billing options", .portal)
                Spacer()
                if !ending {
                    Button("Cancel subscription…") { perform(.cancel) }
                        .help("Review cancellation in Stripe before confirming").clickable()
                }
            }.buttonStyle(.plain).font(.callout).foregroundStyle(.primary.opacity(0.72)).padding(.horizontal, 5)
        }
        .sheet(isPresented: $showHistory) {
            VStack(spacing: 16) {
                HStack {
                    Text("Recent invoices").font(.title3.bold())
                    Spacer()
                    Button("Done") { showHistory = false }.keyboardShortcut(.defaultAction)
                        .buttonStyle(PulseAction(primary: true))
                }
                Divider()
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(Array((details?.invoices ?? []).enumerated()), id: \.offset) { _, invoice in
                            HStack {
                                Text(invoice.date.formatted(date: .abbreviated, time: .omitted))
                                Spacer()
                                Text(invoice.amount).monospacedDigit()
                                Text(invoice.paid ? "Paid" : "Due").foregroundStyle(invoice.paid ? tint : .primary)
                                    .fontWeight(.medium).frame(width: 44)
                                if let url = invoice.link {
                                    Link("Open ↗", destination: url).clickable().accessibilityLabel("Open invoice in Stripe")
                                } else {
                                    Text("—").frame(width: 48)
                                }
                            }.frame(height: 23)
                        }
                    }
                }.frame(height: CGFloat(min(6, max(1, details?.invoices.count ?? 0))) * 37)
                HStack {
                    Spacer()
                    Button("Full history in Stripe ↗") { showHistory = false; perform(.portal) }
                        .buttonStyle(.link).clickable()
                }
            }.padding(22).frame(width: 438)
        }
    }

    private func row<Content: View>(_ icon: String, _ title: String, _ value: String,
                                    @ViewBuilder action: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(.primary.opacity(0.74))
                .frame(width: 38, height: 38).background(.primary.opacity(0.05), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(failed ? "Unavailable · Refresh to retry" : details == nil ? "Loading…" : value)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            action().buttonStyle(PlanActionStyle())
        }.frame(height: 70)
    }

    private func external(_ label: String, _ action: BillingAction) -> some View {
        Button { perform(action) } label: {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
            }
        }.help("Open in Stripe").clickable()
    }
}


private struct PlanActionStyle: ButtonStyle {
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12).frame(height: 29)
            .background(.primary.opacity(configuration.isPressed ? 0.15 : hover ? 0.10 : 0.055), in: Capsule())
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}

#endif
