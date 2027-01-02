import AppKit
import SwiftUI
import PulseCore

#if !APP_STORE
enum ProInterval: CaseIterable {
    case annual, monthly

    var name: String { self == .annual ? "Annual" : "Monthly" }
    var amount: String { self == .annual ? "$39.99" : "$4.99" }
    var equivalent: String { self == .annual ? "$3.33" : amount }
    var cadence: String { self == .annual ? "year" : "month" }
    var action: BillingAction { self == .annual ? .year : .month }
    var subscribe: String { "Subscribe for \(amount) a \(cadence)" }
    var disclosure: String { self == .annual ? "$39.99 USD billed yearly" : "$4.99 USD billed monthly" }
}

#endif
struct ProHeader: View {
    var status: String? = nil
    var attention = false
    var detail = "Track agents across Macs and Linux VMs.\nGet alerts when they need you or finish a task."

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                AgentMark().fill(LinearGradient(colors: [.white, mint, .teal], startPoint: .topLeading,
                                                endPoint: .bottomTrailing))
                    .frame(width: 30, height: 26).accessibilityHidden(true)
                HStack(spacing: 5) {
                    Text("Chimebar").fontWeight(.semibold)
                    Text("Pro").foregroundStyle(mint)
                }.font(.system(size: 23)).tracking(-0.8).accessibilityAddTraits(.isHeader)
                if let status {
                    let color = attention ? Color.orange : mint
                    HStack(spacing: 5) {
                        Circle().frame(width: 5, height: 5)
                        Text(status).font(.system(size: 11, weight: .medium))
                    }.foregroundStyle(color).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(color.opacity(0.12), in: Capsule())
                }
            }
            Text(detail).lineSpacing(2).foregroundStyle(.white.opacity(0.83))
                .font(.system(size: status == nil ? 13 : 14)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white).padding(.leading, 22)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
        .background { BrandBackdrop(artWidth: 268) }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.09)))
    }
}

#if !APP_STORE
private struct OfferButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(primary ? (scheme == .dark ? Color.black : Color.white) : Color.primary)
            .background {
                if primary {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(scheme == .dark ? mint : Color(red: 0.06, green: 0.10, blue: 0.14))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: primary ? 10 : 12)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.10 : hovered ? 0.045 : 0))
                .allowsHitTesting(false))
            .opacity(enabled ? 1 : 0.65)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .clickable(enabled)
    }
}

private struct OfferChoice: View {
    let interval: ProInterval
    let selected: Bool
    let choose: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tint = scheme == .dark ? mint : Color(red: 0.0, green: 0.40, blue: 0.34)
        Button(action: choose) {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(selected ? tint : .secondary.opacity(0.55), lineWidth: 1.5)
                    if selected { Circle().fill(tint).padding(4) }
                }.frame(width: 17, height: 17)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(interval.name).font(.system(size: 14, weight: .semibold))
                        if interval == .annual {
                            Text("Save 33%").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(tint).padding(.horizontal, 6).padding(.vertical, 1)
                                .background(tint.opacity(0.11), in: Capsule())
                        }
                    }
                    Text(interval == .annual ? interval.disclosure : "Billed monthly in USD")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(interval.equivalent).font(.system(size: 19, weight: .semibold)).tracking(-0.5)
                    Text("/ month").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 15).frame(height: 54)
            .background(selected ? tint.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(
                selected ? tint : .secondary.opacity(0.25), lineWidth: selected ? 1.4 : 1))
        }
        .buttonStyle(OfferButtonStyle(primary: false))
        .accessibilityLabel("\(interval.name), \(interval.disclosure)" + (interval == .annual ? ", save 33 percent" : ""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PlanView: View {
    @ObservedObject var controller: Controller
    var manageLabel = "Manage machines"
    var previewAction: ((BillingAction) -> Void)?
    let machines: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var selection = ProInterval.annual
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var plan: AccountPlan? { controller.plan }
    private var state: AccountPlan.State? { previewAction == nil ? plan?.state : .free }
    private var date: String { plan?.endDate?.formatted(date: .abbreviated, time: .omitted) ?? "—" }
    private var canBuy: Bool { state == .free || state == .expired || state == .trial }

    var body: some View {
        VStack(spacing: 12) {
            if let plan, previewAction == nil, plan.portal, state == .pro || state == .payment {
                BillingView(controller: controller, plan: plan).id(controller.collectorAccess?.deviceID)
            } else {
                if state != nil || !controller.signedIn { ProHeader() }
                if previewAction == nil, plan?.storeOnly == true, state != .owner {
                    VStack(spacing: 12) {
                        if state == .pro {
                            Text(plan?.ending == true ? "Pro access ends on \(date)." : "Pro is active through the Mac App Store.")
                            Link("Manage Subscription", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        } else {
                            Text("Local monitoring is free. To sync your machines, subscribe in the Mac App Store edition using this Chimebar account.")
                                .fixedSize(horizontal: false, vertical: true)
                            Link("View Chimebar on the Mac App Store", destination: URL(string: "https://apps.apple.com/app/id6855179488")!)
                        }
                        Button("Refresh Plan", action: controller.checkDevices).buttonStyle(PulseAction())
                    }
                } else if canBuy {
                    offer
                } else if state == nil && !controller.signedIn {
                    Text("Monitoring this Mac is free. Sign in to see your sync options.").foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                    primary("Sign in to Chimebar", action: controller.showAccount)
                } else if let state {
                    membership(state)
                } else if controller.planError == nil {
                    ProgressView("Checking your plan…").controlSize(.small)
                }
            }
            if previewAction == nil, let error = controller.planError {
                HStack {
                    Text(error).foregroundStyle(.secondary).font(.callout)
                    Button("Retry", action: controller.checkDevices).buttonStyle(.link)
                }
            }
        }
        .disabled(controller.billingBusy)
        .onAppear { controller.checkDevices() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.checkDevices()
        }
    }

    @ViewBuilder private var offer: some View {
        VStack(spacing: 8) {
            ForEach(ProInterval.allCases, id: \.self) { interval in
                OfferChoice(interval: interval, selected: selection == interval) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { selection = interval }
                }
            }
        }
        primary(selection.subscribe) { perform(selection.action) }
        HStack(spacing: 7) {
            if state == .free {
                Button { perform(.trial) } label: {
                    Text("Try 14 days free").fontWeight(.semibold)
                }.buttonStyle(.plain)
                    .foregroundStyle(scheme == .dark ? mint : Color(red: 0, green: 0.40, blue: 0.34))
                    .clickable()
                Text("·  No card required. No auto-renewal.")
            } else if state == .trial {
                Text("Trial ends \(date). Paid plans start today.")
            } else {
                Text("Sync is paused. Your paired machines are saved.")
            }
            if previewAction == nil && plan?.portal == true {
                Button("Billing…") { perform(.portal) }.buttonStyle(.link).foregroundStyle(Color.accentColor)
            }
        }.font(.system(size: 12)).foregroundStyle(.secondary)
    }

    private func perform(_ action: BillingAction) {
        if let previewAction { previewAction(action) } else { controller.billing(action) }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if controller.billingBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
                }
            }.frame(maxWidth: .infinity).frame(height: 40)
        }.buttonStyle(OfferButtonStyle(primary: true))
    }

    private func membership(_ state: AccountPlan.State) -> some View {
        let period = plan?.interval == "year" ? ProInterval.annual : .monthly
        let title = switch state {
        case .payment: "Payment needed"
        case .owner: "Lifetime Pro"
        case .beta: "Beta access"
        default: "Pro · " + period.name
        }
        let detail = switch state {
        case .payment: "Update your payment method to resume sync."
        case .owner: "Included with your account. No renewal required."
        case .beta: "Sync is included for free during the beta."
        default: plan?.ending == true ? "Access ends on \(date)." : "Renews on \(date) at \(period.amount) USD per \(period.cadence)."
        }
        return VStack(spacing: 15) {
            HStack(spacing: 12) {
                Image(systemName: state == .payment ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.title2).foregroundStyle(state == .payment ? Color.orange : Color.green)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(action: controller.checkDevices) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Refresh plan").accessibilityLabel("Refresh plan")
            }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 12))
            if plan?.portal == true {
                primary(state == .payment ? "Update payment method" : "Manage billing") { perform(.portal) }
            } else {
                primary(manageLabel, action: machines)
            }
        }
    }
}

#endif
