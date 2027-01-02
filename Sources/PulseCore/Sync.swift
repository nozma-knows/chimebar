import Foundation
import CryptoKit

public struct Pairing: Codable, Sendable {
    public let endpoint: URL
    let token: String
    let key: Data
    public var preferenceScope: String {
        SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
    }

    public static func load(_ data: Data, allowAccount: Bool = false) throws -> Pairing {
        let config = try JSONDecoder().decode(Pairing.self, from: data)
        let url = config.endpoint
        guard url.scheme == "wss", url.host?.hasSuffix(".workers.dev") == true,
              (url.path == "/v1/sync" || (allowAccount && config.accountAccess != nil)), url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil, url.port == nil,
              config.key.count == 32, config.token.count == 43,
              config.token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw ReadError.invalid }
        return config
    }
}

// Deliberately whitelist fields. Never serialize CLI output, local paths,
// machine credentials or navigable URLs. Dates are seconds since Unix epoch.
struct WireRow: Codable, Equatable {
    let source: Source
    let t3Environment: String?
    let claudeRemote: String?
    let key: String
    let project: String
    let name: String
    let phase: Phase
    let started: Date?
    let updated: Date

    // A provider may advance its activity timestamp on every local poll.
    // Clients calculate elapsed time locally, so only meaningful changes send.
    func matches(_ other: WireRow) -> Bool {
        key == other.key && source == other.source && t3Environment == other.t3Environment &&
        claudeRemote == other.claudeRemote && project == other.project &&
        name == other.name && phase == other.phase && started == other.started &&
        (phase.ongoing || updated == other.updated)
    }

    func session(on peer: DeviceUpdate) -> Session {
        var session = Session(source, key, project: project, name: name, phase: phase, started: started,
                              updated: updated, t3Environment: t3Environment, claudeRemote: claudeRemote)
        session.deviceID = peer.device
        session.machine = peer.name
        return session
    }

    init(_ row: Session) {
        source = row.source
        t3Environment = row.route?.environment
        claudeRemote = row.claudeRemote
        key = row.key
        project = String(row.project.prefix(100))
        name = String(row.name.prefix(180))
        phase = row.phase
        started = row.started
        updated = row.updated
    }
}

struct DeviceUpdate: Codable {
    let version: Int
    let device: UUID
    let name: String
    let time: Date
    let rows: [WireRow]
    // Keep unknown source values out of the v1.0 clients' required array.
    var extraRows: [WireRow]? = nil
    var allRows: [WireRow] { rows + (extraRows ?? []) }
    var bookmarks: [Conversation]? = nil
    var address: LocalAddress? = nil

    func seal(_ key: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let box = try AES.GCM.seal(encoder.encode(self), using: SymmetricKey(data: key))
        guard let data = box.combined, data.count <= 131072 else { throw ReadError.invalid }
        return data
    }

    static func open(_ data: Data, key: Data) throws -> DeviceUpdate {
        let plain = try AES.GCM.open(.init(combined: data), using: SymmetricKey(data: key))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(Self.self, from: plain)
    }
}

struct Peers {
    var entries: [UUID: DeviceUpdate] = [:]

    mutating func accept(_ update: DeviceUpdate, local: UUID, now: Date) -> Bool {
        guard update.version == 1, update.device != local,
              abs(update.time.timeIntervalSince(now)) < 90,
              update.time > (entries[update.device]?.time ?? .distantPast),
              update.allRows.count <= 100, !update.name.isEmpty, update.name.count <= 64,
              (update.bookmarks ?? []).count <= 16,
              update.allRows.allSatisfy({ row in
                  !row.key.isEmpty && row.key.count <= 1024 && row.name.count <= 180 &&
                  row.project.count <= 100 && row.updated <= now + 90 &&
                  (row.started.map { $0.timeIntervalSince1970 >= 0 && $0 <= now + 90 } ?? true)
              }) else { return false }
        entries[update.device] = update
        return true
    }

    mutating func merge(_ local: Snapshot, now: Date) -> Snapshot {
        entries = entries.filter { now.timeIntervalSince($0.value.time) < 150 }
        guard !entries.isEmpty else { return local }
        var result = local
        var seen = Set<String>()
        for peer in entries.values {
            for row in peer.allRows {
                guard row.phase.ongoing || now.timeIntervalSince(row.updated) <= Activity.recent else { continue }
                let session = row.session(on: peer)
                if seen.insert(session.id).inserted { result.rows.append(session) }
            }
        }
        result.rows.sort(by: Activity.ordered)
        return result
    }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
public final class DeviceSync {
    private let config: Pairing
    private let id: UUID
    private let name: String
    private var peers = Peers()
    private var rows: [WireRow] = []
    private var bookmarks: [Conversation] = []
    private var address: LocalAddress?
    private var lastSent = Date.distantPast
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    public private(set) var connected = false
    public var machines: [String] { peers.entries.values.map(\.name).sorted() }
    public var hosts: [UUID: String] { peers.entries.mapValues(\.name) }
    public func lastUpdate(for device: UUID) -> Date? { peers.entries[device]?.time }
    public var suggestedAddresses: [UUID: LocalAddress] {
        peers.entries.compactMapValues { update in
            guard let address = update.address else { return nil }
            return LocalAddress(user: address.user, host: address.host)
        }
    }
    public var sharedBookmarks: [Conversation] {
        peers.entries.values.flatMap { $0.bookmarks ?? [] }.filter { $0.url != nil }
    }
    public var onChange: (() -> Void)?
    public var onDevicesChanged: (() -> Void)?
    public var onTransition: ((Session) -> Void)?

    public init(config: Pairing, id: UUID, name: String) {
        self.config = config
        self.id = id
        self.name = String(name.prefix(64))
    }

    private var paused = false
    private var retry: Task<Void, Never>?

    public func pauseCloudSync(_ value: Bool) {
        guard value != paused else { return }
        paused = value
        retry?.cancel()
        if value { socket?.cancel(with: .goingAway, reason: nil) }
    }

    public func start() {
        guard loop == nil else { return }
        loop = Task {
            var delay = 2
            while !Task.isCancelled {
                if paused {
                    let wait = Task { try? await Task.sleep(for: .seconds(300)); return }
                    retry = wait
                    await wait.value
                    if paused && !Task.isCancelled { onDevicesChanged?() }
                    continue
                }
                var request = URLRequest(url: config.endpoint, timeoutInterval: 20)
                request.setValue("Bearer " + config.token, forHTTPHeaderField: "Authorization")
                let ws = session.webSocketTask(with: request)
                ws.maximumMessageSize = 131072
                socket = ws
                ws.resume()
                do {
                    let initial = rows
                    try await send(ws)
                    guard !Task.isCancelled else { return }
                    if rows != initial { try await send(ws) }
                    connected = true
                    if config.accountAccess != nil { onDevicesChanged?() }
                    onChange?()
                    delay = 2
                    while !Task.isCancelled {
                        switch try await ws.receive() {
                        case .string("devices") where config.accountAccess != nil: onDevicesChanged?()
                        case .string("refresh"): try await send(ws)
                        case .data(let data):
                            guard let update = try? DeviceUpdate.open(data, key: config.key) else { continue }
                            let previous = peers.entries[update.device]
                            guard peers.accept(update, local: id, now: Date()) else { continue }
                            onChange?()
                            if let previous, update.time.timeIntervalSince(previous.time) < 150 {
                                for row in update.allRows where [.input, .completed, .failed].contains(row.phase) {
                                    let old = previous.allRows.first { $0.source == row.source && $0.key == row.key }
                                    let newFinish = row.phase == .completed && old?.phase == .completed &&
                                        row.updated > previous.time && row.updated > (old?.updated ?? .distantPast)
                                    if newFinish || (old?.phase != row.phase && (row.phase == .input || old?.phase.ongoing == true)) {
                                        onTransition?(row.session(on: update))
                                    }
                                }
                            }
                        default: break
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    if config.accountAccess != nil && ([4001,4002].contains(ws.closeCode.rawValue) ||
                        (ws.response as? HTTPURLResponse)?.statusCode == 402 ||
                        (ws.response as? HTTPURLResponse)?.statusCode == 401) { onDevicesChanged?() }
                    ws.cancel(with: .goingAway, reason: nil)
                }
                connected = false
                socket = nil
                peers = Peers()
                onChange?()
                let wait = Task { [delay] in try? await Task.sleep(for: .seconds(delay)); return }
                retry = wait
                await wait.value
                delay = min(60, delay * 2)
            }
        }
    }

    public func stop() {
        onChange = nil
        onDevicesChanged = nil
        onTransition = nil
        loop?.cancel()
        retry?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        session.invalidateAndCancel()
        connected = false
        peers = Peers()
    }

    public func publish(_ local: Snapshot, bookmarks saved: [Conversation] = [], address suggestion: LocalAddress? = nil) {
        let next = local.rows.filter { $0.deviceID == nil }.prefix(100).map(WireRow.init)
        let pins = Array(saved.filter { $0.url != nil }.prefix(16))
        let changed = address != suggestion || pins != bookmarks || !next.elementsEqual(rows, by: { $0.matches($1) })
        address = suggestion
        bookmarks = pins
        rows = next
        guard connected, let ws = socket, changed || Date().timeIntervalSince(lastSent) > 60 else { return }
        Task {
            do { try await send(ws) }
            catch { ws.cancel(with: .goingAway, reason: nil) }
        }
    }

    public func combined(_ local: Snapshot) -> Snapshot { peers.merge(local, now: Date()) }

    private func send(_ ws: URLSessionWebSocketTask) async throws {
        let extra = rows.filter { $0.source.isIntegration }
        let update = DeviceUpdate(version: 1, device: id, name: name, time: Date(),
                                  rows: rows.filter { !$0.source.isIntegration }, extraRows: extra.isEmpty ? nil : extra,
                                  bookmarks: bookmarks.isEmpty ? nil : bookmarks, address: address)
        try await ws.send(.data(update.seal(config.key)))
        lastSent = update.time
    }
}
