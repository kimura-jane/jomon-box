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
                Button { library.wifiOnly.toggle() } label: {
                    HStack {
                        Text("Wi-Fi接続時のみダウンロード").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: library.wifiOnly ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(library.wifiOnly ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("wifiOnlyDownloads")
                .accessibilityValue(library.wifiOnly ? "オン" : "オフ")
            } header: {
                Text("ダウンロード")
            } footer: {
                Text("新しく追加するダウンロードに適用します。Wi-Fiに接続するまで待機し、ファイル転送にはモバイルデータ通信を使用しません。")
            }
            BrowserCacheSection()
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

private struct BrowserCacheSection: View {
    @State private var confirming = false
    @State private var clearing = false
    @State private var finished = false

    var body: some View {
        Section {
            Button {
                confirming = true
            } label: {
                HStack {
                    Text(clearing ? "削除中…" : "キャッシュを削除")
                    if clearing { ProgressView() }
                }
                .frame(minHeight: 44)
            }
            .accessibilityIdentifier("clearBrowserCache")
            .disabled(clearing)
            .alert("キャッシュを削除しますか？", isPresented: $confirming) {
                Button("キャンセル", role: .cancel) {}
                Button("削除", role: .destructive) {
                    guard !clearing else { return }
                    clearing = true
                    Task { @MainActor in
                        await BrowserData.clearCache()
                        clearing = false
                        finished = true
                    }
                }
            } message: {
                Text("一時保存した画像などを削除します。Cookie、開いているタブ、保存済みファイルは残ります。")
            }
            .alert("キャッシュを削除しました", isPresented: $finished) {
                Button("OK") {}
            }
        } header: {
            Text("ブラウザ")
        } footer: {
            Text("ログイン状態を保つため、Cookieなどをこの端末に保存します。")
        }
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
