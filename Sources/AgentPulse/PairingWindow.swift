import AppKit
import SwiftUI
import PulseCore
import UniformTypeIdentifiers

@MainActor
final class PairingWindow: NSObject, NSWindowDelegate, ObservableObject {
    enum Step {
        case choose, reading, review(Pairing), saving
    }

    @Published private(set) var step = Step.choose
    @Published private(set) var error: String?
    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                                  backing: .buffered, defer: false)
    private var readTask: Task<Void, Never>?
    private let save: @Sendable (Data) throws -> Void
    private let finish: (Pairing?) -> Void
    private var result: Pairing?

    init(save: @escaping @Sendable (Data) throws -> Void = { try PairingFile.save($0) },
         finish: @escaping (Pairing?) -> Void) {
        self.save = save
        self.finish = finish
        super.init()
        window.title = "Pair This Mac"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let host = NSHostingView(rootView: PairingView(model: self))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
    }

    func show(attachedTo parent: NSWindow? = nil) {
        NSApp.activate()
        if let parent {
            window.appearance = parent.appearance
            parent.beginSheet(window) { [weak self] _ in self?.window.close() }
        } else { window.makeKeyAndOrderFront(nil) }
    }

    func chooseFile() {
        guard case .choose = step, window.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.prompt = "Review"
        picker.message = "Choose the private pairing file from your first Mac."
        picker.allowedContentTypes = [UTType(filenameExtension: "agentpulse-key") ?? .data]
        picker.beginSheetModal(for: window) { [weak self, weak picker] response in
            if response == .OK, let url = picker?.url { self?.load(url) }
        }
    }

    func load(_ url: URL) {
        guard case .choose = step else { return }
        error = nil
        step = .reading
        readTask = Task { [weak self] in
            let credentials = await Task.detached(priority: .userInitiated) {
                try? PairingFile.importKey(at: url)
            }.value
            guard let self, !Task.isCancelled else { return }
            if let credentials {
                step = .review(credentials)
            } else {
                step = .choose
                error = "Couldn’t read this key. Use the .agentpulse-key file from your first Mac."
            }
        }
    }

    func confirm() {
        guard case let .review(credentials) = step else { return }
        step = .saving
        window.standardWindowButton(.closeButton)?.isEnabled = false
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { [save] in
                    try save(JSONEncoder().encode(credentials))
                }.value
                result = credentials
                dismiss()
            } catch {
                step = .review(credentials)
                self.error = "Couldn’t save the key in Application Support. Check your disk space and permissions."
                window.standardWindowButton(.closeButton)?.isEnabled = true
            }
        }
    }

    func cancel() {
        if case .saving = step { return }
        dismiss()
    }

    func dismiss() {
        if let parent = window.sheetParent { parent.endSheet(window) }
        else { window.close() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if case .saving = step { return false }
        if window.sheetParent != nil { dismiss(); return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        readTask?.cancel()
        window.contentView = nil
        finish(result)
    }
}

private struct PairingView: View {
    @ObservedObject var model: PairingWindow
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 16) {
            switch model.step {
            case .choose:
                VStack(spacing: 10) {
                    Image(systemName: "key.fill").font(.system(size: 30)).foregroundStyle(.tint)
                    Text("Drop your pairing file here").font(.title3.bold())
                    Text("Drag your .agentpulse-key file from Finder.\nIf you used AirDrop, look in Downloads.")
                        .foregroundStyle(.secondary)
                    Button("Choose File…", action: model.chooseFile)
                }
                .frame(maxWidth: .infinity, minHeight: 172)
                .background(.tint.opacity(targeted ? 0.13 : 0.04), in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(targeted ? Color.accentColor : .secondary.opacity(0.45),
                                style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                    model.load(url)
                    return true
                } isTargeted: { targeted = $0 }
            case .reading, .saving:
                ProgressView(model.saving ? "Saving pairing…" : "Checking pairing file…")
                    .frame(maxWidth: .infinity, minHeight: 172)
            case .review(let credentials):
                VStack(spacing: 10) {
                    Text("Share activity with your paired devices?").font(.headline)
                    Text(credentials.endpoint.host ?? "").font(.body.monospaced())
                        .foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Check that the relay matches your first Mac. Anyone with this key can read and publish activity.")
                    Text("Chimebar encrypts your Mac’s name, project and session titles, IDs, statuses and timestamps. You can disconnect from the menu bar.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let error = model.error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: model.cancel).keyboardShortcut(.cancelAction).disabled(model.saving)
                if case .review = model.step {
                    Button("Pair This Mac", action: model.confirm).buttonStyle(PulseAction(primary: true))
                }
            }
        }
        .buttonStyle(PulseAction())
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(width: 424)
        .fixedSize()
    }
}

private extension PairingWindow {
    var saving: Bool {
        if case .saving = step { return true }
        return false
    }
}
