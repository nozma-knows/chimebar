import Foundation

public enum GroupField: String, CaseIterable, Codable, Sendable {
    case machine = "Machine", project = "Project", source = "Source", status = "Status"

    func key(_ row: Session) -> SectionKey {
        switch self {
        case .machine: return .machine(row.deviceID)
        case .project: return .project(row.displayProject)
        case .source: return .source(row.source)
        case .status: return .status(row.phase.group)
        }
    }
}

public enum SessionOrder: String, CaseIterable, Codable, Sendable {
    case priority = "Priority", recent = "Latest", name = "A–Z"

    func precedes(_ lhs: Session, _ rhs: Session) -> Bool {
        switch self {
        case .priority: return Activity.ordered(lhs, rhs)
        case .recent:
            if lhs.updated != rhs.updated { return lhs.updated > rhs.updated }
        case .name:
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            if comparison != .orderedSame { return comparison == .orderedAscending }
        }
        return lhs.id < rhs.id
    }
}

public struct SessionGrouping: Codable, Hashable, Sendable {
    public private(set) var levels: [GroupField]
    public var order: SessionOrder = .priority
    public var compact = false
    public var showFinished = true

    public init(_ fields: [GroupField] = []) {
        var seen = Set<GroupField>()
        levels = fields.filter { seen.insert($0).inserted }
    }

    public static func restored(from data: Data?, legacy: String?, paired: Bool) -> Self {
        if let data, let saved = try? JSONDecoder().decode(Self.self, from: data),
           Set(saved.levels).count == saved.levels.count { return saved }
        if let legacy, let field = GroupField(rawValue: legacy) { return Self([field]) }
        if legacy == "Machine → Status" || paired { return Self([.machine, .status]) }
        return Self([.status])
    }

    public var available: [GroupField] { GroupField.allCases.filter { !levels.contains($0) } }

    public mutating func add(_ field: GroupField) {
        if !levels.contains(field) { levels.append(field) }
    }

    public mutating func remove(_ field: GroupField) {
        levels.removeAll { $0 == field }
    }

    public mutating func move(_ field: GroupField, to index: Int) {
        guard let from = levels.firstIndex(of: field) else { return }
        levels.remove(at: from)
        levels.insert(field, at: max(0, min(index, levels.count)))
    }

    public mutating func replace(_ field: GroupField, with replacement: GroupField) {
        guard let index = levels.firstIndex(of: field), !levels.contains(replacement) else { return }
        levels[index] = replacement
    }

    public func sections(for rows: [Session]) -> [SessionSection] {
        let included = showFinished ? rows : rows.filter { $0.phase.group != .recent }
        let machines = Dictionary(grouping: included, by: { $0.deviceID })
        let names = machines.mapValues { $0.first?.machine ?? "This Mac" }
        let duplicates = Dictionary(grouping: names.values, by: { $0 })

        func build(_ fields: ArraySlice<GroupField>, _ rows: [Session], path: [SectionKey]) -> [SessionSection] {
            guard let field = fields.first else { return [] }
            let buckets = Dictionary(grouping: rows, by: field.key)
            // Skip a redundant level without losing deeper, useful splits.
            if !path.isEmpty && buckets.count == 1 {
                return build(fields.dropFirst(), rows, path: path)
            }
            let groups = buckets.map { key, members in
                let title: String
                switch key {
                case .all: title = "All sessions"
                case .status(let status): title = status.rawValue
                case .project(let project): title = project ?? "No project"
                case .source(let source): title = source.rawValue
                case .machine(let id):
                    let name = names[id] ?? "Remote machine"
                    if let id, duplicates[name, default: []].count > 1 {
                        title = name + " · " + id.uuidString.prefix(6)
                    } else { title = name }
                }
                return SessionSection(id: .init(path + [key]), title: title, rows: members)
            }.sorted { left, right in
                if field == .status || order == .priority {
                    if left.priority != right.priority { return left.priority < right.priority }
                } else if order == .recent, left.rows[0].updated != right.rows[0].updated {
                    return left.rows[0].updated > right.rows[0].updated
                }
                let comparison = left.title.localizedStandardCompare(right.title)
                return comparison == .orderedSame ? left.rows[0].id < right.rows[0].id : comparison == .orderedAscending
            }
            return groups.flatMap { section -> [SessionSection] in
                let children = build(fields.dropFirst(), section.rows, path: section.id.path)
                var parent = section
                parent.hasChildren = !children.isEmpty
                return [parent] + children
            }
        }

        let ordered = included.sorted(by: order.precedes)
        guard !ordered.isEmpty else { return [] }
        if levels.isEmpty { return [SessionSection(id: .init([.all]), title: "All sessions", rows: ordered)] }
        return build(levels[...], ordered, path: [])
    }
}

public enum SectionKey: Hashable, Sendable {
    case all, status(Group), machine(UUID?), project(String?), source(Source)

    public var field: GroupField? {
        switch self {
        case .all: return nil
        case .status: return .status
        case .machine: return .machine
        case .project: return .project
        case .source: return .source
        }
    }
}

public struct SessionSection: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        public let path: [SectionKey]
        public var key: SectionKey { path.last ?? .all }
        public init(_ path: [SectionKey]) { self.path = path }

        public func isVisible(collapsed: Set<ID>) -> Bool {
            path.indices.dropFirst().allSatisfy { !collapsed.contains(ID(Array(path.prefix($0)))) }
        }
    }
    public let id: ID
    public let title: String
    public let rows: [Session]
    public fileprivate(set) var hasChildren = false
    public var depth: Int { id.path.count - 1 }
    public var needsAttention: Bool { rows.contains { $0.phase.group == .attention } }

    fileprivate var priority: Int {
        if rows.contains(where: { $0.phase == .input }) { return 0 }
        if needsAttention { return 1 }
        return rows.contains(where: { $0.phase.ongoing }) ? 2 : 3
    }

    public func hasNewAttention(since previous: SessionSection) -> Bool {
        let old = Dictionary(uniqueKeysWithValues: previous.rows.map { ($0.id, $0) })
        return rows.contains { row in
            guard row.phase.group == .attention else { return false }
            return old[row.id]?.phase != row.phase || old[row.id]?.run != row.run
        }
    }
}
