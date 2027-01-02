import Foundation
import Darwin

/// Watch only session metadata. Re-open descriptors when SQLite rotates its
/// write-ahead log or a provider replaces a file. No transcript or -shm watches.
@MainActor
public final class SessionWatcher {
    private let claudeSessions: URL?
    private let paths: [String: Source]
    private var watches: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: Set<Source> = []
    private var delivery: Task<Void, Never>?
    private var lastDelivery = ContinuousClock.now - .seconds(1)
    private let changed: (Set<Source>) -> Void

    public convenience init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            changed: @escaping (Set<Source>) -> Void) {
        #if APP_STORE
        self.init(directory: StoreSources.directory, changed: changed)
        #else
        self.init(directory: { home.appendingPathComponent(StoreSources.folder($0)) }, changed: changed)
        #endif
    }

    // Tests supply isolated provider folders without reading real user bookmarks.
    init(directory: (Source) -> URL?, changed: @escaping (Set<Source>) -> Void) {
        self.changed = changed
        claudeSessions = directory(.claude)
        var paths: [String: Source] = [:]
        for (source, names) in [
            (Source.t3, ["statev2.sqlite"]),
            (.codex, ["state_5.sqlite", "thread_history_1.sqlite"]),
            (.claude, []),
            (.cursor, [])
        ] {
            guard let dir = directory(source) else { continue }
            paths[dir.path] = source
            for name in names {
                for suffix in ["", "-wal"] { paths[dir.appendingPathComponent(name + suffix).path] = source }
            }
        }
        self.paths = paths
        reconnect()
    }

    /// Also called by the fallback poll for providers installed after launch.
    public func reconnect() {
        var targets = paths
        // An idle Claude process can start work without creating a new PID file.
        if let claudeSessions {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: claudeSessions.path)) ?? []
            for name in files.filter({ $0.hasSuffix(".json") }).prefix(64) {
                targets[claudeSessions.appendingPathComponent(name).path] = .claude
            }
        }
        for (path, source) in targets where watches[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let mask: DispatchSource.FileSystemEvent = [.write, .delete, .rename, .revoke]
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: .main)
            watch.setCancelHandler { close(fd) }
            watch.setEventHandler { [weak self] in
                guard let self, let current = self.watches[path], current.handle == UInt(fd) else { return }
                if !current.data.isDisjoint(with: [.delete, .rename, .revoke]) {
                    self.watches.removeValue(forKey: path)?.cancel()
                } else if source != .claude && !source.isIntegration && !path.hasSuffix(".sqlite") && !path.hasSuffix("-wal") {
                    // Directory activity is only relevant when a watched DB or
                    // WAL appears. Ignore unrelated files, including SQLite -shm.
                    let count = self.watches.count
                    self.reconnect()
                    guard self.watches.count > count else { return }
                }
                self.signal(source)
            }
            watches[path] = watch
            watch.resume()
        }
    }

    private func signal(_ source: Source) {
        pending.insert(source)
        guard delivery == nil else { return }
        // Anchor the deadline to the first write. A continuous stream of
        // tokens must neither postpone discovery nor trigger a read per token.
        let deadline = max(ContinuousClock.now + .milliseconds(65), lastDelivery + .milliseconds(350))
        delivery = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            let batch = pending
            pending.removeAll()
            delivery = nil
            lastDelivery = .now
            reconnect()
            changed(batch)
        }
    }

    deinit {
        delivery?.cancel()
        for watch in watches.values { watch.cancel() }
    }
}
