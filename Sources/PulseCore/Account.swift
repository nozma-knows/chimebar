import Foundation
import CryptoKit

private extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(url64: String) throws {
        var value = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while value.count % 4 != 0 { value.append("=") }
        guard let data = Data(base64Encoded: value), data.url64 == url64 else { throw ReadError.invalid }
        self = data
    }

    static var randomKey: Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
}

private func digest(_ text: String) -> String { Data(SHA256.hash(data: Data(text.utf8))).url64 }

public enum AccountError: Error {
    case unauthorized, conflict, unavailable
}

public struct AccountDevice: Identifiable, Decodable, Sendable {
    public let id: String
    public let name: String
    public let pending: Bool
    let publicKey: String
    public internal(set) var collector: Bool? = nil

    // Compare a short fingerprint of the new Mac's key on both displays.
    public var fingerprint: String {
        let bytes = SHA256.hash(data: Data((id + "." + publicKey).utf8))
        let digits = bytes.prefix(4).map { String(format: "%02X", $0) }.joined()
        return String(digits.prefix(4)) + " " + String(digits.suffix(4))
    }
}

public struct AccountAccess: Sendable {
    #if !BILLING_SANDBOX
    static let betaHost = "agentpulse-accounts.nozma-knows.workers.dev"
    static let productionHost = "agentpulse-production.nozma-knows.workers.dev"
    static let host = Bundle.main.object(forInfoDictionaryKey: "AgentPulseProduction") as? Bool == true
        ? productionHost : betaHost
    #endif
    let account: String
    let token: String
    // A saved device credential belongs only to the server that issued it.
    private(set) var serviceHost = Self.host
    fileprivate mutating func restoreHost(_ candidate: String?) {
        #if !BILLING_SANDBOX
        if candidate == Self.betaHost { serviceHost = Self.betaHost }
        #endif
    }
    public var needsServiceMigration: Bool { serviceHost != Self.host }
    public var deviceID: String { digest(token) }
    public var collectorAccountHash: String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public func acceptsCollectorCode(_ input: String) -> Bool {
        let parts = input.components(separatedBy: ".")
        return parts.count == 2 && parts[0] == account && Self.valid(parts[1])
    }

    public static func collectorURL(challenge: String) -> URL? {
        guard valid(challenge) else { return nil }
        return URL(string: "https://\(host)/signin?collector=1&challenge=\(challenge)")
    }
    var socket: URL { URL(string: "wss://\(serviceHost)/v2/\(account)/sync")! }

    static func valid(_ s: String) -> Bool {
        s.utf8.count == 43 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    func post(_ route: String, _ body: [String:String] = [:]) async throws -> Data {
        var origin = "https://" + serviceHost
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment["AGENTPULSE_TEST_ORIGIN"],
           let url = URL(string: fixture), let port = url.port, fixture == "http://127.0.0.1:\(port)" {
            origin = fixture
        }
        #endif
        guard Self.valid(account), Self.valid(token),
              let url = URL(string: "\(origin)/v2/\(account)/\(route)") else { throw ReadError.invalid }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        let (data,response) = try await Self.session.data(for: req)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 401, 403: throw AccountError.unauthorized
        case 409: throw AccountError.conflict
        default: throw AccountError.unavailable
        }
    }

    public func devices() async throws -> [AccountDevice] {
        struct List: Decodable { let devices: [AccountDevice] }
        return try JSONDecoder().decode(List.self, from: await post("devices")).devices
    }

    public func remove(_ id: String) async throws { _ = try await post("remove", ["id":id]) }

    private func wrappingKey(_ privateKey: Curve25519.KeyAgreement.PrivateKey,
                             peer: Data, recipient: String) throws -> SymmetricKey {
        let other = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: other)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(account.utf8),
            // Protocol context is shared with existing Macs and Linux collectors.
            sharedInfo: Data(("AgentPulse device approval v2/" + recipient).utf8), outputByteCount: 32)
    }

    func wrap(_ key: Data, for device: AccountDevice) throws -> String {
        guard device.pending, key.count == 32 else { throw ReadError.invalid }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let wrapping = try wrappingKey(ephemeral, peer: Data(url64: device.publicKey), recipient: device.id)
        guard let sealed = try AES.GCM.seal(key, using: wrapping).combined else { throw ReadError.invalid }
        return (ephemeral.publicKey.rawRepresentation + sealed).url64
    }

    func unwrap(_ envelope: String, using key: Curve25519.KeyAgreement.PrivateKey) throws -> Data {
        let data = try Data(url64: envelope)
        guard data.count == 92 else { throw ReadError.invalid }
        let wrapping = try wrappingKey(key, peer: data.prefix(32), recipient: deviceID)
        return try AES.GCM.open(.init(combined: data.dropFirst(32)), using: wrapping)
    }
}

public extension Pairing {
    var accountAccess: AccountAccess? {
        let parts = endpoint.path.split(separator: "/")
        guard parts.count == 3, AccountAccess.valid(String(parts[1])) else { return nil }
        var access = AccountAccess(account: String(parts[1]), token: token)
        access.restoreHost(endpoint.host)
        return endpoint.absoluteString == access.socket.absoluteString ? access : nil
    }

    func approve(_ device: AccountDevice) async throws {
        guard let access = accountAccess else { throw ReadError.invalid }
        _ = try await access.post("approve", ["id":device.id, "envelope":access.wrap(key, for: device)])
    }
}

// The browser returns a two-minute grant. Only this sign-in attempt has the
// matching verifier. Device tokens and content keys never enter browser URLs.
public struct AccountSignIn: Sendable {
    private let verifier = Data.randomKey.url64
    private let token = Data.randomKey.url64
    private let privateKey = Curve25519.KeyAgreement.PrivateKey()
    public init() {}
    public var url: URL {
        URL(string: "https://\(AccountAccess.host)/signin?challenge=\(digest(verifier))")!
    }
    public var fingerprint: String {
        AccountDevice(id: digest(token), name: "", pending: true,
                      publicKey: privateKey.publicKey.rawRepresentation.url64).fingerprint
    }

    func grant(_ callback: URL) throws -> (AccountAccess, String) {
        guard let c = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              c.scheme == "agentpulse", c.host == "signed-in", c.user == nil, c.password == nil,
              c.port == nil, c.path.isEmpty, c.fragment == nil, let items = c.queryItems, items.count == 2,
              let account = items.first(where: { $0.name == "account" })?.value, AccountAccess.valid(account),
              let code = items.first(where: { $0.name == "code" })?.value, AccountAccess.valid(code)
        else { throw ReadError.invalid }
        return (AccountAccess(account: account, token: token), code)
    }

    public func enroll(callback: URL, name: String, waiting: @MainActor () -> Void) async throws -> Pairing {
        struct Result: Decodable { let state: String; let envelope: String? }
        let (access, code) = try grant(callback)
        let data = try await access.post("enroll", ["code":code, "verifier":verifier,
            "name":String(name.prefix(48)), "publicKey":privateKey.publicKey.rawRepresentation.url64])
        do {
            try Task.checkCancellation()
            let initial = try JSONDecoder().decode(Result.self, from: data)
            if initial.state == "first" {
                return Pairing(endpoint: access.socket, token: token, key: Data.randomKey)
            }
            guard initial.state == "pending" else { throw ReadError.invalid }
            await waiting()
            let deadline = Date() + 600
            while Date() < deadline {
                try await Task.sleep(for: .seconds(3))
                let reply = try await access.post("status")
                try Task.checkCancellation()
                let result = try JSONDecoder().decode(Result.self, from: reply)
                if result.state == "approved", let envelope = result.envelope {
                    return Pairing(endpoint: access.socket, token: token,
                                   key: try access.unwrap(envelope, using: privateKey))
                }
            }
            throw AccountError.unauthorized
        } catch {
            Task.detached { try? await access.remove(access.deviceID) }
            throw error
        }
    }
}
