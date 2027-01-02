import AppKit
import AVFoundation
import CryptoKit
import UserNotifications

enum AlertEvent: String, CaseIterable {
    case attention, completion

    var title: String { self == .attention ? "Needs attention" : "Completed" }
    var defaultTone: AlertTone { self == .attention ? .chime : .bloom }

    func tone(in defaults: UserDefaults = .standard) -> AlertTone {
        if let data = defaults.data(forKey: rawValue + "Tone"),
           let saved = try? JSONDecoder().decode(AlertTone.self, from: data) { return saved }
        // A mute saved by older versions takes precedence over the new defaults.
        return defaults.object(forKey: rawValue + "Sound") as? Bool == false ? .silent : defaultTone
    }

    func save(_ tone: AlertTone, in defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(tone) else { return }
        let previous = self.tone(in: defaults)
        defaults.set(data, forKey: rawValue + "Tone")
        defaults.set(tone != .silent, forKey: rawValue + "Sound")
        if case .custom = previous, previous != tone, let url = previous.file {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

enum AlertTone: Equatable, Codable {
    case chime, bloom, system, silent, custom(UUID)

    var title: String {
        switch self {
        case .chime: "Chime"
        case .bloom: "Bloom"
        case .system: "macOS default"
        case .silent: "Silent"
        case .custom: "Custom"
        }
    }

    static var soundsFolder: URL {
        #if CHIMEBAR_DEV
        DevProfile.storage.appendingPathComponent("Sounds")
        #else
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds")
        #endif
    }

    func location(in folder: URL, bundle: Bundle = .main) -> URL? {
        switch self {
        case .chime, .bloom: return bundle.url(forResource: "Chimebar" + title, withExtension: "wav")
        case .custom(let id): return folder.appendingPathComponent("Chimebar-\(id.uuidString).wav")
        case .system, .silent: return nil
        }
    }

    var file: URL? { location(in: Self.soundsFolder) }

    // Notification Center can accept a bundle filename but play the system alert.
    // Give it a user Sounds file, with a fresh name if the bundled audio changes.
    func notificationFile(in folder: URL, resources: URL? = Bundle.main.resourceURL) throws -> URL? {
        switch self {
        case .silent, .system: return nil
        case .custom:
            guard let url = location(in: folder), FileManager.default.isReadableFile(atPath: url.path)
            else { throw CocoaError(.fileReadNoSuchFile) }
            return url
        case .chime, .bloom:
            guard let resources else { throw CocoaError(.fileReadNoSuchFile) }
            let source = resources.appendingPathComponent("Chimebar" + title + ".wav")
            let bytes = try Data(contentsOf: source)
            let version = SHA256.hash(data: bytes).prefix(6).map { String(format: "%02x", $0) }.joined()
            let url = folder.appendingPathComponent("Chimebar-\(title)-\(version).wav")
            let manager = FileManager.default
            if !manager.fileExists(atPath: url.path) {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                try bytes.write(to: url, options: .withoutOverwriting)
            }
            guard try Data(contentsOf: url, options: .mappedIfSafe) == bytes else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return url
        }
    }

    func resolvedSound() throws -> UNNotificationSound? {
        if self == .silent { return nil }
        guard let url = try notificationFile(in: Self.soundsFolder) else { return .default }
        return UNNotificationSound(named: .init(rawValue: url.lastPathComponent))
    }

    var sound: UNNotificationSound? {
        // Keep a live alert audible if its imported file has gone missing.
        do { return try resolvedSound() } catch { return .default }
    }

    // Convert the selected file to small, uncompressed PCM. No external path,
    // original filename or metadata is stored in preferences or sent to peers.
    static func imported(from source: URL, folder: URL = soundsFolder) throws -> Self {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        guard (1...2).contains(format.channelCount), (8000...96000).contains(format.sampleRate),
              input.length > 0, Double(input.length) < 30 * format.sampleRate,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(input.length)),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: format.sampleRate,
                                      channels: format.channelCount, interleaved: true)
        else { throw CocoaError(.fileReadCorruptFile) }
        try input.read(into: buffer)
        guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let tone = AlertTone.custom(UUID())
        guard let url = tone.location(in: folder) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let output = try AVAudioFile(forWriting: url, settings: pcm.settings)
            try output.write(from: buffer)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return tone
    }
}
