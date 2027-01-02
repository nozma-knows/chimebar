import AppKit
import AVFoundation
import XCTest
@testable import PulseCore
@testable import AgentPulse

final class CompletionBannerTests: XCTestCase {
    @MainActor
    func testNotificationPermissionRouting() async {
        let allowed = NotificationAccess.allowed(banners: true, sounds: true)
        var state = NotificationAccess.unrequested
        var prompts = 0, redirects = 0
        func enable(_ decision: NotificationAccess) async -> NotificationAccess {
            await NotificationAccess.enable(read: { state }, request: {
                prompts += 1
                state = decision
            }, openSettings: { redirects += 1 })
        }
        let denied = await enable(.blocked)
        XCTAssertEqual(denied, .blocked)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 0)
        let retry = await enable(allowed)
        XCTAssertEqual(retry, .blocked)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 1)
        state = allowed
        let afterSettings = await enable(.blocked)
        XCTAssertEqual(afterSettings, allowed)
        XCTAssertEqual(prompts, 1)
        XCTAssertEqual(redirects, 1)
        state = .unrequested
        let approved = await enable(allowed)
        XCTAssertEqual(approved, allowed)
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(redirects, 1)
        let error = await NotificationAccess.enable(read: { .unrequested }, request: {
            throw CocoaError(.userCancelled)
        }, openSettings: { XCTFail() })
        XCTAssertEqual(error, .unavailable)
    }

    func testNotificationSettingsDestinationAndWarnings() {
        let urls = NotificationAccess.settingsURLs(bundleID: "local.agentpulse.monitor")
        XCTAssertEqual(urls.map(\.absoluteString), [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=local.agentpulse.monitor",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        ])
        XCTAssertEqual(NotificationAccess.settingsURLs(bundleID: nil), [urls.last!])
        XCTAssertNil(NotificationAccess.allowed(banners: true, sounds: true).warning)
        XCTAssertNotNil(NotificationAccess.allowed(banners: false, sounds: true).warning)
        XCTAssertNotNil(NotificationAccess.allowed(banners: true, sounds: false).warning)
        XCTAssertNotNil(NotificationAccess.blocked.warning)
    }

    func testChimeDefaultsMigrationAndIndependentMutes() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AlertEvent.attention.tone(in: prefs), .chime)
        XCTAssertEqual(AlertEvent.completion.tone(in: prefs), .bloom)
        XCTAssertEqual(CompletionBanners.preferredStyle(in: prefs), .discreet)
        prefs.set(false, forKey: "attentionSound")
        prefs.set(true, forKey: "completionSound")
        XCTAssertEqual(AlertEvent.attention.tone(in: prefs), .silent)
        XCTAssertEqual(AlertEvent.completion.tone(in: prefs), .bloom)
        AlertEvent.attention.save(.system, in: prefs)
        AlertEvent.completion.save(.silent, in: prefs)
        XCTAssertEqual(AlertEvent.attention.tone(in: prefs), .system)
        XCTAssertNil(AlertEvent.completion.tone(in: prefs).sound)
        XCTAssertNil(prefs.object(forKey: "completionBanners"))
        prefs.set(CompletionBanners.detailed.rawValue, forKey: "completionBanners")
        XCTAssertEqual(CompletionBanners.preferredStyle(in: prefs), .detailed)
    }

    func testNotificationFilesMatchSelectedAudioAndRecoverAfterRemoval() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")
        XCTAssertNil(try AlertTone.silent.resolvedSound())
        XCTAssertEqual(try AlertTone.system.resolvedSound(), .default)
        XCTAssertThrowsError(try AlertTone.custom(UUID()).notificationFile(in: folder))
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        AlertEvent.attention.save(.bloom, in: prefs)
        AlertEvent.completion.save(.chime, in: prefs)
        for event in AlertEvent.allCases {
            let expected = event == .attention ? "ChimebarBloom.wav" : "ChimebarChime.wav"
            let bytes = try Data(contentsOf: resources.appendingPathComponent(expected))
            let tone = event.tone(in: prefs)
            let url = try XCTUnwrap(tone.notificationFile(in: folder, resources: resources))
            XCTAssertEqual(url.deletingLastPathComponent().path, folder.path)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(try tone.notificationFile(in: folder, resources: resources), url)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            let unrelated = Data("Do not replace".utf8)
            try unrelated.write(to: url)
            XCTAssertThrowsError(try tone.notificationFile(in: folder, resources: resources))
            XCTAssertEqual(try Data(contentsOf: url), unrelated)
        }
    }

    func testCustomToneCreatesLocalPCMWithoutTheSourceName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Sounds")
        for name in ["ChimebarChime", "ChimebarBloom"] {
            let source = resources.appendingPathComponent(name + ".wav")
            let tone = try AlertTone.imported(from: source, folder: folder)
            let output = try XCTUnwrap(tone.location(in: folder))
            XCTAssertEqual(try tone.notificationFile(in: folder), output)
            XCTAssertFalse(output.lastPathComponent.contains(name))
            XCTAssertEqual(try JSONDecoder().decode(AlertTone.self, from: JSONEncoder().encode(tone)), tone)
            let wav = try AVAudioFile(forReading: output)
            XCTAssertEqual(wav.fileFormat.commonFormat, .pcmFormatInt16)
            XCTAssertEqual(wav.length, try AVAudioFile(forReading: source).length)
            XCTAssertLessThan(Double(wav.length) / wav.fileFormat.sampleRate, 2)
        }
        let longFile = folder.appendingPathComponent("long.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        do {
            let writer = try AVAudioFile(forWriting: longFile, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 240000))
            buffer.frameLength = buffer.frameCapacity
            try writer.write(from: buffer)
        }
        XCTAssertThrowsError(try AlertTone.imported(from: longFile, folder: folder))
    }

    func testDisclosureAndOpaqueNotificationTargets() throws {
        var list = Completions()
        let now = Date()
        let row = Session(.t3, "private-key", project: "Private project", name: "Private title",
                          phase: .completed, updated: now, t3Environment: UUID().uuidString)
        let item = try XCTUnwrap(list.record(row, now: now))
        XCTAssertNil(CompletionBanners.off.request(for: item))
        let request = try XCTUnwrap(CompletionBanners.discreet.request(for: item))
        XCTAssertNotNil(request.content.sound)
        XCTAssertNil(CompletionBanners.detailed.request(for: item, tone: .silent)?.content.sound)
        XCTAssertEqual(request.identifier, item.id)
        XCTAssertNotNil(UUID(uuidString: request.identifier))
        XCTAssertFalse(request.content.body.contains("Private"))
        XCTAssertTrue(request.content.subtitle.isEmpty)
        XCTAssertTrue(request.content.userInfo.isEmpty)
        let details = try XCTUnwrap(CompletionBanners.detailed.request(for: item))
        XCTAssertEqual(details.content.subtitle, row.name)
        XCTAssertEqual(details.content.body, "Private project · This Mac")
        XCTAssertTrue(details.content.userInfo.isEmpty)
    }
}

extension CompletionBannerTests {
    @MainActor
    func testClicksOpenTheMatchingThreadAfterRestartWithoutOpeningDashboard() throws {
        _ = NSApplication.shared
        let suite = "test.alerts." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let remote = UUID()
        let group = "pairing-fixture"
        let now = Date()
        var targets = NotificationTargets(defaults: prefs)
        var tokens: [String] = []
        var rows: [Session] = []
        var completions = Completions()
        for phase in [Phase.input, .failed, .completed] {
            var row = Session(.t3, "private-\(phase.rawValue.replacingOccurrences(of: " ", with: ""))",
                              project: "Private project", name: "Same title", phase: phase,
                              updated: now, t3Environment: UUID().uuidString)
            if phase != .failed { row.deviceID = remote }
            let request = try XCTUnwrap(phase == .completed
                ? CompletionBanners.discreet.request(for: XCTUnwrap(completions.record(row, now: now)))
                : NotificationTargets.attention(for: row, tone: .silent))
            XCTAssertTrue(request.content.userInfo.isEmpty)
            XCTAssertFalse(request.content.body.contains(row.name))
            XCTAssertFalse(request.identifier.contains(row.key))
            targets.register(request, for: row, scope: group)
            tokens.append(request.identifier)
            rows.append(row)
        }
        XCTAssertEqual(Set(tokens).count, 3)
        let controller = Controller()
        controller.notificationTargets = NotificationTargets(defaults: prefs)
        controller.connections.load(group)
        var opened = [URL]()
        controller.openThreadURL = { opened.append($0); return true }
        var duplicate = rows[0]
        duplicate.deviceID = nil
        var other = rows[0]
        other.deviceID = UUID()
        rows[0].phase = .working
        controller.snapshot.rows = [duplicate, other] + rows.reversed()
        for index in [2, 0, 1] {
            controller.openNotification(tokens[index])
            XCTAssertEqual(opened.last, controller.action(for: rows[index]) == .browser
                           ? rows[index].webLink : rows[index].link)
            XCTAssertFalse(controller.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
            XCTAssertFalse(controller.expanded)
            XCTAssertFalse(controller.pinned)
        }
        XCTAssertEqual(opened.count, 3)
        XCTAssertEqual(controller.snapshot.completed, 0)
        XCTAssertEqual(controller.snapshot.rows.count, 4, "Only the completed result should disappear")
        XCTAssertFalse(NotificationTargets(defaults: prefs).contains(tokens[0]))
    }

    func testNotificationCannotCrossMachinesAccountsOrSources() throws {
        let suite = "test.alerts." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let now = Date()
        var row = Session(.codex, UUID().uuidString, project: "Secret", name: "Secret", phase: .input, updated: now)
        let local = row
        row.deviceID = UUID()
        let request = try XCTUnwrap(NotificationTargets.attention(for: row, tone: .silent))
        let token = request.identifier
        var targets = NotificationTargets(defaults: prefs)
        targets.register(request, for: row, scope: "one", now: now)
        var other = Session(.claude, row.key, project: row.project, name: row.name, phase: .input, updated: now)
        other.deviceID = row.deviceID
        XCTAssertNil(targets.resolve(token, rows: [local, other], scope: "one"))
        XCTAssertNil(targets.resolve(token, rows: [row], scope: "two"))
        XCTAssertNil(targets.resolve(token, rows: [row], scope: "one", now: now + 86400))
        XCTAssertNil(targets.resolve("attention.invalid", rows: [row], scope: "one"))
        let match = try XCTUnwrap(targets.resolve(token, rows: [local, other, row], scope: "one"))
        XCTAssertEqual(SavedConnections().action(for: match, codexInstalled: true), .configureSSH)
        let data = try XCTUnwrap(prefs.data(forKey: "notificationTargets.v1"))
        for value in [row.name, row.key, try XCTUnwrap(row.deviceID?.uuidString)] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(value))
        }
    }
}

extension CompletionBannerTests {
    func testReviewedFinishStaysHiddenOnlyForThatRunAndViewer() throws {
        let suite = "test.reviewed." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let now = Date()
        let row = Session(.t3, "private-session", run: "private-turn", project: "secret", name: "private title",
                          phase: .completed, updated: now)
        var peer = Session(.t3, row.key, project: row.project, name: row.name, phase: .completed, updated: now)
        peer.deviceID = UUID()
        var raw = Snapshot()
        raw.rows = [row, peer]
        var reviewed = ReviewedCompletions(defaults: prefs, now: now)
        reviewed.mark([row], scope: "one")
        XCTAssertEqual(reviewed.visible(raw, scope: "one").rows, [peer])
        XCTAssertEqual(raw.completed, 2, "The snapshot sent to other machines remains intact")
        reviewed.mark([peer], scope: "one")
        var relaunched = ReviewedCompletions(defaults: prefs, now: now + 3)
        XCTAssertTrue(relaunched.visible(raw, scope: "one", now: now + 4).rows.isEmpty)
        XCTAssertEqual(relaunched.visible(raw, scope: "two", now: now + 5).rows, [peer])
        let data = try XCTUnwrap(prefs.dictionary(forKey: "reviewedCompletions.v1"))
        for value in [row.key, row.run!, row.name, row.project, peer.deviceID!.uuidString] {
            XCTAssertFalse(data.description.contains(value))
        }
        raw.rows[0].phase = .input
        raw.rows[1].phase = .working
        XCTAssertEqual(relaunched.visible(raw, scope: "one").rows, raw.rows)
        raw.rows[0] = Session(.t3, row.key, run: "new", project: row.project, name: row.name,
                              phase: .completed, updated: now)
        peer.updated = now + 20
        raw.rows[1] = peer
        XCTAssertEqual(relaunched.visible(raw, scope: "one", now: now + 21).completed, 2)
        _ = relaunched.visible(raw, scope: "one", now: now + Activity.recent + 1)
        XCTAssertEqual(prefs.dictionary(forKey: "reviewedCompletions.v1")?.count, 0)
    }

    @MainActor
    func testOpenAndMarkAllOnlyAcknowledgeTheSelectedFinishes() throws {
        _ = NSApplication.shared
        let controller = Controller()
        var sample = Snapshot.examples()
        let row = Session(.t3, "example", run: "first", project: "Example", name: "One", phase: .completed,
                          updated: Date(), t3Environment: UUID().uuidString)
        sample.rows.append(row)
        controller.snapshot = sample
        controller.openThreadURL = { _ in true }
        controller.visit(row)
        XCTAssertEqual(controller.snapshot.completed, 1)
        XCTAssertFalse(controller.sections.flatMap(\.rows).contains(row))
        XCTAssertNotNil(controller.threadMenu(row).item(withTitle: "Mark as Seen"))
        XCTAssertNil(controller.threadMenu(sample.rows[0]).item(withTitle: "Mark as Seen"))
        let menu = controller.completionMenu()
        let clear = try XCTUnwrap(menu.item(withTitle: "Mark All as Seen"))
        var another = row
        another.deviceID = UUID()
        controller.snapshot.rows.append(another)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(clear.action), to: controller, from: clear))
        XCTAssertEqual(controller.snapshot.completedRows, [another])
        XCTAssertEqual(controller.snapshot.running, sample.running)
        XCTAssertEqual(controller.snapshot.input, sample.input)
        let manual = try XCTUnwrap(controller.threadMenu(another).item(withTitle: "Mark as Seen"))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(manual.action), to: controller, from: manual))
        XCTAssertTrue(controller.completionMenu().items.isEmpty)
    }

    func testClearingAfterRelaunchRemovesOnlyTheMatchingBanner() throws {
        let suite = "test.banners." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        var targets = NotificationTargets(defaults: prefs)
        var list = Completions()
        let now = Date()
        let row = Snapshot.examples(now: now).completedRows[0]
        var next = row
        next.updated = now
        for finish in [row, next] {
            let item = try XCTUnwrap(list.record(finish, now: now))
            let request = try XCTUnwrap(CompletionBanners.discreet.request(for: item))
            targets.register(request, for: finish, scope: "local")
        }
        var fresh = NotificationTargets(defaults: prefs)
        XCTAssertEqual(fresh.removeReviewed([row], scope: "local").count, 1)
        XCTAssertTrue(fresh.contains(try XCTUnwrap(list.items.first?.id)))
    }
}
