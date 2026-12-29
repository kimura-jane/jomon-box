import SwiftUI
import WebKit

@MainActor enum BrowserData {
    static let store = WKWebsiteDataStore.default()

    static func clearCache() async {
        // Preserve cookies and site storage, including authentication state.
        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}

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

    var changed: (() -> Void)?
    var saved = BrowserLocation()
    private var pendingOffset: CGFloat?
    private var scrollSave: Task<Void, Never>?

    func resume() {
        guard webView.url == nil, !webView.isLoading, let url = saved.url else { return }
        pendingOffset = saved.y
        webView.load(URLRequest(url: url))
    }

    func capture() {
        guard !webView.isLoading, let url = webView.url, MediaDownload.isHTTPS(url),
              !MediaDownload.extensions.contains(url.pathExtension.lowercased()),
              url.absoluteString.utf8.count <= 8192 else { return }
        let next = BrowserLocation(url: url, y: pendingOffset ?? max(0, webView.scrollView.contentOffset.y))
        if saved != next { saved = next; changed?() }
    }

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = BrowserData.store
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observations = [
            webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.scrollSave?.cancel()
                    self.scrollSave = Task { @MainActor [weak self] in
                        do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
                        self?.capture()
                    }
                }
            },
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
        if !loading && webView.url != saved.url { capture() }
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
        pendingOffset = nil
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
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        sync()
        guard let y = pendingOffset, y > 0, saved.url == webView.url else {
            pendingOffset = nil
            capture()
            return
        }
        let target = webView.url
        Task { @MainActor [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, self.pendingOffset == y else { return }
                let scroll = self.webView.scrollView
                guard self.webView.url == target, !scroll.isTracking, !scroll.isDragging,
                      !scroll.isDecelerating else { break }
                let limit = max(0, scroll.contentSize.height - scroll.bounds.height)
                if limit > 0 { scroll.setContentOffset(CGPoint(x: 0, y: min(limit, y)), animated: false) }
                if limit >= y { break }
            }
            self?.pendingOffset = nil
            self?.capture()
        }
    }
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

struct BrowserLocation: Codable, Equatable {
    var url: URL?
    var y: CGFloat = 0
}

@MainActor final class BrowserSession: ObservableObject {
    private struct State: Codable {
        let tabs: [BrowserLocation]
        let selected: Int
    }
    private let key = "jomonBox.openTabs.v1"
    @Published private(set) var pages: [BrowserPage] = []
    @Published private(set) var selection = 0
    var current: BrowserPage { pages[selection] }

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let state = try? JSONDecoder().decode(State.self, from: data),
           (1...8).contains(state.tabs.count), state.tabs.indices.contains(state.selected) {
            for location in state.tabs {
                let page = BrowserPage()
                if let url = location.url, MediaDownload.isHTTPS(url) {
                    page.saved = location
                }
                pages.append(page)
            }
            selection = state.selected
        }
        if pages.isEmpty { pages.append(BrowserPage()) }
        for page in pages { observe(page) }
    }

    private func observe(_ page: BrowserPage) {
        page.changed = { [weak self] in self?.persist() }
    }

    private func persist() {
        let state = State(tabs: pages.map { $0.saved }, selected: selection)
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: key) }
    }

    func select(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        current.capture()
        selection = index
        persist()
    }

    func add() {
        guard pages.count < 8 else { return }
        let page = BrowserPage()
        observe(page)
        pages.append(page)
        select(pages.count - 1)
    }

    func close() {
        current.changed = nil
        current.webView.stopLoading()
        let old = selection
        if pages.count == 1 {
            let page = BrowserPage()
            observe(page)
            pages = [page]
        } else {
            selection = min(old, pages.count - 2)
            pages.remove(at: old)
        }
        persist()
    }
}

struct BrowserView: View {
    @ObservedObject var library: MediaLibrary
    @StateObject private var session = BrowserSession()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ActiveBrowser(page: session.current, library: library, tabCount: session.pages.count,
                      selectTab: session.select, pages: session.pages,
                      newTab: session.add, closeTab: session.close)
            .id(session.current.id)
            .navigationBarHidden(true)
            .onDisappear { session.current.capture() }
            .onChange(of: phase) { if $0 != .active { session.current.capture() } }
    }
}

struct BrowserTabButton: View {
    @ObservedObject var page: BrowserPage
    let action: () -> Void
    var body: some View {
        Button(page.title.isEmpty ? (page.url?.host ?? page.saved.url?.host ?? "新規タブ") : page.title, action: action)
    }
}

struct SaveDraft: Identifiable {
    let id = UUID()
    var address = ""
    var name = ""
    var suggestion = ""
    var retry: DownloadRecord.Request? = nil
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
    @State private var pendingRetry: SaveDraft?
    @State private var showingTabs = false
    @FocusState private var addressFocused: Bool

    private var savePageURL: URL? {
        guard !library.localOperation, !page.loading, let url = page.url,
              MediaDownload.isHTTPS(url) else { return nil }
        return url
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 0) {
                    TextField("URL・検索", text: $address)
                        .keyboardType(.webSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($addressFocused)
                        .onSubmit { addressFocused = false; page.open(address) }
                        .padding(.leading, 10)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("browserAddress")
                    if !address.isEmpty {
                        Button {
                            addressFocused = true
                            address = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("URLを消去")
                        .accessibilityIdentifier("clearBrowserAddress")
                    }
                }
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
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
                Button {
                    addressFocused = false
                    showingTabs = true
                } label: {
                    Image(systemName: "square.on.square")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("タブ (\(tabCount))")
                .accessibilityIdentifier("browserTabs")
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
        .onAppear { page.resume(); address = page.url?.absoluteString ?? page.saved.url?.absoluteString ?? "" }
        .onChange(of: page.url) { url in if !addressFocused { address = url?.absoluteString ?? "" } }
        .onChange(of: page.offeredURL) { url in
            if let url, !library.localOperation, !showingHistory, pendingRetry == nil, draft == nil { draft = SaveDraft(address: url.absoluteString) }
            page.offeredURL = nil
        }
        .sheet(item: $draft) { value in SaveMediaView(library: library, draft: value) }
        .sheet(isPresented: $showingHistory, onDismiss: {
            if let pendingRetry {
                draft = pendingRetry
                self.pendingRetry = nil
            }
        }) {
            DownloadHistoryView(library: library) { request, title in
                pendingRetry = SaveDraft(address: request.source.absoluteString, name: request.name, suggestion: title, retry: request)
                showingHistory = false
            }
        }
        .sheet(isPresented: $showingTabs) {
            NavigationStack {
                List {
                    Section {
                        ForEach(pages.indices, id: \.self) { i in
                            BrowserTabButton(page: pages[i]) {
                                showingTabs = false
                                selectTab(i)
                            }
                        }
                    }
                    Section {
                        Button {
                            showingTabs = false
                            newTab()
                        } label: {
                            Label("新規タブ", systemImage: "plus")
                        }
                        .disabled(tabCount >= 8)
                        Button(role: .destructive) {
                            showingTabs = false
                            closeTab()
                        } label: {
                            Label("このタブを閉じる", systemImage: "xmark")
                        }
                    }
                }
                .navigationTitle("タブ")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("閉じる") { showingTabs = false }
                    }
                }
            }
        }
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

    private var quality: Binding<Bool> {
        Binding(get: { draft.retry?.compact ?? compactVideo }, set: { value in
            if draft.retry != nil { draft.retry?.compact = value }
            else { compactVideo = value }
        })
    }

    @State private var duplicateMessage = ""
    @State private var showingDuplicate = false
    @State private var submitted = false

    private func submit() {
        guard !submitted, confirmed, !library.localOperation,
              let url = URL(string: draft.address) else { return }
        guard !library.isQueued(url) else {
            message = "この動画はダウンロード中または待機中です。"
            return
        }
        submitted = true
        library.save(address: draft.address, name: draft.name, folder: folder, confirmed: confirmed,
                     compact: quality.wrappedValue, pageTitle: draft.suggestion)
        dismiss()
    }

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
                        Picker("画質", selection: quality) {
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
                        if library.isQueued(url) {
                            message = "この動画はダウンロード中または待機中です。"
                        } else if let warning = library.duplicateWarning(source: url, name: draft.name, pageTitle: draft.suggestion) {
                            duplicateMessage = warning
                            showingDuplicate = true
                        } else {
                            submit()
                        }
                    }
                    .disabled(submitted || library.localOperation || !confirmed || draft.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("saveMedia")
                }
            }
            .alert("もう一度ダウンロードしますか？", isPresented: $showingDuplicate) {
                Button("キャンセル", role: .cancel) {}
                Button("別ファイルとして保存") { submit() }
            } message: {
                Text(duplicateMessage + "\n\n保存済みのファイルは上書きされません。")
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
        }.onAppear {
            library.refresh()
            if let retry = draft.retry, !retry.folder.isEmpty {
                if library.folders.contains(retry.folder) { folder = retry.folder }
                else { message = "前回のフォルダがありません。保存先を確認してください。" }
            }
        }
    }
}

struct DownloadHistoryView: View {
    @ObservedObject var library: MediaLibrary
    @Environment(\.dismiss) private var dismiss
    let retry: (DownloadRecord.Request, String) -> Void
    @State private var clear = false
    var body: some View {
        NavigationStack {
            List {
                if !library.history.isEmpty {
                    NavigationLink {
                        SaveReportView(report: SaveReport(library.history))
                    } label: {
                        Label("保存の診断", systemImage: "chart.bar")
                    }.accessibilityIdentifier("openSaveReport")
                }
                if library.history.isEmpty { Text("保存履歴はありません").foregroundStyle(.secondary) }
                ForEach(library.history) { record in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(record.name).lineLimit(2)
                        HStack {
                            Text(record.result).foregroundStyle(record.result == "完了" ? Color.secondary : Color.red)
                            Text(record.date, style: .date).foregroundStyle(.secondary)
                            Text(record.date, style: .time).foregroundStyle(.secondary)
                        }.font(.caption)
                        if let issue = record.issue {
                            Text("\(issue.rawValue)　\(issue.label)").font(.footnote.weight(.medium))
                        }
                        if let retries = record.retries, !retries.isEmpty {
                            Text(record.result == "完了" ? "自動復旧（再試行\(retries.count)回）" : "再試行\(retries.count)回")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let reason = record.failure {
                            Text(reason).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if let request = record.request, MediaDownload.isHTTPS(request.source) {
                            let queued = library.isQueued(request.source)
                            Button {
                                retry(request, record.name)
                            } label: {
                                Label(queued ? "ダウンロード中・待機中" : "再ダウンロード", systemImage: "arrow.clockwise")
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .disabled(queued || library.localOperation)
                            .accessibilityIdentifier("retryDownload")
                        } else {
                            Text("元のURLが記録されていません").font(.caption).foregroundStyle(.secondary)
                        }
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
            } message: { Text("再ダウンロード用のURLも消去します。保存済みファイルは削除されません。") }
        }
    }
}
