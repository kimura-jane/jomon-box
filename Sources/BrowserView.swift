import SwiftUI
import WebKit

@MainActor final class BrowserPage: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    @Published private(set) var url: URL?
    @Published private(set) var title = ""
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var loading = false
    @Published var error = ""
    @Published var offeredURL: URL?
    private var observations: [NSKeyValueObservation] = []

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.sync() }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.sync() }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.sync() }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.sync() }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.sync() }
            }
        ]
    }

    private func sync() {
        url = webView.url
        title = webView.title ?? ""
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        loading = webView.isLoading
    }

    func open(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let destination: URL?
        if value.contains("://") || value.hasPrefix("https:") || value.hasPrefix("http:") {
            destination = URL(string: value)
        } else if !value.contains(where: { $0.isWhitespace }) && value.contains(".") {
            destination = URL(string: "https://" + value)
        } else {
            var search = URLComponents(string: "https://www.google.com/search")
            search?.queryItems = [URLQueryItem(name: "q", value: value)]
            destination = search?.url
        }
        guard let destination, MediaDownload.isHTTPS(destination) else {
            error = "HTTPSのURLを入力してください。"
            return
        }
        error = ""
        if MediaDownload.extensions.contains(destination.pathExtension.lowercased()), !MediaDownload.isPost(destination) {
            offeredURL = destination
            return
        }
        webView.load(URLRequest(url: destination))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.absoluteString == "about:blank", navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow); return
        }
        guard MediaDownload.isHTTPS(url) else { decisionHandler(.cancel); return }
        if navigationAction.shouldPerformDownload {
            offeredURL = url
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame,
           !navigationResponse.canShowMIMEType,
           let url = navigationResponse.response.url, MediaDownload.isHTTPS(url) {
            offeredURL = url
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           let url = navigationAction.request.url, MediaDownload.isHTTPS(url) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { error = ""; sync() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sync() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    private func failed(_ error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { self.error = error.localizedDescription }
        sync()
    }
}

struct EmbeddedBrowser: UIViewRepresentable {
    let page: BrowserPage
    func makeUIView(context: Context) -> WKWebView { page.webView }
    func updateUIView(_ webView: WKWebView, context: Context) {}
}

struct BrowserView: View {
    @ObservedObject var library: MediaLibrary
    @State private var pages: [BrowserPage] = [BrowserPage()]
    @State private var selection = 0

    var body: some View {
        ActiveBrowser(page: pages[selection], library: library, tabCount: pages.count,
                      selectTab: { selection = $0 },
                      pages: pages,
                      newTab: {
                          guard pages.count < 8 else { return }
                          pages.append(BrowserPage()); selection = pages.count - 1
                      },
                      closeTab: {
                          pages[selection].webView.stopLoading()
                          if pages.count == 1 { pages = [BrowserPage()]; selection = 0 }
                          else {
                              let old = selection
                              selection = 0
                              pages.remove(at: old)
                              selection = min(old, pages.count - 1)
                          }
                      })
            .id(pages[selection].id)
            .navigationBarHidden(true)
    }
}

struct BrowserTabButton: View {
    @ObservedObject var page: BrowserPage
    let action: () -> Void
    var body: some View {
        Button(page.title.isEmpty ? (page.url?.host ?? "新規タブ") : page.title, action: action)
    }
}

struct SaveDraft: Identifiable {
    let id = UUID()
    var address = ""
    var name = ""
    var suggestion = ""
}

struct ActiveBrowser: View {
    @ObservedObject var page: BrowserPage
    @ObservedObject var library: MediaLibrary
    let tabCount: Int
    let selectTab: (Int) -> Void
    let pages: [BrowserPage]
    let newTab: () -> Void
    let closeTab: () -> Void
    @State private var address = ""
    @State private var draft: SaveDraft?
    @State private var showingHistory = false
    @FocusState private var addressFocused: Bool

    private var savePageURL: URL? {
        guard !library.busy, !page.loading, let url = page.url,
              MediaDownload.isHTTPS(url) else { return nil }
        return url
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("URL・検索", text: $address)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($addressFocused)
                    .onSubmit { addressFocused = false; page.open(address) }
                    .padding(10)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("browserAddress")
                Button { addressFocused = false; if page.loading { page.webView.stopLoading() } else { page.webView.reload() } } label: {
                    Image(systemName: page.loading ? "xmark" : "arrow.clockwise").frame(width: 44, height: 44)
                }.accessibilityLabel(page.loading ? "停止" : "再読み込み")
                .disabled(page.url == nil && !page.loading)
            }.padding(.horizontal, 12).padding(.vertical, 4)

            if !page.error.isEmpty {
                Text(page.error).accessibilityIdentifier("browserError").font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            if page.url == nil && !page.loading {
                VStack(alignment: .leading, spacing: 0) {
                    Button { page.open("https://m.youtube.com") } label: {
                        HStack { Label("YouTube", systemImage: "play.rectangle"); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                            .frame(minHeight: 44).padding(.horizontal, 8).contentShape(Rectangle())
                    }

                    Spacer()
                }.padding(.horizontal, 12).padding(.top, 16).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmbeddedBrowser(page: page).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !library.status.isEmpty || library.busy {
                Divider()
                LibraryStatus(library: library).padding(.horizontal, 12).padding(.vertical, 8)
            }
            Divider()
            HStack {
                Button { page.webView.goBack() } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .disabled(!page.canGoBack).accessibilityLabel("戻る")
                Button { page.webView.goForward() } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .disabled(!page.canGoForward).accessibilityLabel("進む")
                Spacer()
                Menu {
                    ForEach(pages.indices, id: \.self) { i in BrowserTabButton(page: pages[i]) { selectTab(i) } }
                    Divider()
                    Button(action: newTab) { Label("新規タブ", systemImage: "plus") }.disabled(tabCount >= 8)
                    Button(role: .destructive, action: closeTab) { Label("このタブを閉じる", systemImage: "xmark") }
                } label: {
                    Image(systemName: "square.on.square").frame(width: 44, height: 44)
                }.accessibilityLabel("タブ (\(tabCount))")
                Spacer()
                Button { showingHistory = true } label: { Image(systemName: "clock").frame(width: 44, height: 44) }
                    .accessibilityLabel("保存履歴")
                Button {
                    guard let current = savePageURL else { return }
                    addressFocused = false
                    draft = SaveDraft(address: current.absoluteString, suggestion: MediaDownload.isPost(current) ? page.title : "")
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "arrow.down.to.line").font(.body.weight(.semibold))
                        Text("保存").font(.caption2)
                    }
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
                }
                .disabled(savePageURL == nil)
                .accessibilityLabel("ダウンロード")
                .accessibilityIdentifier("downloadPage")
            }.font(.title3).padding(.horizontal, 8)
        }
        .onAppear { address = page.url?.absoluteString ?? "" }
        .onChange(of: page.url) { url in if !addressFocused { address = url?.absoluteString ?? "" } }
        .onChange(of: page.offeredURL) { url in
            if let url, !library.busy, draft == nil { draft = SaveDraft(address: url.absoluteString) }
            page.offeredURL = nil
        }
        .sheet(item: $draft) { value in SaveMediaView(library: library, draft: value) }
        .sheet(isPresented: $showingHistory) { DownloadHistoryView(library: library) }
    }
}

struct SaveMediaView: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @State var draft: SaveDraft
    @State private var folder = ""
    @State private var confirmed = true
    @AppStorage("jomonBox.compactVideo") private var compactVideo = true
    @State private var message = ""
    @State private var createFolder = false
    @State private var folderName = ""
    @FocusState private var focusedField: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("保存先") {
                    TextField(draft.suggestion.isEmpty ? "ファイル名（自動）" : draft.suggestion, text: $draft.name)
                        .accessibilityLabel("ファイル名（自動）")
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .focused($focusedField, equals: "name").submitLabel(.done)
                        .onSubmit { focusedField = nil }
                    if let source = URL(string: draft.address) {
                        HStack {
                            Text("取得元")
                            Spacer()
                            Text(source.host ?? "").foregroundStyle(.secondary).lineLimit(1).accessibilityIdentifier("sourceHost")
                        }
                    }
                    if let source = URL(string: draft.address), MediaDownload.isPost(source) {
                        Picker("画質", selection: $compactVideo) {
                            Text("速度優先（360p優先）").tag(true)
                            Text("従来の画質").tag(false)
                        }
                        .accessibilityIdentifier("downloadQuality")
                    }
                    Picker("フォルダ", selection: $folder) {
                        Text("ファイル").tag("")
                        ForEach(library.folders, id: \.self) { Text($0).tag($0) }
                    }
                    Button { folderName = ""; createFolder = true } label: { Label("新規フォルダ", systemImage: "folder.badge.plus") }
                }
                Section {
                    Button {
                        focusedField = nil
                        confirmed.toggle()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: confirmed ? "checkmark.square.fill" : "square")
                                .font(.title3)
                                .foregroundStyle(confirmed ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                            Text("保存が許可されたコンテンツです")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("permissionConfirm")
                    .accessibilityValue(confirmed ? "確認済み" : "未確認")
                    if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("saveStatus") }
                }
            }
            .navigationTitle("ダウンロード").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let url = URL(string: draft.address.trimmingCharacters(in: .whitespacesAndNewlines)), MediaDownload.isHTTPS(url) else {
                            message = "HTTPSのURLを入力してください。"; return
                        }
                        let value = draft, destination = folder, allowed = confirmed, compact = compactVideo
                        dismiss()
                        Task { await library.save(address: value.address, name: value.name, folder: destination, confirmed: allowed, compact: compact) }
                    }
                    .disabled(library.busy || !confirmed || draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("saveMedia")
                }
            }
            .alert("新規フォルダ", isPresented: $createFolder) {
                TextField("フォルダ名", text: $folderName)
                Button("作成") {
                    library.createFolder(folderName)
                    let clean = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if library.folders.contains(clean) { folder = clean }
                    else { message = library.status }
                }
                Button("キャンセル", role: .cancel) {}
            }
        }.onAppear { library.refresh() }
    }
}

struct DownloadHistoryView: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var clear = false
    var body: some View {
        NavigationStack {
            List {
                if library.history.isEmpty { Text("保存履歴はありません").foregroundStyle(.secondary) }
                ForEach(library.history) { record in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.name).lineLimit(2)
                        HStack {
                            Text(record.result).foregroundStyle(record.result == "完了" ? Color.secondary : Color.red)
                            Text(record.date, style: .date).foregroundStyle(.secondary)
                        }.font(.caption)
                        if let timing = record.timing {
                            DisclosureGroup("所要時間") {
                                Text(timing).font(.caption.monospacedDigit())
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }.font(.subheadline)
                        }
                    }
                }
            }
            .navigationTitle("保存履歴").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("消去") { clear = true }.disabled(library.history.isEmpty) }
            }
            .alert("履歴を消去しますか？", isPresented: $clear) {
                Button("消去", role: .destructive) { library.clearHistory() }
                Button("キャンセル", role: .cancel) {}
            } message: { Text("保存済みファイルは削除されません。") }
        }
    }
}
