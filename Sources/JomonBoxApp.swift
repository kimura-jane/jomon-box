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
    @StateObject private var library = MediaLibrary()
    @AppStorage("jomonBox.lastTab") private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack { FilesView(library: library, openBrowser: { tab = 1 }) }
                .tabItem { Label("ファイル", systemImage: "folder") }.tag(0)
            NavigationStack { BrowserView(library: library) }
                .tabItem { Label("ブラウザ", systemImage: "safari") }.tag(1)
            NavigationStack { SettingsView(library: library) }
                .tabItem { Label("設定", systemImage: "gearshape") }.tag(2)
        }
        .tint(.accentColor)
        .onAppear { library.refresh() }
    }
}

struct SettingsView: View {
    @ObservedObject var library: MediaLibrary
    var body: some View {
        List {
            Section {
                NavigationLink { VideoSettings() } label: {
                    Label("動画設定", systemImage: "play.rectangle")
                }
            }
            Section {
                Toggle("Wi-Fi接続時のみダウンロード", isOn: $library.wifiOnly)
                    .accessibilityIdentifier("wifiOnlyDownloads")
            } header: {
                Text("ダウンロード")
            } footer: {
                Text("新しく追加するダウンロードに適用します。Wi-Fiに接続するまで待機し、ファイル転送にはモバイルデータ通信を使用しません。")
            }
            Section("情報") {
                Link("プライバシーポリシー", destination: URL(string: "https://kimura-jane.github.io/jomon-box/privacy.html")!)
                Link("お問い合わせ", destination: URL(string: "https://kimura-jane.github.io/jomon-box/support.html")!)
                LabeledContent("バージョン", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            }
            Section {
                NavigationLink("開発診断") { DiagnosticsView() }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("設定")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct DiagnosticsView: View {
    @State private var diagnostic = ""
    var body: some View {
        List {
            Button("Python・yt-dlp 診断") { diagnostic = runDiagnostics() }
                .accessibilityIdentifier("runDiagnostics")
            if !diagnostic.isEmpty {
                Text(diagnostic)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("diagnosticOutput")
            }
        }
        .navigationTitle("開発診断")
        .navigationBarTitleDisplayMode(.inline)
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
}
