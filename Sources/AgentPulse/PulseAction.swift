import SwiftUI

struct PulseAction: ButtonStyle {
    var primary = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        let fill = primary ? (dark ? mint : Color.pulseInk) : Color.primary.opacity(0.065)
        configuration.label
            .font(.system(size: 13, weight: primary ? .semibold : .medium))
            .foregroundStyle(configuration.role == .destructive ? Color.red :
                                primary ? (dark ? Color.pulseInk : .white) : Color.primary)
            .padding(.horizontal, primary ? 16 : 12).frame(height: primary ? 33 : 29)
            .background(fill, in: Capsule())
            .overlay(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.15 : hovered ? 0.075 : 0))
                .allowsHitTesting(false))
            .opacity(enabled ? 1 : 0.5).contentShape(Capsule())
            .onHover { hovered = $0 }.clickable(enabled)
    }
}
