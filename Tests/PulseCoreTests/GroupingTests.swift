import XCTest
@testable import PulseCore

final class GroupingTests: XCTestCase {
    func testMachineThenStatusOrdersEachDeviceAndKeepsCounts() throws {
        let rows = Snapshot.dashboardDemo().rows
        let studio = try XCTUnwrap(rows[0].deviceID)
        let sections = SessionGrouping([.machine, .status]).sections(for: rows.reversed())
        XCTAssertEqual(sections.map(\.id.path), [
            [.machine(studio)], [.machine(studio), .status(.attention)], [.machine(studio), .status(.working)],
            [.machine(nil)], [.machine(nil), .status(.working)], [.machine(nil), .status(.recent)]
        ])
        XCTAssertEqual(sections.map { $0.rows.count }, [2, 1, 1, 2, 1, 1])
        XCTAssertEqual(sections[0].title, "Mac Studio")
        XCTAssertEqual(sections[3].title, "This Mac")
        for parent in sections where parent.depth == 0 {
            let children = sections.filter { $0.id.path.dropLast() == parent.id.path[...] }
            XCTAssertEqual(children.flatMap(\.rows), parent.rows)
        }
        XCTAssertTrue(SessionGrouping([.machine, .status]).sections(for: []).isEmpty)
    }

    func testDuplicateNamesAndKeysStaySeparateAcrossMachines() {
        var rows = Snapshot.examples().rows
        rows[1] = rows[0]
        rows[0].deviceID = UUID()
        rows[1].deviceID = UUID()
        rows[0].machine = "Studio"
        rows[1].machine = "Studio"
        let groups = SessionGrouping([.machine]).sections(for: rows)
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(Set(groups.map(\.title)).count, 3)
        XCTAssertEqual(groups.map(\.id), SessionGrouping([.machine]).sections(for: rows.reversed()).map(\.id))
    }

    func testProjectSourceAndStatus() {
        var rows = Snapshot.dashboardDemo().rows
        rows.append(Session(.t3, "5", project: " Northstar ", name: "Test", phase: .failed, updated: Date()))
        rows.append(Session(.codex, "6", project: "No project", name: "Test", phase: .waiting, updated: Date()))
        let projects = SessionGrouping([.project]).sections(for: rows)
        XCTAssertEqual(projects[0].title, "Northstar")
        XCTAssertEqual(projects[0].rows.map(\.phase), [.input, .failed])
        XCTAssertTrue(projects.contains { $0.id.key == .project(nil) })
        XCTAssertEqual(SessionGrouping([.source]).sections(for: rows).map(\.title), ["Claude Code", "T3 Code", "Codex"])
        XCTAssertEqual(SessionGrouping([.status]).sections(for: rows).map(\.id.key),
                       [.status(.attention), .status(.working), .status(.recent)])
    }

    func testNewAttentionReopensBothLevelsOnlyOnAffectedMachine() {
        var rows = Snapshot.dashboardDemo().rows
        // Keep one working session so there are still two distinct statuses after failure.
        var extra = Session(.t3, "5", project: "Orbit", name: "Build", phase: .working, updated: Date())
        extra.machine = rows[0].machine
        extra.deviceID = rows[0].deviceID
        rows.append(extra)
        let old = SessionGrouping([.machine, .status]).sections(for: rows)
        let device = rows[0].deviceID
        rows[0].updated = Date() + 10
        rows[2].phase = .failed
        let new = SessionGrouping([.machine, .status]).sections(for: rows)
        let changed = new.filter { section in
            guard let prior = old.first(where: { $0.id == section.id }) else { return false }
            return section.hasNewAttention(since: prior)
        }
        XCTAssertEqual(changed.map(\.id.path), [[.machine(device)], [.machine(device), .status(.attention)]])
        XCTAssertFalse(new[0].hasNewAttention(since: new[0]))
    }
    func testStackEditingAndMigration() throws {
        var view = SessionGrouping.restored(from: nil, legacy: "Machine → Status", paired: false)
        XCTAssertEqual(view.levels, [.machine, .status])
        view.add(.project)
        view.add(.machine)
        view.move(.status, to: 2)
        XCTAssertEqual(view.levels, [.machine, .project, .status])
        view.replace(.project, with: .source)
        view.remove(.machine)
        XCTAssertEqual(view.levels, [.source, .status])
        view.showFinished = false
        view.compact = true
        view.order = .name
        XCTAssertEqual(SessionGrouping.restored(from: try JSONEncoder().encode(view), legacy: "Machine", paired: true), view)
        XCTAssertEqual(SessionGrouping.restored(from: nil, legacy: "Project", paired: true).levels, [.project])
        view.remove(.source)
        view.remove(.status)
        let rows = view.sections(for: Snapshot.examples().rows)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].id.key, .all)
        XCTAssertEqual(rows[0].rows.map(\.key), ["2", "1", "3"])
    }

    func testEveryStackPreservesEveryRowOnceAndFoldsOnlyItsDescendants() {
        var rows = [Session]()
        let other = UUID()
        for device in [nil, other] {
            for project in ["One", "Two"] {
                for source in [Source.t3, .codex] {
                    for phase in [Phase.input, .working, .completed] {
                        var row = Session(source, String(rows.count), project: project, name: "Task",
                                          phase: phase, updated: Date())
                        row.deviceID = device
                        row.machine = device == nil ? nil : "Studio"
                        rows.append(row)
                    }
                }
            }
        }
        var tested = 0
        func check(_ fields: [GroupField]) {
            tested += 1
            let view = SessionGrouping(fields)
            let sections = view.sections(for: rows)
            XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
            XCTAssertEqual(sections.filter { !$0.hasChildren }.flatMap(\.rows).map(\.id).sorted(),
                           rows.map(\.id).sorted())
            if !fields.isEmpty {
                XCTAssertEqual(sections.map(\.depth).max(), fields.count - 1)
                let first = sections[0].id
                for section in sections {
                    let descendant = section.depth > 0 && section.id.path.first == first.key
                    XCTAssertEqual(section.id.isVisible(collapsed: [first]), !descendant)
                }
            }
            for field in view.available { check(fields + [field]) }
        }
        check([])
        XCTAssertEqual(tested, 65)
    }

    func testSkipRedundantSubgroupsWithoutLosingDeeperLevels() {
        var rows = Snapshot.examples().rows.filter { $0.source == .t3 }
        rows[0].phase = .failed
        let view = SessionGrouping([.machine, .source, .status])
        let result = view.sections(for: rows)
        XCTAssertEqual(result.map(\.id.path), [[.machine(nil)], [.machine(nil), .status(.attention)],
                                              [.machine(nil), .status(.recent)]])
        var active = view
        active.showFinished = false
        let filtered = active.sections(for: rows)
        XCTAssertEqual(filtered.count, 1)
        XCTAssertFalse(filtered[0].hasChildren)
        XCTAssertEqual(filtered[0].rows.map(\.phase), [.failed])
    }

    func testLatestOrdersGroupsByNewestMember() {
        var rows = Snapshot.dashboardDemo().rows
        rows[1].updated = rows[0].updated + 60
        var view = SessionGrouping([.machine])
        view.order = .recent
        XCTAssertEqual(view.sections(for: rows).first?.id.key, .machine(nil))
        view.order = .priority
        XCTAssertEqual(view.sections(for: rows).first?.title, "Mac Studio")
    }
}
