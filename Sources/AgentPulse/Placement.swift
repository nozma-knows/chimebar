import AppKit

// Remember the compact pill's position in the usable part of a display. Keeping
// the anchor independent of the dashboard size avoids drift as sessions change.
struct Placement: Codable, Equatable {
    let display: String
    let horizontal: CGFloat
    let vertical: CGFloat

    static func restored(_ data: Data?) -> Placement? {
        guard let data, let saved = try? JSONDecoder().decode(Self.self, from: data),
              (0...1).contains(saved.horizontal), (0...1).contains(saved.vertical)
        else { return nil }
        return saved
    }

    static func moved(frame: CGRect, pillWidth: CGFloat, display: String, visible: CGRect) -> Placement {
        let area = visible.insetBy(dx: 5, dy: 5)
        let x = (frame.midX - area.minX - pillWidth / 2) / max(1, area.width - pillWidth)
        let y = (area.maxY - frame.maxY) / max(1, area.height - 34)
        return Placement(display: display, horizontal: min(1, max(0, x)), vertical: min(1, max(0, y)))
    }

    static func frames(at saved: Placement?, visible: CGRect, pillWidth: CGFloat,
                       size: CGSize) -> (pill: CGRect, panel: CGRect) {
        let area = visible.insetBy(dx: 5, dy: 5)
        let pill = CGRect(x: round(area.minX + (area.width - pillWidth) * (saved?.horizontal ?? 0.5)),
                          y: round(area.maxY - 34 - (area.height - 34) * (saved?.vertical ?? 0)),
                          width: pillWidth, height: 34)
        let x = max(area.minX, min(round(pill.midX - size.width / 2), area.maxX - size.width))
        let y = max(area.minY, min(pill.maxY - size.height, area.maxY - size.height))
        return (pill, CGRect(origin: CGPoint(x: x, y: y), size: size))
    }
}

extension NSScreen {
    var placementID: String {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return localizedName }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct PanelDrag {
    let start: CGPoint
    let frame: CGRect
    let wasExpanded: Bool
    var moved = false

    mutating func proposedFrame(at point: CGPoint) -> CGRect? {
        let dx = point.x - start.x, dy = point.y - start.y
        guard moved || hypot(dx, dy) >= 4 else { return nil }
        moved = true
        return frame.offsetBy(dx: dx, dy: dy)
    }
}
