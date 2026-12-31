import Foundation

/// New finishes are tracked separately from dashboard visibility and sorting.
/// Tokens are random and local to this process. No route is read from a notification.
public struct Completions: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public let id: String
        public let session: Session
    }

    public private(set) var items: [Item] = []
    private var seen: [String: Date] = [:]
    public init() {}

    /// Keep the latest validated destination as links change. A restarted thread,
    /// an expired result or an offline machine invalidates its old shortcut.
    public mutating func reconcile(_ rows: [Session], now: Date) {
        let current = Dictionary(rows.filter { $0.phase == .completed }.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        seen = seen.filter { now.timeIntervalSince($0.value) <= Activity.recent }
        items = items.compactMap { item in
            guard let row = current[item.session.id], row.updated == item.session.updated,
                  row.run == item.session.run, seen[row.id] == row.updated else { return nil }
            return Item(id: item.id, session: row)
        }
    }

    @discardableResult
    public mutating func record(_ row: Session, now: Date) -> Item? {
        guard row.phase == .completed, now.timeIntervalSince(row.updated) <= Activity.recent,
              row.updated <= now + 90, row.updated > (seen[row.id] ?? .distantPast) else { return nil }
        seen[row.id] = row.updated
        let item = Item(id: UUID().uuidString, session: row)
        items.removeAll { $0.session.id == row.id }
        items.insert(item, at: 0)
        return item
    }

    public mutating func dismiss(_ id: String) { items.removeAll { $0.id == id } }
    public mutating func dismissAll() { items.removeAll() }
}
