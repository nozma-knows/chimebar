import AppKit
import SwiftUI

struct PressFeedback: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

// Only the silhouette changes size. The list always lays out at its final
// width, so text never wraps or stretches during the reveal.
struct PanelOutline: Shape {
    var progress: CGFloat
    let pillWidth: CGFloat
    let originOffset: CGSize

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let remaining = pow(1 - progress, 2)
        let width = rect.width - (rect.width - pillWidth) * remaining
        let height = 34 + (rect.height - 34) * progress
        let bounds = CGRect(x: rect.midX - width/2 + originOffset.width * remaining,
                            y: originOffset.height * (1 - progress), width: width, height: height)
        return RoundedRectangle(cornerRadius: 17 + 8 * progress, style: .continuous)
            .path(in: bounds.insetBy(dx: 0.5, dy: 0.5))
    }
}

// Separate the fades so the compact counts never overlap the header text.
struct RevealContent: AnimatableModifier {
    var progress: CGFloat
    let dashboard: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let opacity = dashboard ? (progress - 0.53) / 0.47 : 1 - progress / 0.38
        content.opacity(max(0, min(1, opacity)))
            .offset(y: dashboard ? -10 * (1 - progress) : 0)
    }
}

struct PulseSurface: View {
    @ObservedObject var model: Controller
    let dashboard: Bool
    let anchor: TopAnchor?
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        if let anchor {
            TopEdgeSurface(model: model, anchor: anchor, dashboard: dashboard)
        } else {
            floating
        }
    }

    private var floating: some View {
        let open = model.expanded
        let offset = dashboard ? model.pillOffset : .zero
        let outline = PanelOutline(progress: open ? 1 : 0, pillWidth: model.pillWidth, originOffset: offset)
        return ZStack(alignment: .top) {
            if dashboard {
                Dashboard(model: model)
                    .modifier(RevealContent(progress: open ? 1 : 0, dashboard: true))
                    .allowsHitTesting(open)
                    .accessibilityHidden(!open)
            }
            CapsuleView(model: model)
                .offset(offset)
                .modifier(RevealContent(progress: open ? 1 : 0, dashboard: false))
                .allowsHitTesting(!open)
                .accessibilityHidden(open)
        }
        .background {
            ZStack {
                if !opaque { Rectangle().fill(.ultraThinMaterial) }
                Color.pulseInk.opacity(opaque ? 1 : 0.92)
                LinearGradient(colors: [.white.opacity(0.042), .white.opacity(0.009), .clear],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [mint.opacity(0.13), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 196)
            }
        }
        .clipShape(outline)
        .overlay {
            outline.stroke(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.09)],
                                           startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}
