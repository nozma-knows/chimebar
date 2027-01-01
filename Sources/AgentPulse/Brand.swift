import AppKit
import SwiftUI

/// Sixteen corresponding points per contour keep the curves tangent through each morph.
struct AgentMark: Shape {
    enum State: CaseIterable { case idle, working, attention, done }
    typealias Points = [[CGFloat]]
    private static let idle: Points = [
        [8, 39, 8, 33, 13, 29, 20, 25, 29, 20, 29, 35, 29, 38, 29, 54, 29, 64, 29, 71, 23, 75, 19, 78, 8, 84, 8, 70, 8, 62, 8, 49],
        [39.5, 23, 39.5, 16, 45, 13, 49, 10, 60.5, 4, 60.5, 19, 60.5, 33, 60.5, 53, 60.5, 76, 60.5, 84, 55, 87, 51, 90, 39.5, 96, 39.5, 81, 39.5, 64, 39.5, 44],
        [71, 33, 71, 18, 82, 24, 87, 27, 92, 30, 92, 37, 92, 47, 92, 57, 92, 60, 92, 75, 81, 69, 76, 66, 71, 63, 71, 56, 71, 46, 71, 36]
    ]
    private static let bell: Points = [
        [37, 84, 37, 80, 42, 80, 50, 80, 58, 80, 63, 80, 63, 84, 61, 89, 58, 92, 54, 94, 50, 94, 46, 94, 42, 92, 39, 89, 38, 87, 37, 85],
        [16, 43, 18, 26, 26, 15, 38, 9, 50, 8, 64, 10, 74, 17, 80, 27, 84, 44, 76, 44, 55, 44, 39, 46, 30, 61, 25, 72, 5, 72, 14, 55],
        [40, 63, 43, 57, 48, 54, 55, 53, 66, 53, 78, 53, 84, 53, 86, 59, 96, 72, 81, 72, 75, 72, 64, 72, 52, 72, 48, 72, 35, 72, 41, 62]
    ]
    private static let check: Points = [
        [10, 50, 11, 46, 13, 44, 17, 44, 21, 46, 25, 50, 30, 55, 35, 61, 39, 66, 40, 70, 38, 74, 34, 74, 29, 71, 22, 64, 15, 57, 11, 53],
        [21, 22, 21, 20, 30, 17, 34, 13, 37, 4, 41, 4, 44, 13, 48, 17, 57, 20, 57, 24, 48, 27, 44, 31, 41, 40, 37, 40, 34, 31, 30, 27],
        [5, 47, 9, 40, 18, 40, 26, 47, 39, 60, 52, 46, 78, 17, 85, 12, 93, 17, 95, 25, 88, 33, 51, 74, 39, 87, 26, 74, 8, 56, 5, 52]
    ]
    var points: Points = idle
    var warmth: CGFloat = 0

    private static func ease(_ value: CGFloat) -> CGFloat {
        let t = max(0, min(1, value))
        return t*t*t*(10 + t*(-15 + 6*t))
    }

    private static func pose(_ state: State, _ t: CGFloat) -> Points {
        switch state {
        case .idle: return idle
        case .working:
            return [CGFloat(18.5), 50, 81.5].enumerated().map { i, x in
                let a = t*3.75 - CGFloat(i)*1.81 + 0.25
                let h = 26.5 + 9.5*sin(a) + 1.8*sin(2*a-0.3)
                let y = 50 + 3.1*cos(a), u = y-h, b = y+h, r: CGFloat = 10.5
                return [x-r,u+r, x-r,u+4, x-6,u, x,u, x+6,u, x+r,u+4, x+r,u+r, x+r,y,
                        x+r,b-r, x+r,b-4, x+6,b, x,b, x-6,b, x-r,b-4, x-r,b-r, x-r,y]
            }
        case .attention:
            let age = max(0, t-0.5)
            let angle = 0.195*ease((t-0.41)/0.6) + 0.22*sin(age*9)*exp(-age*3.1)*ease(age/0.18)
            return bell.enumerated().map { i, p in
                let tilt = angle + (i == 0 ? 0.045*sin(age*9-1)*exp(-age*3) : 0)
                var q = p
                for j in stride(from: 0, to: p.count, by: 2) {
                    let x = p[j]-50, y = p[j+1]-24
                    q[j] = 50 + x*cos(tilt) - y*sin(tilt)
                    q[j+1] = 24 + y*cos(tilt) + x*sin(tilt)
                }
                return q
            }
        case .done:
            let wave = sin(CGFloat.pi * max(0, min(1, (t-0.42)/0.86)))
            var q = check
            for j in q[1].indices {
                q[1][j] += (check[1][j] - (j.isMultiple(of: 2) ? 39 : 22)) * 0.13 * wave * wave
            }
            return q
        }
    }

    func morph(to state: State, after seconds: TimeInterval) -> AgentMark {
        let t = CGFloat(seconds), r = min(1, t / 0.96)
        let destination = Self.pose(state, t)
        // The waveform is continuous. Skip interpolation once the transition has finished.
        if state == .working && r == 1 { return AgentMark(points: destination) }
        let entering = state == .attention || state == .done
        var next = self
        next.warmth += ((state == .attention ? 1 : 0) - warmth) * Self.ease(r)
        for i in points.indices {
            let delay: CGFloat = entering ? [0, 0.10, 0.08][i] : [0.065, 0, 0.095][i]
            let u = Self.ease((r-delay) / (entering && i == 0 ? 0.77 : 0.90))
            let arc = sin(CGFloat.pi*u)
            for j in points[i].indices {
                let y = !j.isMultiple(of: 2)
                var v = points[i][j] + (destination[i][j] - points[i][j]) * u
                if i == 0 && state == .attention {
                    let center = y ? 52+35*u : 19+31*u
                    v += arc * ((y ? 12 : -7) + 0.56*(center-v))
                } else if i == 0 { v += arc * warmth * (y ? 8 : -7) }
                next.points[i][j] = v
            }
        }
        return next
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let scale = min(rect.width, rect.height) / 100
        for p in points {
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: rect.midX + (p[i]-50)*scale, y: rect.midY + (p[i+1]-50)*scale)
            }
            func midpoint(_ i: Int, _ j: Int) -> CGPoint {
                let a = point(i), b = point(j)
                return CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
            }
            path.move(to: midpoint(30, 0))
            for i in stride(from: 0, to: 32, by: 2) {
                path.addQuadCurve(to: midpoint(i, (i+2)%32), control: point(i))
            }
            path.closeSubpath()
        }
        return path
    }

    static func menuImage(_ mark: AgentMark = AgentMark()) -> NSImage {
        let image = NSImage(size: .init(width: 18, height: 16), flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setFillColor(NSColor.black.cgColor)
            context.addPath(mark.path(in: rect).cgPath)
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
