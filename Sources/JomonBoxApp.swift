import SwiftUI
import AVKit
import JavaScriptCore
import UniformTypeIdentifiers

@main
struct JomonBoxApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var address = ""
    @State private var status = ""
    @State private var busy = false
    @State private var items: [URL] = []
    @State private var player: AVPlayer?
    @State private var diagnostic = ""
    @State private var showingImporter = false
    @State private var confirmed = false
    @FocusState private var inputFocused: Bool
    private var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var body: some View {
        NavigationStack {
            List {
                Section("動画を保存") {
                    TextField("動画・投稿のURL", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($inputFocused)
                        .submitLabel(.done)
                        .onSubmit { inputFocused = false }
                        .accessibilityIdentifier("mediaURL")
                    Toggle("保存が許可されているコンテンツです", isOn: $confirmed)
                    Button("保存") { inputFocused = false; Task { await save() } }.disabled(busy || !confirmed || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("saveMedia")
                    Button("ファイルから取り込む") { showingImporter = true }.disabled(busy)
                    if busy { ProgressView() }
                    if !status.isEmpty { Text(status).font(.footnote).accessibilityIdentifier("saveStatus") }
                }
                Section("開発診断") {
                    Button("Python・yt-dlp 診断") {
                        diagnostic = runDiagnostics()
                    }
                    .accessibilityIdentifier("runDiagnostics")
                    if !diagnostic.isEmpty {
                        Text(diagnostic)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("diagnosticOutput")
                    }
                }
                Section("保存済み") {
                    ForEach(items, id: \.self) { item in
                        Button(item.lastPathComponent) {
                            player = AVPlayer(url: item)
                            player?.play()
                        }
                    }
                }
                if let player { VideoPlayer(player: player).frame(height: 220) }
                Section("情報") {
                    if let url = URL(string: "https://kimura-jane.github.io/jomon-box/privacy.html") {
                        Link("プライバシーポリシー", destination: url)
                    }
                    if let url = URL(string: "https://kimura-jane.github.io/jomon-box/support.html") {
                        Link("お問い合わせ", destination: url)
                    }
                }
            }
            .navigationTitle("JOMON BOX")
            .onAppear { refresh() }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first { Task { await importMedia(url) } }
                case .failure(let error):
                    status = error.localizedDescription
                }
            }
        }
    }
    private func runDiagnostics() -> String {
        let python = JBPythonProbe()
        var result = (try? JSONSerialization.jsonObject(with: Data(python.utf8))) as? [String: Any] ?? ["bridge_error": python]
        // Evaluate a fixed, local script only. This is NOT an yt-dlp provider.
        if let context = JSContext() {
            let value = context.evaluateScript("[1, 2, 3].map(x => x * 7).join(',')")
            result["javascriptcore"] = context.exception == nil && value?.toString() == "7,14,21"
        } else {
            result["javascriptcore"] = false
        }
        result["yt_dlp_javascript_connected"] = false
        let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? python
    }
    private func refresh() {
        items = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter {
            MediaDownload.extensions.contains($0.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    @MainActor private func save() async {
        guard !busy, confirmed else { return }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), MediaDownload.isHTTPS(url) else {
            status = "HTTPSのURLを入力してください。"
            return
        }
        busy = true
        status = "保存中…"
        defer { busy = false }
        do {
            _ = try await MediaDownload.save(input: url, folder: folder)
            refresh()
            address = ""
            confirmed = false
            status = "保存完了"
        } catch { status = error.localizedDescription }
    }

    @MainActor private func importMedia(_ url: URL) async {
        guard !busy else { return }
        busy = true
        status = "取り込み中…"
        defer { busy = false }
        do {
            _ = try await MediaDownload.importFile(url, folder: folder)
            refresh()
            status = "保存完了"
        } catch { status = error.localizedDescription }
    }
}
