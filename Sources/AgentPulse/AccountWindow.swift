import AppKit
import AuthenticationServices
import SwiftUI
import PulseCore

@MainActor
final class AccountWindow: NSObject, NSWindowDelegate, ASWebAuthenticationPresentationContextProviding, ObservableObject {
    enum Step { case ready, browser, connecting, waiting(String), devices }
    @Published private(set) var step: Step
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var devices: [AccountDevice] = []
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private var session: ASWebAuthenticationSession?
    private var job: Task<Void,Never>?
    private var refresh: Task<Void,Never>?
    private var credentials: Pairing?
    private var closed = false
    let replacingFile: Bool
    var currentID: String? { credentials?.accountAccess?.deviceID }
    var onSwitch: ((Pairing?) -> Void)?
    var onSetup: (() -> Void)?
    var onPlan: (() -> Void)?
    @Published private(set) var syncPaused = false
    @Published private(set) var approvedName: String?
    var onClose: (() -> Void)?

    init(credentials: Pairing?, replacingFile: Bool) {
        self.credentials = credentials
        self.replacingFile = replacingFile
        step = credentials == nil ? .ready : .devices
        super.init()
        window.isReleasedWhenClosed = false
        window.title = "Chimebar Account"
        window.delegate = self
        let host = NSHostingView(rootView: AccountView(model: self))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

    func show(attachedTo parent: NSWindow? = nil) {
        NSApp.activate()
        if let parent {
            window.appearance = parent.appearance
            parent.beginSheet(window) { [weak self] _ in self?.window.close() }
        } else { window.makeKeyAndOrderFront(nil) }
        reload()
    }

    func reload() {
        guard let access = credentials?.accountAccess, !closed else { return }
        refresh?.cancel()
        refresh = Task {
            do {
                let (list, plan) = try await access.overview()
                guard !Task.isCancelled else { return }
                syncPaused = plan.syncPaused
                devices = list.sorted { lhs, rhs in
                    if lhs.pending != rhs.pending { return lhs.pending }
                    return lhs.name < rhs.name
                }
                error = nil
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled else { return }
                self.error = "Couldn’t load devices. Check your connection and try again."
            }
        }
    }

    func signIn() {
        guard case .ready = step else { return }
        let attempt = AccountSignIn()
        error = nil
        step = .browser
        let browser = ASWebAuthenticationSession(url: attempt.url, callbackURLScheme: "agentpulse") { [weak self] url, error in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.session = nil
                guard let url, error == nil else {
                    self.step = .ready
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                        self.error = "Couldn’t open sign-in. Try again with Safari as your default browser."
                    }
                    return
                }
                self.finish(attempt, url: url)
            }
        }
        browser.presentationContextProvider = self
        session = browser
        if !browser.start() {
            step = .ready
            session = nil
            error = "Couldn’t start browser sign-in."
        }
    }

    private func finish(_ attempt: AccountSignIn, url: URL) {
        step = .connecting
        job = Task {
            do {
                let result = try await attempt.enroll(callback: url, name: Host.current().localizedName ?? "Mac") {
                    self.step = .waiting(attempt.fingerprint)
                    self.window.makeKeyAndOrderFront(nil)
                }
                do {
                    try Task.checkCancellation()
                    busy = true
                    try await Task.detached { try PairingFile.switchToAccount(result) }.value
                } catch {
                    if let access = result.accountAccess { try? await access.remove(access.deviceID) }
                    throw error
                }
                credentials = result
                busy = false
                step = .devices
                onSwitch?(result)
                show()
            } catch {
                guard !closed else { return }
                busy = false
                step = .ready
                switch error {
                case AccountError.unauthorized: self.error = "Sign-in expired or was declined. Please try again."
                case AccountError.conflict: self.error = "Device limit reached. Remove an old device on a connected Mac."
                default: self.error = "Couldn’t finish setup. Check your network and try again."
                }
            }
        }
    }

    func perform(_ device: AccountDevice?, approve: Bool = false) {
        guard !busy, let config = credentials, let access = config.accountAccess else { return }
        busy = true
        error = nil
        refresh?.cancel()
        job = Task {
            do {
                if let device {
                    if approve {
                        try await config.approve(device)
                        approvedName = device.name
                    } else {
                        try await access.remove(device.id)
                        approvedName = nil
                    }
                    busy = false
                    reload()
                } else {
                    do { try await access.remove(access.deviceID) }
                    catch AccountError.unauthorized { /* Already removed. */ }
                    try PairingFile.remove()
                    credentials = nil
                    busy = false
                    onSwitch?(nil)
                    dismiss()
                }
            } catch {
                busy = false
                self.error = "Couldn’t update this device. Refresh the list and try again."
            }
        }
    }

    func deleteAccount() {
        guard !busy, let access = credentials?.accountAccess else { return }
        busy = true
        error = nil
        refresh?.cancel()
        job = Task {
            defer { busy = false }
            do {
                try await access.deleteAccount()
                try PairingFile.remove()
                credentials = nil
                onSwitch?(nil)
                dismiss()
            } catch {
                self.error = "Couldn’t confirm account deletion. Check your connection and try again."
            }
        }
    }

    private var afterDismissal: (() -> Void)?
    func dismiss(then action: (() -> Void)? = nil) {
        afterDismissal = action
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { return false }
        if window.sheetParent != nil { dismiss(); return false }
        return true
    }
    func windowWillClose(_ notification: Notification) {
        closed = true
        session?.cancel()
        refresh?.cancel()
        job?.cancel()
        window.contentView = nil
        onClose?()
        // AppKit detaches the old sheet after the close notification returns.
        if let action = afterDismissal { DispatchQueue.main.async { action() } }
        afterDismissal = nil
    }
}

private struct AccountView: View {
    @ObservedObject var model: AccountWindow
    @State private var selected: AccountDevice?
    @State private var signOut = false
    @State private var deleting = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                PulseMark()
                Text("Chimebar").font(.headline)
                Spacer()
                Text("Account & Devices").foregroundStyle(.secondary).font(.callout)
            }
            switch model.step {
            case .ready:
                Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 32)).foregroundStyle(.tint)
                #if BILLING_SANDBOX
                Text("Sign in to the sandbox").font(.title2.bold())
                Text("Use your usual Chimebar sign-in. This test is separate from your connected machines. Use only Stripe test payment details.")
                #else
                Text("Bring your Macs together").font(.title2.bold())
                Text("Use the same account on both Macs. Compare the codes before approving a new device.")
                Text("Your device name is visible to the account service. Session titles, projects, IDs, timing and status are encrypted on your Mac.")
                    .font(.callout).foregroundStyle(.secondary)
                if model.replacingFile {
                    Text("Switching this Mac pauses file sync. Sign in on your other Mac to see its sessions again. A private backup of the previous pairing stays on this Mac.")
                        .font(.callout).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                #endif
                Button("Sign In with Browser…", action: model.signIn)
                    .buttonStyle(PulseAction(primary: true)).keyboardShortcut(.defaultAction)
            case .browser, .connecting:
                ProgressView()
                if case .browser = model.step { Text("Complete sign-in in your browser.") }
                else { Text("Connecting this Mac…") }
                Button("Cancel") { model.dismiss() }.disabled(model.busy)
            case .waiting(let fingerprint):
                Text("Approve this Mac").font(.title2.bold())
                Text(fingerprint).font(.system(size: 28, weight: .semibold, design: .monospaced))
                Text("On a connected Mac, right-click Chimebar in the menu bar and choose Review Device Request. Approve only if the codes match.")
                Text("This request expires in 10 minutes.").foregroundStyle(.secondary).font(.callout)
                Button("Cancel") { model.dismiss() }
            case .devices:
                deviceList
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
        }
        .buttonStyle(PulseAction())
        .multilineTextAlignment(.center).padding(22).frame(width: 428).fixedSize()
        .alert("Permanently delete your Chimebar account?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Account", role: .destructive) { model.deleteAccount() }
        } message: {
            #if APP_STORE
            Text("This removes your login and all paired devices. Your local agent conversations stay on each machine. Apple subscriptions must be canceled separately in App Store subscriptions. This can’t be undone.")
            #else
            Text("This removes your login and all paired devices. Your local agent conversations stay on each machine. This can’t be undone.")
            #endif
        }
        .alert("Sign out of Chimebar on this Mac?", isPresented: $signOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { model.perform(nil) }
        } message: {
            Text("This removes the local sync key and revokes this Mac’s access. Signing out the last Mac also disconnects collectors. Your browser sign-in is separate.")
        }
        .alert(selected?.pending == true ? "Approve this device?" : "Remove this device?",
               isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
               presenting: selected) { device in
            Button("Cancel", role: .cancel) {}
            if device.pending {
                Button("Approve") { model.perform(device, approve: true) }
            } else {
                Button("Remove", role: .destructive) { model.perform(device) }
            }
        } message: { device in
            if device.pending {
                if device.collector == true {
                    Text("Only approve \(device.name) if its terminal shows \(device.fingerprint). The collector receives the group key and can publish activity. It cannot manage devices.")
                } else {
                    Text("Only approve \(device.name) if it shows \(device.fingerprint). It will be able to read and publish activity and approve other devices.")
                }
            } else {
                Text("\(device.name) will lose its connection. This cannot erase keys or data it already received.")
            }
        }
    }

    private var deviceList: some View {
        VStack(spacing: 12) {
            HStack {
                Text("Account devices").font(.title3.bold())
                Spacer()
                Button(action: model.reload) { Image(systemName: "arrow.clockwise") }.help("Refresh devices")
            }
            if model.syncPaused {
                HStack {
                    Text("Local monitoring is on. Pro unlocks sync.").font(.callout)
                    Spacer()
                    Button("View Plan…") {
                        model.dismiss(then: model.onPlan)
                    }.buttonStyle(PulseAction(primary: true))
                }
            } else if let name = model.approvedName {
                Label("Approved \(name). Set up access when it comes online.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green).lineLimit(2)
            } else {
                Text("Pair another Mac or VM to monitor it. Set up access to continue sessions from this Mac.")
                    .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.devices) { device in
                        HStack {
                            Image(systemName: device.collector == true ? "server.rack" : device.pending ? "hand.raised" : "desktopcomputer")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name).lineLimit(1)
                                Text(device.pending ? device.fingerprint : device.id == model.currentID ? "This Mac" : device.collector == true ? "Collector" : "Approved")
                                    .font(.callout.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if device.pending {
                                Button("Decline") { model.perform(device) }
                                Button("Review") { selected = device }.buttonStyle(PulseAction(primary: true))
                            } else if device.id != model.currentID {
                                Button("Remove") { selected = device }
                            }
                        }.padding(10).frame(height: 58).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }.frame(height: min(300, CGFloat(max(model.devices.count, 1)) * 64))
            HStack {
                Button("Delete Account…", role: .destructive) { deleting = true }
                    .buttonStyle(.link).foregroundStyle(.red).font(.callout)
                Spacer()
                #if APP_STORE
                Link("Apple Subscriptions", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                    .font(.callout)
                #endif
            }
            HStack {
                Button("Sign Out…") { signOut = true }
                Spacer()
                if !model.syncPaused && (model.approvedName != nil || model.devices.contains(where: { !$0.pending && $0.id != model.currentID })) {
                    Button("Set Up Access…") {
                        model.dismiss(then: model.onSetup)
                    }.buttonStyle(PulseAction(primary: true))
                }
                Button("Done") { model.dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(PulseAction(primary: true))
            }
        }.multilineTextAlignment(.leading).disabled(model.busy)
    }
}
