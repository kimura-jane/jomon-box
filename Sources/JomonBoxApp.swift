import SwiftUI
import AVKit
import JavaScriptCore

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
    private var folder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    var body: some View {
        NavigationStack {
            List {
                Section("保存テスト") {
                    TextField("動画・音声ファイルの直接URL", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("保存") { Task { await save() } }.disabled(busy)
                    if busy { ProgressView() }
                    Text(status).font(.footnote)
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
            }
            .navigationTitle("JOMON BOX")
            .onAppear { refresh() }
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
            ["mp4", "m4a", "mp3", "mov", "wav", "aac"].contains($0.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    @MainActor private func save() async {
        guard !busy, let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme == "https", url.host != nil else {
            status = "HTTPSのURLを入力してください"; return
        }
        busy = true
        defer { busy = false }
        do {
            let (temp, response) = try await URLSession.shared.download(from: url)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            let types = ["video/mp4":"mp4", "audio/mp4":"m4a", "audio/mpeg":"mp3", "video/quicktime":"mov", "audio/wav":"wav", "audio/x-wav":"wav", "audio/aac":"aac"]
            guard let mime = response.mimeType?.lowercased(), let ext = types[mime] else {
                status = "直接メディアURLのみ対応（SNS抽出は未実装）"; return
            }
            let name = UUID().uuidString + "." + ext
            try FileManager.default.moveItem(at: temp, to: folder.appendingPathComponent(name))
            refresh()
            status = "保存完了"
        } catch { status = error.localizedDescription }
    }
}
