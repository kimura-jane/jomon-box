import SwiftUI
import AVKit
import UniformTypeIdentifiers
import UIKit
import Network
import Darwin

struct DownloadRecord: Identifiable, Codable {
    var id = UUID()
    let name: String
    let result: String
    let date: Date
    var timing: String? = nil
    // Older records did not retain the original request.
    var request: Request? = nil
    var failure: String? = nil
    var issue: SaveIssue? = nil
    var retries: [SaveIssue]? = nil

    struct Request: Codable {
        let source: URL
        let name: String
        let folder: String
        var compact: Bool
    }
}

@MainActor final class MediaLibrary: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var folders: [String] = []
    struct Job: Identifiable {
        let id = UUID()
        let url: URL
        let name: String
        let folder: String
        let compact: Bool
        let wifiOnly: Bool
        let pageTitle: String
        let progress = DownloadProgress()
        var label: String { name.isEmpty ? (url.lastPathComponent.isEmpty ? url.host ?? "動画・音声" : url.lastPathComponent) : name }
    }

    @Published private(set) var localOperation = false
    @Published private var queue = DownloadQueue<Job>()
    var active: [Job] { queue.active }
    var waiting: [Job] { queue.waiting }
    @Published var wifiOnly = UserDefaults.standard.bool(forKey: "jomonBox.wifiOnly") {
        didSet { UserDefaults.standard.set(wifiOnly, forKey: "jomonBox.wifiOnly") }
    }
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var wifiAvailable = false
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var failures = 0
    var busy: Bool { localOperation || !active.isEmpty || !waiting.isEmpty }
    @Published private(set) var status = ""
    @Published private(set) var history: [DownloadRecord] = []
    private let historyKey = "jomonBox.downloadHistory.v1"
    private let fm = FileManager.default
    private var root: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() {
        #if DEBUG
        let forceUnavailable = ProcessInfo.processInfo.environment["JOMONBOX_TEST_WIFI_UNAVAILABLE"] == "1"
        #else
        let forceUnavailable = false
        #endif
        wifiMonitor.pathUpdateHandler = { [weak self] path in
            let available = !forceUnavailable && path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in self?.wifiAvailable = available }
        }
        wifiMonitor.start(queue: DispatchQueue(label: "jomonBox.wifiMonitor"))
        if let data = UserDefaults.standard.data(forKey: historyKey),
           let records = try? JSONDecoder().decode([DownloadRecord].self, from: data) {
            history = Array(records.prefix(100))
        }
    }

    deinit { wifiMonitor.cancel() }

    private func children(_ folder: URL) -> [URL] {
        (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? []
    }

    private func validDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func mediaFiles(_ directory: URL) -> [URL] {
        children(directory).filter {
            guard let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true &&
                MediaDownload.extensions.contains($0.pathExtension.lowercased())
        }
    }

    func refresh() {
        folders = children(root).filter { validDirectory($0) }.map(\.lastPathComponent).sorted()
        files = (mediaFiles(root) + folders.flatMap { mediaFiles(root.appendingPathComponent($0, isDirectory: true)) })
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    func files(in folder: String, sort: FileSort = .nameAscending) -> [URL] {
        let path = root.appendingPathComponent(folder, isDirectory: true).standardizedFileURL.path
        return sort.sorted(files.filter { $0.deletingLastPathComponent().standardizedFileURL.path == path })
    }

    private func directory(_ name: String) throws -> URL {
        if name.isEmpty { return root }
        let url = root.appendingPathComponent(name, isDirectory: true)
        guard folders.contains(name), validDirectory(url) else {
            throw MediaDownloadError(message: "保存先フォルダが見つかりません。")
        }
        return url
    }

    @discardableResult func createFolder(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 120,
              name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil else {
            status = "フォルダ名に使用できない文字があります。"
            return nil
        }
        do {
            let url = root.appendingPathComponent(name, isDirectory: true)
            guard !fm.fileExists(atPath: url.path) else {
                throw MediaDownloadError(message: "同名のファイルまたはフォルダがあります。")
            }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            refresh()
            status = "フォルダを作成しました"
            return name
        } catch { status = error.localizedDescription; return nil }
    }

    func report(_ message: String) { status = message }

    func isQueued(_ source: URL) -> Bool {
        let key = MediaDownload.videoKey(source)
        return (active + waiting).contains { MediaDownload.videoKey($0.url) == key }
    }

    func duplicateWarning(source: URL, name: String, pageTitle: String) -> String? {
        let key = MediaDownload.videoKey(source)
        let digest = SaveIdentity.digest(source)
        if let match = files.first(where: { SaveIdentity.read($0) == digest }) {
            return "同じ動画が保存されています。\n\(match.lastPathComponent)"
        }
        // A deleted file must not trigger an alert just because its history remains.
        let savedNames = Set(history.compactMap { record -> String? in
            guard record.result == "完了", let request = record.request,
                  MediaDownload.videoKey(request.source) == key else { return nil }
            return record.name
        })
        if let match = files.first(where: { savedNames.contains($0.lastPathComponent) && SaveIdentity.read($0) == nil }) {
            return "同じURLまたは動画IDの保存履歴と一致するファイルがあります。\n\(match.lastPathComponent)"
        }
        var candidates = Set<String>()
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.insert(MediaDownload.stem(name, explicit: true).lowercased())
        }
        if MediaDownload.isPost(source) {
            let title = pageTitle.replacingOccurrences(of: #"^\(\d+\)\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s+[-–—]\s+YouTube\s*$"#, with: "", options: .regularExpression)
            if !title.isEmpty && title != "YouTube" { candidates.insert(MediaFilename.clean(title).lowercased()) }
        } else if !source.lastPathComponent.isEmpty {
            candidates.insert(MediaFilename.clean(source.deletingPathExtension().lastPathComponent).lowercased())
        }
        for file in files {
            let stem = file.deletingPathExtension().lastPathComponent.lowercased()
            let base = stem.replacingOccurrences(of: #" \([0-9]+\)$|-[a-f0-9]{8}$"#, with: "", options: .regularExpression)
            if candidates.contains(stem) || candidates.contains(base) ||
                candidates.contains(stem.replacingOccurrences(of: #"^[1-9][0-9]*-"#, with: "", options: .regularExpression)) {
                return "同じタイトルまたはファイル名の候補があります。\n\(file.lastPathComponent)"
            }
        }
        return nil
    }

    private func record(_ job: Job, _ result: String, savedName: String? = nil, failure: String? = nil, issue: SaveIssue? = nil) {
        // Resolve the page again on retry. Never cache the resolver's temporary links.
        let request = DownloadRecord.Request(source: job.url, name: job.name, folder: job.folder, compact: job.compact)
        let title = job.pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = title.isEmpty ? (job.url.host ?? "動画・音声") : String(title.prefix(250))
        let name = savedName ?? (job.name.isEmpty ? fallback : job.name)
        history.insert(DownloadRecord(name: name, result: result, date: Date(),
                                      timing: job.progress.summary(), request: request, failure: failure,
                                      issue: issue, retries: job.progress.retries.events), at: 0)
        history = Array(history.prefix(100))
        persistHistory()
    }

    private func persistHistory() {
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: historyKey) }
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
    }

    func save(address: String, name: String, folder: String, confirmed: Bool, compact: Bool, pageTitle: String = "") {
        guard !localOperation, confirmed else { return }
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), MediaDownload.isHTTPS(url) else {
            status = "HTTPSのURLを入力してください。"
            return
        }
        guard !isQueued(url) else {
            status = "この動画はダウンロード中または待機中です。"
            return
        }
        if active.isEmpty { failures = 0 }
        let job = Job(url: url, name: name, folder: folder, compact: compact, wifiOnly: wifiOnly, pageTitle: pageTitle)
        if let next = queue.enqueue(job) { start(next) }
    }

    private func start(_ job: Job) {
        tasks[job.id] = Task { await run(job) }
    }

    func cancelWiFiWait(_ job: Job) {
        guard job.progress.snapshot().phase == .waitingForWiFi else { return }
        tasks[job.id]?.cancel()
    }

    private func run(_ job: Job) async {
        let progress = job.progress
        defer {
            tasks[job.id] = nil
            if let next = queue.finish(job.id) { start(next) }
            if active.isEmpty && failures > 0 && status == "保存完了" {
                status = "\(failures)件の保存に失敗しました。保存履歴を確認してください。"
            }
        }
        do {
            if job.wifiOnly && !wifiAvailable {
                progress.begin(.waitingForWiFi)
                while !wifiAvailable {
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            try Task.checkCancellation()
            guard let destination = try? directory(job.folder) else {
                status = "E402　保存先フォルダが見つかりません。"
                failures += 1
                record(job, "失敗", failure: status, issue: .write)
                return
            }
            let saved = try await MediaDownload.save(input: job.url, folder: destination, preferredName: job.name, compact: job.compact, wifiOnly: job.wifiOnly, progress: progress)
            SaveIdentity.write(job.url, to: saved)
            refresh()
            status = "保存完了"
            record(job, "完了", savedName: saved.lastPathComponent)
        } catch is CancellationError {
            status = "ダウンロードを取り消しました"
            record(job, "取消")
        } catch {
            let issue = SaveIssue.classify(error, phase: progress.snapshot().phase)
            if issue == .space {
                status = "空き容量が不足しています。容量を確保してから再度お試しください。"
            } else if job.wifiOnly && !wifiAvailable && issue == .disconnected {
                status = "Wi-Fi接続が切れました。再度お試しください。"
            } else if (error as? URLError)?.code == .timedOut {
                status = "通信がタイムアウトしました。もう一度お試しください。"
            } else {
                status = error.localizedDescription
            }
            failures += 1
            let reason = status.replacingOccurrences(of: #"(?i)https?://[^\s]+"#, with: "（URL省略）", options: .regularExpression)
            record(job, "失敗", failure: String(reason.prefix(300)), issue: issue)
            status = "\(issue.rawValue)　\(status)"
        }
    }

    func importMedia(_ url: URL, folder: String) async {
        guard !busy else { return }
        localOperation = true
        status = "取り込み中…"
        defer { localOperation = false }
        do {
            _ = try await MediaDownload.importFile(url, folder: directory(folder))
            refresh()
            status = "保存完了"
        } catch { status = error.localizedDescription }
    }

    func extractAudio(_ file: URL) async {
        guard !busy, files.contains(file), file.isVideoFile else { return }
        localOperation = true
        defer { localOperation = false }
        status = "音声に変換中…"
        do {
            let audio = try await AudioExport.extract(from: file)
            refresh()
            status = "音声を保存しました：\(audio.lastPathComponent)"
        } catch { status = error.localizedDescription }
    }

    enum BatchAction {
        case move(String), delete, audio
        var verb: String {
            switch self {
            case .move: return "移動"
            case .delete: return "削除"
            case .audio: return "音声に変換"
            }
        }
    }

    func perform(_ action: BatchAction, files items: [URL]) async -> [URL: String] {
        guard !localOperation else { return Dictionary(uniqueKeysWithValues: items.map { ($0, "処理中です") }) }
        localOperation = true
        defer { localOperation = false }
        refresh()
        let known = Set(files)
        var errors: [URL: String] = [:]
        for (index, file) in items.enumerated() {
            status = "\(action.verb)中… \(index + 1)/\(items.count)"
            do {
                guard known.contains(file) else { throw MediaDownloadError(message: "ファイルが見つかりません。") }
                switch action {
                case .delete:
                    try fm.removeItem(at: file)
                    VideoOptions.clearPlayback(file)
                case .move(let folder):
                    let destination = try directory(folder)
                    guard destination.standardizedFileURL.path != file.deletingLastPathComponent().standardizedFileURL.path else {
                        throw MediaDownloadError(message: "現在のフォルダです。")
                    }
                    let name = file.deletingPathExtension().lastPathComponent
                    let target = MediaFilename.available(name, in: destination, ext: file.pathExtension)
                    try fm.moveItem(at: file, to: target)
                    VideoOptions.movePlayback(from: file, to: target)
                case .audio:
                    guard file.isVideoFile else { throw AudioExport.Failure("動画を選択してください。") }
                    _ = try await AudioExport.extract(from: file)
                }
            } catch { errors[file] = error.localizedDescription }
            if index % 10 == 9 { await Task.yield() }
        }
        refresh()
        status = "\(items.count - errors.count)件を\(action.verb)しました"
        if !errors.isEmpty { status += "（失敗 \(errors.count)件）" }
        return errors
    }

    struct FolderDeletion: Equatable {
        let name: String
        let directoryID: UInt64
        let entries: [String: UInt64]
        let keepFolder: Bool
    }

    func folderInUse(_ name: String) -> Bool {
        localOperation || (active + waiting).contains { $0.folder == name }
    }

    func inspectFolder(_ name: String, keepFolder: Bool) throws -> FolderDeletion {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              folders.contains(name) else { throw MediaDownloadError(message: "フォルダが見つかりません。") }
        guard !folderInUse(name) else {
            throw MediaDownloadError(message: "保存や処理が終わってから削除してください。")
        }
        let target = try directory(name)
        func identity(_ url: URL, type: FileAttributeType) throws -> UInt64 {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard (attributes[.type] as? FileAttributeType) == type,
                  let number = attributes[.systemFileNumber] as? NSNumber else {
                throw MediaDownloadError(message: "フォルダの内容を確認できません。")
            }
            return number.uint64Value
        }
        let id = try identity(target, type: .typeDirectory)
        let items = try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
        let known = Set(files(in: name).map(\.lastPathComponent))
        var entries: [String: UInt64] = [:]
        for item in items {
            let key = item.lastPathComponent
            guard known.contains(key), entries[key] == nil else {
                throw MediaDownloadError(message: "一覧にない項目が含まれているため、一括削除できません。")
            }
            entries[key] = try identity(item, type: .typeRegular)
        }
        guard entries.count == known.count else {
            throw MediaDownloadError(message: "内容が変わりました。もう一度確認してください。")
        }
        return FolderDeletion(name: name, directoryID: id, entries: entries, keepFolder: keepFolder)
    }

    func deleteFolder(_ plan: FolderDeletion) throws {
        defer { refresh() }
        let current = try inspectFolder(plan.name, keepFolder: plan.keepFolder)
        guard current == plan else {
            throw MediaDownloadError(message: "確認後に内容が変わったため、削除を中止しました。")
        }
        let target = try directory(plan.name)
        // Never recursively delete unexpected items, even if new files arrive during removal.
        for key in plan.entries.keys {
            let file = target.appendingPathComponent(key)
            guard unlink(file.path) == 0 else {
                throw MediaDownloadError(message: "削除を完了できませんでした。残ったファイルを確認してください。")
            }
            VideoOptions.clearPlayback(file)
        }
        if !plan.keepFolder && rmdir(target.path) != 0 {
            throw MediaDownloadError(message: "フォルダが残りました。中身を確認してください。")
        }
        status = plan.keepFolder ? "\(plan.entries.count)件のファイルを削除しました" : "フォルダを削除しました"
    }

    func remove(_ file: URL) {
        guard !localOperation, files.contains(file) else { return }
        do { try fm.removeItem(at: file); VideoOptions.clearPlayback(file); refresh(); status = "削除しました" }
        catch { status = error.localizedDescription }
    }
}

private struct FolderRow: View {
    @ObservedObject var library: MediaLibrary
    let name: String
    let open: () -> Void
    @State private var options = false
    @State private var plan: MediaLibrary.FolderDeletion?
    @State private var confirming = false
    @State private var errorMessage = ""
    @State private var failed = false

    private func prepare(keepFolder: Bool) {
        do {
            plan = try library.inspectFolder(name, keepFolder: keepFolder)
            confirming = true
        } catch {
            errorMessage = error.localizedDescription
            failed = true
            library.refresh()
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "folder").font(.title2).foregroundStyle(Color.accentColor)
                    Text(name).foregroundStyle(.primary)
                    Spacer()
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityIdentifier("folder-" + name)
            Button { options = true } label: {
                Image(systemName: "ellipsis").font(.title3)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name)のフォルダ操作")
            .accessibilityIdentifier("folderActions-" + name)
            .confirmationDialog(name, isPresented: $options, titleVisibility: .visible) {
                Button("中身だけ削除", role: .destructive) { prepare(keepFolder: true) }
                    .disabled(library.files(in: name).isEmpty || library.folderInUse(name))
                Button("フォルダごと削除", role: .destructive) { prepare(keepFolder: false) }
                    .disabled(library.folderInUse(name))
                Button("キャンセル", role: .cancel) {}
            } message: {
                if library.folderInUse(name) { Text("保存や処理が終わってから削除できます。") }
            }
        }
        .alert(plan?.keepFolder == true ? "中身だけ削除しますか？" : "フォルダごと削除しますか？",
               isPresented: $confirming, presenting: plan) { selected in
            Button("削除", role: .destructive) {
                do { try library.deleteFolder(selected) }
                catch { errorMessage = error.localizedDescription; failed = true }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { selected in
            let count = selected.entries.count
            if selected.keepFolder {
                Text("「\(name)」内の\(count)件を削除します。フォルダは残ります。この操作は取り消せません。")
            } else if count == 0 {
                Text("空のフォルダ「\(name)」を削除します。")
            } else {
                Text("「\(name)」と中のファイル\(count)件を削除します。この操作は取り消せません。")
            }
        }
        .alert("削除できませんでした", isPresented: $failed) {
            Button("閉じる", role: .cancel) {}
        } message: { Text(errorMessage) }
    }
}

struct FilesView: View {
    @ObservedObject var library: MediaLibrary
    let openBrowser: () -> Void
    @AppStorage("jomonBox.fileSort") private var sort: FileSort = .nameAscending
    @State private var folder = ""
    @State private var showImporter = false
    @State private var showNewFolder = false
    @State private var folderName = ""
    @State private var videoPresentation: FilePresentation?
    @State private var presentedFile: FilePresentation?
    @State private var actionFile: URL?
    @State private var deleting: URL?
    @State private var showDelete = false
    @State private var showSort = false
    @State private var selecting = false

    var body: some View {
        if selecting {
            BatchSelectionView(library: library, folder: folder, sort: sort, selecting: $selecting)
        } else {
            browser
        }
    }

    private var browser: some View {
        List {
            if !library.status.isEmpty || library.busy {
                Section { LibraryStatus(library: library) }
            }
            if folder.isEmpty && !library.folders.isEmpty {
                Section("フォルダ") {
                    ForEach(library.folders, id: \.self) { name in
                        FolderRow(library: library, name: name) { folder = name }
                    }
                }
            }
            if !library.files(in: folder, sort: sort).isEmpty {
            Section(folder.isEmpty && !library.folders.isEmpty ? "ファイル" : "") {
                ForEach(library.files(in: folder, sort: sort), id: \.self) { file in
                    HStack(spacing: 6) {
                        Button {
                            if file.isVideoFile { videoPresentation = .playback(file) }
                            else { presentedFile = .playback(file) }
                        } label: {
                            MediaRow(file: file)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("mediaFile-" + file.lastPathComponent)
                        .contextMenu { fileActions(file) }
                        Button { actionFile = file } label: {
                            Image(systemName: "ellipsis")
                                .font(.title3)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("ファイル操作")
                        .accessibilityIdentifier("mediaActions-" + file.lastPathComponent)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        if file.isVideoFile { audioButton(file) }
                    }
                }
            }
            }
            if library.files(in: folder, sort: sort).isEmpty && (!folder.isEmpty || library.folders.isEmpty) {
                VStack(spacing: 16) {
                    Image(systemName: "folder").font(.system(size: 42, weight: .regular)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("ファイルがありません").font(.headline)
                    Button(action: openBrowser) {
                        Label("ブラウザを開く", systemImage: "safari")
                            .frame(maxWidth: 240, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("openBrowser")
                    Button("ファイルから取り込む") { showImporter = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .frame(minHeight: 44)
                        .disabled(library.busy)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .navigationTitle(folder.isEmpty ? "JOMON BOX" : folder)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !folder.isEmpty {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { folder = "" } label: { Label("ファイル", systemImage: "chevron.left") }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showSort = true } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .frame(minWidth: 32, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("並び替え")
                .accessibilityIdentifier("fileSort")
                .accessibilityValue(sort.rawValue)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { folderName = ""; showNewFolder = true } label: { Label("新規フォルダ", systemImage: "folder.badge.plus") }
                        .disabled(!folder.isEmpty)
                    Button { showImporter = true } label: { Label("ファイルから取り込む", systemImage: "square.and.arrow.down") }
                } label: { Image(systemName: "plus").accessibilityLabel("追加") }
                .disabled(library.busy)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("選択") { selecting = true }
                    .disabled(library.localOperation || library.files(in: folder).isEmpty)
                    .accessibilityIdentifier("selectFiles")
            }
        }
        .onAppear { library.refresh() }
        .sheet(isPresented: $showSort) {
            NavigationStack {
                List(FileSort.allCases) { option in
                    Button {
                        sort = option
                        showSort = false
                    } label: {
                        HStack {
                            Text(option.rawValue).foregroundStyle(.primary)
                            Spacer()
                            if sort == option { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sort == option ? .isSelected : [])
                }
                .navigationTitle("並び替え")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("閉じる") { showSort = false }
                    }
                }
            }
            .presentationDetents([.large])
        }
        .confirmationDialog("ファイル操作", isPresented: Binding(
            get: { actionFile != nil },
            set: { if !$0 { actionFile = nil } }
        ), presenting: actionFile) { selected in
            resetButton(selected)
            if selected.isVideoFile {
                Button("音声に変換（M4A）") { Task { await library.extractAudio(selected) } }
                    .disabled(library.busy)
            }
            Button("ファイルに保存") { presentedFile = .export(selected) }.disabled(library.busy)
            Button("共有・書き出し") { presentedFile = .share(selected) }
            Button("削除", role: .destructive) {
                deleting = selected
                showDelete = true
            }.disabled(library.localOperation)
            Button("キャンセル", role: .cancel) {}
        } message: { selected in
            Text(selected.lastPathComponent)
        }
        .alert("新規フォルダ", isPresented: $showNewFolder) {
            TextField("フォルダ名", text: $folderName)
            Button("作成") { library.createFolder(folderName) }
            Button("キャンセル", role: .cancel) {}
        }
        .alert("ファイルを削除しますか？", isPresented: $showDelete) {
            Button("削除", role: .destructive) { if let deleting { library.remove(deleting) }; deleting = nil }
            Button("キャンセル", role: .cancel) { deleting = nil }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.movie, .audio], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { let destination = folder; Task { await library.importMedia(url, folder: destination) } }
            case .failure(let error): library.report(error.localizedDescription)
            }
        }
        .fullScreenCover(item: $videoPresentation) { presentation in
            if case .playback(let file) = presentation {
                PlaybackView(file: file, siblings: library.files(in: folder, sort: sort), library: library)
            }
        }
        .sheet(item: $presentedFile) { presentation in
            switch presentation {
            case .playback(let file):
                PlaybackView(file: file, siblings: library.files(in: folder, sort: sort), library: library)
            case .export(let file):
                FileExportPicker(file: file)
            case .share(let file):
                FileShareSheet(file: file)
            }
        }
    }

    @ViewBuilder private func fileActions(_ file: URL) -> some View {
        resetButton(file)
        if file.isVideoFile { audioButton(file) }
        Button { presentedFile = .export(file) } label: {
            Label("ファイルに保存", systemImage: "folder")
        }.disabled(library.busy)
        ShareLink(item: file) { Label("共有・書き出し", systemImage: "square.and.arrow.up") }
        Button(role: .destructive) { deleting = file; showDelete = true } label: {
            Label("削除", systemImage: "trash")
        }.disabled(library.localOperation)
    }

    private func resetButton(_ file: URL) -> some View {
        Button("未再生に戻す") {
            VideoOptions.clearPlayback(file)
        }
    }

    private func audioButton(_ file: URL) -> some View {
        Button { Task { await library.extractAudio(file) } } label: {
            Label("音声に変換（M4A）", systemImage: "music.note")
        }.disabled(library.busy).tint(.blue)
    }
}

private enum FilePresentation: Identifiable {
    case playback(URL)
    case export(URL)
    case share(URL)

    var id: String {
        switch self {
        case .playback(let file): return "playback-" + file.absoluteString
        case .share(let file): return "share-" + file.absoluteString
        case .export(let file): return "export-" + file.absoluteString
        }
    }
}

private struct FileShareSheet: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// The system picker exports a copy directly from disk, even for large videos.
struct FileExportPicker: UIViewControllerRepresentable {
    let files: [URL]
    init(file: URL) { files = [file] }
    init(files: [URL]) { self.files = files }
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: { dismiss() }) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: files, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onFinish() }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onFinish() }
    }
}

struct LibraryStatus: View {
    @ObservedObject var library: MediaLibrary
    var body: some View {
        if !library.active.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !library.waiting.isEmpty {
                    Text("待機中 \(library.waiting.count)件").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(library.active) { job in
                    if library.active.count > 1 {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                            let value = job.progress.snapshot()
                            HStack {
                                Text(job.label).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(value.phase.rawValue)
                                if let percent = value.percent { Text("\(percent)%").monospacedDigit() }
                                if value.phase == .waitingForWiFi { cancelWait(job) }
                            }.font(.footnote)
                        }
                    } else {
                        detail(job)
                    }
                }
            }
        } else {
            HStack {
                if library.busy { ProgressView() }
                Text(library.status).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("saveStatus")
                Spacer()
            }
        }
    }

    private func cancelWait(_ job: MediaLibrary.Job) -> some View {
        Button { library.cancelWiFiWait(job) } label: {
            Image(systemName: "xmark.circle").frame(minWidth: 32, minHeight: 32)
        }.buttonStyle(.plain).accessibilityLabel("待機を取り消す")
    }

    private func detail(_ job: MediaLibrary.Job) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let value = job.progress.snapshot()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(value.phase.rawValue)
                        .accessibilityIdentifier("saveStatus")
                    Spacer()
                    if value.phase == .waitingForWiFi {
                        cancelWait(job)
                    } else if let percent = value.percent {
                        Text("\(percent)%").monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                if let fraction = value.fraction {
                    ProgressView(value: fraction).accessibilityLabel("ダウンロード進捗")
                }
                HStack {
                    if value.phase.isTransfer {
                        Text(bytes(value.received) + (value.expected > 0 ? " / " + bytes(value.expected) : " 受信済み"))
                    }
                    Spacer()
                    if value.phase.isTransfer && value.elapsed > 0 {
                        Text(String(format: "%.2f MB/s", value.bytesPerSecond / 1_000_000))
                    }
                    Text(String(format: "%d:%02d 経過", value.elapsed / 60, value.elapsed % 60))
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.footnote)
            .padding(.vertical, 4)
        }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }
}
