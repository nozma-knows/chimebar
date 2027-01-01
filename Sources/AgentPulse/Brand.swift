import AppKit
import SwiftUI

/// One silhouette for the macOS template image, the in-app mark and the icon set.
/// An open C surrounds the short inner chime. The taller chime sits at the opening.
struct AgentMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .init(x: 56, y: 0))
        path.addLine(to: .init(x: 46, y: 0))
        path.addCurve(to: .init(x: 46, y: 84), control1: .init(x: -10, y: 0), control2: .init(x: -10, y: 84))
        path.addLine(to: .init(x: 56, y: 84))
        path.addCurve(to: .init(x: 56, y: 65), control1: .init(x: 69, y: 84), control2: .init(x: 69, y: 65))
        path.addLine(to: .init(x: 46, y: 65))
        path.addCurve(to: .init(x: 46, y: 19), control1: .init(x: 15.33, y: 65), control2: .init(x: 15.33, y: 19))
        path.addLine(to: .init(x: 56, y: 19))
        path.addCurve(to: .init(x: 56, y: 0), control1: .init(x: 69, y: 19), control2: .init(x: 69, y: 0))
        path.closeSubpath()
        path.addRoundedRect(in: CGRect(x: 39, y: 29, width: 18, height: 26), cornerSize: .init(width: 9, height: 9))
        path.addRoundedRect(in: CGRect(x: 72, y: 17, width: 19, height: 50), cornerSize: .init(width: 9.5, height: 9.5))
        let scale = min(rect.width / 96, rect.height / 84)
        return path.applying(CGAffineTransform(translationX: rect.midX - 48 * scale, y: rect.midY - 42 * scale)
            .scaledBy(x: scale, y: scale))
    }

    static func menuImage() -> NSImage {
        let image = NSImage(size: .init(width: 18, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(AgentMark().path(in: rect).cgPath)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Chimebar"
        return image
    }
}

let mint = Color.mintPulse

struct PulseMark: View {
    var onDarkSurface = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        AgentMark().fill(onDarkSurface || scheme == .dark ? mint : Color(red: 0, green: 0.48, blue: 0.40))
            .frame(width: 21, height: 18).accessibilityHidden(true)
    }
}

// Each strand follows the same two bends, opening into a fan as it turns.
struct Ribbon: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 300, y: size.height / 112)
            let colors = Gradient(colors: [
                Color(red: 0.25, green: 0.64, blue: 0.80), mint,
                Color(red: 0.83, green: 1, blue: 0.97),
                Color(red: 0.29, green: 0.83, blue: 0.95), Color(red: 0.58, green: 0.55, blue: 1)
            ])
            let stroke = GraphicsContext.Shading.linearGradient(colors, startPoint: .init(x: 32, y: 80),
                                                               endPoint: .init(x: 294, y: 24))
            for i in 0...52 {
                let t = CGFloat(i) / 52
                var strand = Path()
                strand.move(to: CGPoint(x: -4, y: 125 - 85*t))
                strand.addCurve(to: CGPoint(x: 158 + 40*t, y: 13 + 64*t),
                                control1: CGPoint(x: 81, y: 153 - 50*t),
                                control2: CGPoint(x: 107 + 35*t, y: 13 + 64*t))
                strand.addCurve(to: CGPoint(x: 324, y: 78 - 112*t),
                                control1: CGPoint(x: 199 + 64*t, y: 13 + 64*t),
                                control2: CGPoint(x: 240 + 32*t, y: 143 - 175*t))
                context.opacity = 0.35 + 0.56 * Double((2*t - 1) * (2*t - 1))
                context.stroke(strand, with: stroke, lineWidth: 0.72)
            }
        }
        .mask(LinearGradient(colors: [.clear, .clear, .white, .white, .white, .white, .white], startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
    }
}

extension Color {
    static let mintPulse = Color(red: 0.39, green: 0.95, blue: 0.79)
    static let pulseInk = Color(red: 0.054, green: 0.071, blue: 0.105)
    static let pulseAccent = Color(nsColor: NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
            return NSColor(srgbRed: 0.39, green: 0.95, blue: 0.79, alpha: 1)
        }
        return NSColor(srgbRed: 0.0, green: 0.40, blue: 0.34, alpha: 1)
    })
}

/// Keep the brighter curves to the right of text. Desktop previews have art on both sides.
struct BrandBackdrop: View {
    var artWidth: CGFloat? = nil

    var body: some View {
        ZStack(alignment: .trailing) {
            RadialGradient(colors: [Color(red: 0.09, green: 0.24, blue: 0.28), .pulseInk],
                           center: .init(x: 0.8, y: 0.4), startRadius: 2, endRadius: 248)
            Ribbon().frame(width: artWidth)
            if artWidth == nil {
                Ribbon().scaleEffect(x: -1, y: -1).opacity(0.6)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
