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

// All measurements are in screen points, including the origin of secondary displays.
struct TopAnchor: Equatable {
    let center: CGPoint   // center of the camera or the physical top edge
    let gap: CGFloat
    let height: CGFloat
    let simulated: Bool
    var isFlat: Bool { gap == 0 }

    static func docked(in frame: CGRect) -> Self {
        Self(center: CGPoint(x: frame.midX, y: frame.maxY), gap: 0, height: 34, simulated: false)
    }

    static func detect(frame: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?) -> Self? {
        guard let left, let right, inset > 0, !left.isEmpty, !right.isEmpty,
              frame.contains(left), frame.contains(right),
              left.maxY == frame.maxY, right.maxY == frame.maxY,
              left.maxX < frame.midX, right.minX > frame.midX else { return nil }
        let width = ceil(right.minX - left.maxX)
        let x = (left.maxX + right.minX) / 2
        // Stay below the menu bar if scaling, mirroring or a new cutout shape
        // leaves too little room for the dashboard or either counter.
        guard min(frame.maxX - x, x - frame.minX) >= max(210, width / 2 + 125),
              inset < frame.height / 4 else { return nil }
        return Self(center: CGPoint(x: x, y: frame.maxY), gap: width,
                    height: max(32, ceil(inset)), simulated: false)
    }

    #if CHIMEBAR_DEV
    static func simulation(in frame: CGRect) -> Self {
        Self(center: CGPoint(x: frame.midX, y: frame.maxY), gap: 172, height: 34, simulated: true)
    }
    #endif

    func frame(size: CGSize) -> CGRect {
        CGRect(x: round(center.x - size.width / 2), y: center.y - size.height,
               width: size.width, height: size.height)
    }
}

struct OverlayDisplay: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CGRect
    let visible: CGRect
    var housing: TopAnchor?
    var topInset: CGFloat = 0

    func dockAnchor(statusItem: CGRect? = nil) -> TopAnchor? {
        // detect() already verified space for both wings and the dashboard.
        // A status item can be adjacent to the camera or move when apps
        // change. Never let its proxy frame undock a validated notch.
        if let housing { return housing }
        guard topInset == 0 else { return nil }
        // Flat screens have no reserved center. Leave room for menus on
        // either side even when the menu bar is set to auto-hide.
        let edge = TopAnchor.docked(in: frame)
        let halfWidth: CGFloat = 208
        let room = min(edge.center.x - frame.minX, frame.maxX - edge.center.x) - halfWidth
        guard room >= 360 else { return nil }
        // AppKit may report a proxy window for the status item. Only use
        // item-sized frames at this display's top edge.
        if let item = statusItem, item.width > 0, item.width <= 320, item.height <= 60,
           abs(frame.maxY - item.maxY) < 4,
           edge.frame(size: CGSize(width: halfWidth * 2, height: edge.height))
            .insetBy(dx: -8, dy: 0).intersects(item) { return nil }
        return edge
    }

    // A fallback pill must clear the camera even if the menu bar auto-hides.
    var usable: CGRect {
        var rect = visible
        rect.size.height = max(0, min(visible.height, frame.maxY - topInset - rect.minY))
        return rect
    }

    @MainActor static func current() -> [Self] {
        NSScreen.screens.map { screen in
            Self(id: screen.placementID, name: screen.localizedName, frame: screen.frame,
                 visible: screen.visibleFrame,
                 housing: .detect(frame: screen.frame, inset: screen.safeAreaInsets.top,
                                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea),
                 topInset: screen.safeAreaInsets.top)
        }
    }
}

enum OverlayStyle: String, Codable {
    case docked, pill, menu

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        // Older Dev builds called the adaptive style "automatic".
        if value == "automatic" { self = .docked }
        else if let style = Self(rawValue: value) { self = style }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown overlay style") }
    }
}

struct OverlaySettings: Codable {
    var preferred: String?
    var positions: [String: Placement] = [:]
    private var styles: [String: OverlayStyle] = [:]
    private var previous: [String: OverlayStyle] = [:]
    private var legacyMenuOnly = false

    init() {}

    static func restored(from defaults: UserDefaults) -> Self {
        if let data = defaults.data(forKey: "overlaySettings"),
           let saved = try? JSONDecoder().decode(Self.self, from: data) { return saved }
        var settings = Self()
        settings.legacyMenuOnly = defaults.bool(forKey: "menuOnly")
        if let old = Placement.restored(defaults.data(forKey: "placement")) {
            settings.move(to: old)
            if settings.legacyMenuOnly { settings.set(.menu, on: old.display) }
        }
        return settings
    }

    func target(in screens: [OverlayDisplay]) -> OverlayDisplay? {
        screens.first(where: { $0.id == preferred }) ?? screens.first
    }

    func style(on id: String) -> OverlayStyle {
        styles[id] ?? (legacyMenuOnly ? .menu : .docked)
    }

    mutating func set(_ style: OverlayStyle, on id: String) {
        if style != .menu { previous[id] = style }
        styles[id] = style
    }

    mutating func toggleMenu(on id: String) {
        set(style(on: id) == .menu ? previous[id] ?? .docked : .menu, on: id)
    }

    mutating func move(to placement: Placement) {
        preferred = placement.display
        positions[placement.display] = placement
        set(.pill, on: placement.display)
    }
}
