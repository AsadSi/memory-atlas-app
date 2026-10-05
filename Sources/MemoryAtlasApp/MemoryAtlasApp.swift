import SwiftUI
import WebKit
import AppKit
import Carbon.HIToolbox

/// The Mac app is a native shell around the browser UI (static/), so both stay one design.
@main
struct MemoryAtlasApp: App {
    @StateObject private var service = AtlasService()

    var body: some Scene {
        WindowGroup {
            AtlasWindow()
                .environmentObject(service)
                .frame(minWidth: 900, minHeight: 620)
                .preferredColorScheme(.dark)
                .background(Color.black)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") { service.run("openCapture()") }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Memory") { service.run("openEditor()") }
                    .keyboardShortcut("n", modifiers: [.command, .option])
            }
            CommandGroup(after: .textEditing) {
                Button("Search Memories") { service.run("openPalette()") }
                    .keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(after: .toolbar) {
                Button("Fit Everything") { service.run("fit()") }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Reload") { service.webView?.reload() }
                    .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Open Vault in Finder") {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Memory Atlas/Vault"))
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
        MenuBarExtra("Memory Atlas", systemImage: "sparkle") { CaptureMenu() }
            .menuBarExtraStyle(.window)
    }
}

/// Menu-bar note: one line becomes a new note, sorted into a collection without opening the window.
struct CaptureMenu: View {
    @State private var text = ""
    @State private var status = "It sorts itself: \"watch Frieren\" goes to Watch list"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("New note", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await save() } }
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(width: 320)
    }

    private func save() async {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return }
        var request = URLRequest(url: AtlasService.base.appending(path: "/api/capture"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["text": line])
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if json?["title"] is String { status = (json?["collection"] as? String).map { "Saved to \($0)" } ?? "Saved in Unsorted"; text = "" }
            else { status = json?["error"] as? String ?? "Could not save" }
        } catch { status = "Memory Atlas service isn't running" }
    }
}

/// ⌥Space from any app opens a new note. Carbon hot keys need no Accessibility permission.
@MainActor
enum GlobalHotKey {
    static var action: (() -> Void)?
    private static var ref: EventHotKeyRef?

    static func register(_ action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            Task { @MainActor in GlobalHotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), EventHotKeyID(signature: OSType(0x4D41544C), id: 1),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

@MainActor
final class AtlasService: ObservableObject {
    static let base = URL(string: "http://127.0.0.1:8764")!
    @Published var ready = false
    @Published var error: String?
    weak var webView: WKWebView?

    init() {
        Task { await start() }
        GlobalHotKey.register { [weak self] in
            NSApp.activate()
            self?.run("openCapture()")
        }
    }

    func run(_ script: String) { webView?.evaluateJavaScript(script) }

    func start() async {
        error = nil
        if await healthy() { ready = true; return }
        guard let script = Bundle.main.url(forResource: "atlas", withExtension: "py") else {
            error = "Memory Atlas service isn't running. Start it with ./scripts/start.sh --no-open and retry."
            return
        }
        do {
            let dataDirectory = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Documents/Memory Atlas")
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            let logURL = dataDirectory.appending(path: "server.log")
            if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
            let log = try FileHandle(forWritingTo: logURL)
            try log.seekToEnd()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = [script.path, "serve"]
            process.standardOutput = log
            process.standardError = log
            try process.run()
            try log.close()
            try String(process.processIdentifier).write(to: dataDirectory.appending(path: "memory-atlas.pid"), atomically: true, encoding: .utf8)
            for _ in 0..<50 {
                if await healthy() { ready = true; return }
                try? await Task.sleep(for: .milliseconds(150))
            }
            error = "Memory Atlas service did not start. Check ~/Documents/Memory Atlas/server.log."
        } catch { self.error = "Could not start Memory Atlas service: \(error.localizedDescription)" }
    }

    private func healthy() async -> Bool {
        do {
            let (_, response) = try await URLSession.shared.data(from: Self.base.appending(path: "/api/stats"))
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch { return false }
    }
}

struct AtlasWindow: View {
    @EnvironmentObject private var service: AtlasService

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if service.ready {
                AtlasWebView(service: service)
            } else if let error = service.error {
                VStack(spacing: 12) {
                    Text(error).multilineTextAlignment(.center)
                    Button("Retry") { Task { await service.start() } }.foregroundStyle(.cyan)
                }
                .font(.system(size: 13, design: .monospaced)).padding(24)
            } else {
                ProgressView().controlSize(.small).tint(.cyan)
            }
        }
    }
}

struct AtlasWebView: NSViewRepresentable {
    let service: AtlasService

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.underPageBackgroundColor = .black
        webView.setValue(false, forKey: "drawsBackground") // no white flash before the page paints
        webView.load(URLRequest(url: AtlasService.base))
        service.webView = webView
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        /// target=_blank links (sources, PDFs) open in the default browser instead of vanishing.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) } else { webView.load(action.request) }
            }
            return nil
        }

        /// Keep the app on the Atlas; links to other sites go to the browser.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, action.navigationType == .linkActivated,
                  url.host != AtlasService.base.host else { return .allow }
            NSWorkspace.shared.open(url)
            return .cancel
        }
    }
}
