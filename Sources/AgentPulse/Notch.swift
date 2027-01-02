import SwiftUI
import PulseCore

// A concave shoulder meets the screen edge with a horizontal tangent.
// Only the outline stretches. The camera and counters stay anchored.
struct NotchOutline: Shape {
    var progress: CGFloat
    let compactWidth: CGFloat
    let barHeight: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = max(0, min(1, progress))
        let width = rect.width - (rect.width - compactWidth) * pow(1 - t, 2)
        let bottom = rect.minY + barHeight + (rect.height - barHeight) * t
        let shoulder = min(9 + t * 3, width * 0.06, barHeight * 0.30)
        let radius = min(14 + t * 12, width * 0.22, (bottom - rect.minY) * 0.58)
        let l = rect.midX - width / 2 + shoulder
        let r = rect.midX + width / 2 - shoulder
        let y = rect.minY
        var path = Path()
        path.move(to: CGPoint(x: l - shoulder, y: y))
        path.addCurve(to: CGPoint(x: l, y: y + shoulder),
                      control1: CGPoint(x: l - shoulder * 0.32, y: y),
                      control2: CGPoint(x: l, y: y + shoulder * 0.32))
        path.addLine(to: CGPoint(x: l, y: bottom - radius))
        path.addCurve(to: CGPoint(x: l + radius, y: bottom),
                      control1: CGPoint(x: l, y: bottom - radius * 0.31),
                      control2: CGPoint(x: l + radius * 0.31, y: bottom))
        path.addLine(to: CGPoint(x: r - radius, y: bottom))
        path.addCurve(to: CGPoint(x: r, y: bottom - radius),
                      control1: CGPoint(x: r - radius * 0.31, y: bottom),
                      control2: CGPoint(x: r, y: bottom - radius * 0.31))
        path.addLine(to: CGPoint(x: r, y: y + shoulder))
        path.addCurve(to: CGPoint(x: r + shoulder, y: y),
                      control1: CGPoint(x: r, y: y + shoulder * 0.32),
                      control2: CGPoint(x: r + shoulder * 0.32, y: y))
        path.closeSubpath()
        return path
    }
}

struct TopEdgeSurface: View {
    @ObservedObject var model: Controller
    let anchor: TopAnchor
    let dashboard: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var activity: Snapshot { model.snapshot }

    private func counter(_ symbol: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold))
                .symbolEffect(.bounce, value: reduceMotion ? 0 : count)
            Text("\(count)").contentTransition(.numericText())
        }
        .foregroundStyle(count > 0 ? tint : .dim)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: count)
    }

    private var running: some View {
        HStack(spacing: 6) {
            ActivityMark(motion: model.motion)
            Text("\(activity.running)").contentTransition(.numericText())
                .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: activity.running)
            if model.hasFailure { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red) }
            if model.hasWait { Image(systemName: "clock").foregroundStyle(Color.soft) }
        }
    }

    private var alerts: some View {
        HStack(spacing: anchor.isFlat ? 13 : 9) {
            counter("hand.raised.fill", count: activity.input, tint: .amberPulse)
            counter("checkmark", count: activity.completed, tint: .mintPulse)
        }
    }

    private func bar(width: CGFloat) -> some View {
        let wing = (width - anchor.gap) / 2
        return Button {
            if model.expanded { model.togglePin() } else { model.openPinned() }
        } label: {
            HStack(spacing: 0) {
                if anchor.isFlat {
                    running
                    Capsule().fill(.white.opacity(0.22)).frame(width: 1, height: 13)
                        .padding(.horizontal, 12)
                    alerts
                } else {
                    running.padding(.leading, 20).padding(.trailing, 6).frame(width: wing)
                    Color.clear.frame(width: anchor.gap)
                        .overlay {
                            if anchor.simulated {
                                Circle().fill(Color(white: 0.055)).frame(width: 7, height: 7)
                                    .overlay(Circle().stroke(.white.opacity(0.08)))
                            }
                        }
                    alerts.padding(.leading, 6).padding(.trailing, 20).frame(width: wing)
                }
            }
            .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: width, height: anchor.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).clickable()
        .brightness(hovered ? 0.09 : 0)
        .onHover { hovered = $0 }
        .help(model.pinned ? "Click to unpin" : "Click to pin · Option-hover to reveal the menu bar")
        .accessibilityLabel("\(activity.running) running, \(activity.input) need input, \(activity.completed) completed"
                            + (model.hasFailure ? ", failure" : "") + (model.hasWait ? ", waiting" : ""))
        .accessibilityIdentifier(anchor.isFlat ? "docked.activity" : "notch.activity")
    }

    var body: some View {
        let open = model.expanded
        let width = anchor.compactWidth(activity, failure: model.hasFailure, waiting: model.hasWait)
        let outline = NotchOutline(progress: open ? 1 : 0, compactWidth: width, barHeight: anchor.height)
        VStack(spacing: 0) {
            bar(width: width)
            if dashboard {
                Dashboard(model: model)
                    .padding(.horizontal, 12)
                    .background {
                        LinearGradient(colors: [.black, Color.pulseInk.opacity(0.94)],
                                       startPoint: .top, endPoint: .bottom)
                        RadialGradient(colors: [Color.mintPulse.opacity(0.09), .clear],
                                       center: .topLeading, startRadius: 0, endRadius: 184)
                            .mask(LinearGradient(colors: [.clear, .white], startPoint: .top,
                                                 endPoint: UnitPoint(x: 0.5, y: 0.12)))
                    }
                    .modifier(RevealContent(progress: open ? 1 : 0, dashboard: true))
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
            }
        }
        .background(.black)
        .clipShape(outline)
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}

extension TopAnchor {
    func compactWidth(_ activity: Snapshot, failure: Bool, waiting: Bool) -> CGFloat {
        let extra = String(activity.input).count + String(activity.completed).count - 2
        let left = 64 + (String(activity.running).count - 1) * 10 + (failure ? 20 : 0) + (waiting ? 20 : 0)
        if isFlat { return CGFloat(left + 106 + extra * 10) }
        return gap + 2 * CGFloat(max(left, 82 + extra * 10))
    }
}
