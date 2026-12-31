import AppKit
import SwiftUI

// Cursor rectangles alone aren't reliable in a non-key window. Let AppKit
// track each target even when the user's editor has focus, without taking clicks.
final class HandRegion: NSView {
    var dragHandle = false
    var sessionID: String?
    private var area: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate, .mouseMoved],
            owner: self)
        addTrackingArea(area)
        self.area = area
    }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: .pointingHand)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }
}

private struct HandTarget: NSViewRepresentable {
    let dragHandle: Bool
    let sessionID: String?
    func makeNSView(context: Context) -> HandRegion {
        let region = HandRegion()
        region.clipsToBounds = true
        return region
    }
    func updateNSView(_ view: HandRegion, context: Context) {
        view.dragHandle = dragHandle
        view.sessionID = sessionID
    }
}

extension View {
    @ViewBuilder func clickable(_ enabled: Bool = true, dragHandle: Bool = false, sessionID: String? = nil) -> some View {
        let target = background { if enabled { HandTarget(dragHandle: dragHandle, sessionID: sessionID) } }
        if #available(macOS 15, *) {
            target.pointerStyle(enabled ? .link : nil)
        } else {
            target
        }
    }
}
