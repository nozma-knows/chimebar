import PulseCore
import SwiftUI
import SystemConfiguration

extension LocalAddress {
    static var thisMac: LocalAddress? {
        guard let name = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return LocalAddress(user: NSUserName(), host: name + ".local")
    }
}

enum AddressKind: String, Identifiable {
    case ssh = "SSH"
    case screen = "Screen Sharing"
    var id: String { rawValue }
    var service: String { self == .ssh ? "_ssh._tcp." : "_rfb._tcp." }
    var port: Int { self == .ssh ? 22 : 5900 }

    func suggestion(_ address: LocalAddress) -> String {
        self == .ssh ? address.ssh : address.host
    }

    func nearbyHost(_ value: String, port: Int, excluding ownHost: String?) -> String? {
        let host = value.hasSuffix(".") ? String(value.dropLast()) : value
        guard port == self.port, host.lowercased() != ownHost?.lowercased(),
            LocalAddress.isLocalHost(host)
        else { return nil }
        return host
    }
}

enum SSHAliases {
    // Parse literal Host names only. Never execute ssh -G, follow Include, or evaluate Match exec.
    static func parse(_ config: String) -> [String] {
        var aliases: [String: String] = [:]
        for line in config.split(whereSeparator: \.isNewline) {
            let content = line.prefix { $0 != "#" }.drop(while: \.isWhitespace)
            let directive = content.prefix { !$0.isWhitespace && $0 != "=" }
            guard directive.lowercased() == "host" else { continue }
            var args = content.dropFirst(directive.count).drop(while: \.isWhitespace)
            if args.first == "=" { args = args.dropFirst() }
            // Don't split quoted patterns with spaces into invented aliases.
            guard !args.contains("\""), !args.contains("'"), !args.contains("\\") else { continue }
            for arg in args.split(whereSeparator: \.isWhitespace) {
                let alias = String(arg)
                guard ConnectionTarget.validHost(alias) else { continue }
                aliases[alias.lowercased()] = alias
            }
        }
        return aliases.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // Only propose names for a pattern already present in the user's config.
    // A suggestion never initiates a connection.
    static func coderAliases(_ config: String, machines: [String]) -> [String] {
        let names = machines.filter { !$0.contains(".") && ConnectionTarget.validHost($0) }
        var suggestions = Set<String>()
        for line in config.split(whereSeparator: \.isNewline) {
            let parts = line.prefix { $0 != "#" }.split { $0.isWhitespace || $0 == "=" }
            guard parts.first?.lowercased() == "host" else { continue }
            for pattern in parts.dropFirst() where ["*.coder", "coder.*"].contains(pattern.lowercased()) {
                for name in names {
                    suggestions.insert(pattern.replacingOccurrences(of: "*", with: name))
                }
            }
        }
        return suggestions.sorted()
    }

    static func read(machines: [String] = []) -> [String] {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
            let handle = try? FileHandle(forReadingFrom: file)
        else { return [] }
        defer { try? handle.close() }
        let limit = 1024 * 1024
        guard let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return [] }
        let config = String(decoding: data, as: UTF8.self)
        return parse(config) + coderAliases(config, machines: machines)
    }
}

// Browsing and resolving DNS-SD records does not establish a login or desktop connection.
@MainActor
final class NearbyServices: NSObject, ObservableObject, @preconcurrency NetServiceBrowserDelegate,
    @preconcurrency NetServiceDelegate
{
    @Published private(set) var results = [String: String]()
    @Published private(set) var searching = false
    @Published private(set) var message: String?
    private var kind = AddressKind.ssh
    private var browser: NetServiceBrowser?
    private var pending: [NetService] = []
    private var timeout: Task<Void, Never>?

    func search(_ kind: AddressKind) {
        stop()
        self.kind = kind
        results = [:]
        searching = true
        message = nil
        let search = NetServiceBrowser()
        browser = search
        search.delegate = self
        search.searchForServices(ofType: kind.service, inDomain: "local.")
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            guard let self else { return }
            stop()
            if results.isEmpty {
                let setting = kind == .ssh ? "Remote Login" : "Screen Sharing"
                message =
                    "No nearby service found. Check \(setting) on the other Mac and Local Network permission here."
            }
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        browser?.delegate = nil
        browser?.stop()
        browser = nil
        for service in pending {
            service.delegate = nil
            service.stop()
        }
        pending.removeAll()
        searching = false
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        guard browser === self.browser else { return }
        stop()
        message = "Couldn’t search nearby. Check System Settings → Privacy & Security → Local Network."
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard browser === self.browser, pending.count < 64 else { return }
        pending.append(service)
        service.delegate = self
        service.resolve(withTimeout: 4)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard pending.contains(where: { $0 === sender }), let name = sender.hostName,
            let host = kind.nearbyHost(name, port: sender.port, excluding: LocalAddress.thisMac?.host)
        else { return }
        results[host] = sender.name
    }
}

struct AddressFinder: View {
    let kind: AddressKind
    let machine: String
    let address: LocalAddress?
    let use: (String) -> Void
    @StateObject private var nearby = NearbyServices()
    @State private var aliases = [String]()
    @State private var filter = ""
    @FocusState private var filtering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find \(kind.rawValue) for \(machine)").font(.headline).lineLimit(2)
            if let address {
                choice(kind.suggestion(address), "Shared by this paired machine", "desktopcomputer")
                Divider()
            } else {
                Text(
                    "For the exact login, right-click Chimebar on the other Mac and choose Share This Mac’s Address."
                )
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button {
                    nearby.search(kind)
                } label: {
                    Label("Search Nearby", systemImage: "bonjour")
                }.disabled(nearby.searching)
                if nearby.searching { ProgressView().controlSize(.small) }
            }
            if let message = nearby.message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
            if !aliases.isEmpty || !nearby.results.isEmpty {
                ConnectionField(icon: "magnifyingglass", focused: filtering) {
                    TextField("Filter addresses", text: $filter).focused($filtering)
                }.onTapGesture { filtering = true }
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(aliases.filter(matches), id: \.self) { alias in
                            choice(alias, "SSH config", "terminal")
                        }
                        ForEach(
                            nearby.results.keys.sorted().filter {
                                matches($0) || matches(nearby.results[$0] ?? "")
                            }, id: \.self
                        ) { host in
                            choice(host, "Nearby · " + (nearby.results[host] ?? ""), "network")
                        }
                    }
                }.frame(height: min(174, CGFloat(aliases.count + nearby.results.count) * 54))
            } else if kind == .ssh {
                Text("No saved SSH aliases found.").font(.callout).foregroundStyle(.secondary)
            }
            Text(
                kind == .ssh
                    ? "Check the destination before saving. Nearby hosts use your SSH defaults unless you add a username."
                    : "Check the hostname before saving. Nearby names don’t verify a machine’s identity."
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 360)
        .task {
            if kind == .ssh { aliases = await Task.detached(priority: .utility) { SSHAliases.read() }.value }
        }
        .onDisappear { nearby.stop() }
    }

    private func matches(_ value: String) -> Bool {
        filter.isEmpty || value.localizedCaseInsensitiveContains(filter)
    }

    private func choice(_ value: String, _ detail: String, _ icon: String) -> some View {
        Button {
            use(value)
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(.tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text("Use").foregroundStyle(.tint)
            }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(value)
    }
}
