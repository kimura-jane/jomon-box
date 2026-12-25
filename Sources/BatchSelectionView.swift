import SwiftUI

struct MediaRow: View {
    let file: URL
    @AppStorage private var played: Bool
    @AppStorage private var position: Double

    init(file: URL) {
        self.file = file
        _played = AppStorage(wrappedValue: false, VideoOptions.playedKey(file))
        _position = AppStorage(wrappedValue: 0, VideoOptions.positionKey(file))
    }

    var body: some View {
        HStack(spacing: 12) {
            MediaPreview(file: file)
            VStack(alignment: .leading, spacing: 4) {
                Text(file.lastPathComponent).lineLimit(2).foregroundStyle(.primary)
                HStack(spacing: 8) {
                    Text(played || position > 0 ? "再生済み" : "未再生")
                        .foregroundStyle(played || position > 0 ? Color.secondary : Color.accentColor)
                    if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                }.font(.caption)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct BatchSelectionView: View {
    @ObservedObject var library: MediaLibrary
    let folder: String
    let sort: FileSort
    @Binding var selecting: Bool
    @State private var selection: Set<URL> = []
    @State private var moving = false
    @State private var exporting = false
    @State private var deleting = false
    @State private var converting = false
    @State private var running = false
    @State private var errorMessage = ""
    @State private var showErrors = false

    private var files: [URL] { library.files(in: folder, sort: sort) }
    private var chosen: [URL] { files.filter { selection.contains($0) } }
    private var videos: [URL] { chosen.filter(\.isVideoFile) }

    var body: some View {
        List(files, id: \.self) { file in
            let checked = selection.contains(file)
            Button {
                if checked { selection.remove(file) } else { selection.insert(file) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(checked ? Color.accentColor : Color.secondary)
                    MediaRow(file: file)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(checked ? .isSelected : [])
            .accessibilityIdentifier("pick-" + file.lastPathComponent)
        }
        .listStyle(.plain)
        .disabled(running)
        .navigationTitle("\(selection.count)件選択中")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                let all = !files.isEmpty && selection.count == files.count
                Button(all ? "全解除" : "すべて選択") { selection = all ? [] : Set(files) }
                    .disabled(running)
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("キャンセル") { selecting = false }.disabled(running)
            }
        }
        .safeAreaInset(edge: .bottom) { actions }
        .onChange(of: library.files) { updated in selection.formIntersection(updated) }
        .sheet(isPresented: $moving) {
            MoveDestination(library: library, current: folder) { name in
                moving = false
                run(.move(name), chosen)
            }
        }
        .sheet(isPresented: $exporting) { FileExportPicker(files: chosen) }
        .alert("\(chosen.count)件のファイルを削除しますか？", isPresented: $deleting) {
            Button("削除", role: .destructive) { run(.delete, chosen) }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("この操作は取り消せません。") }
        .alert("動画\(videos.count)件を音声に変換しますか？", isPresented: $converting) {
            Button("変換") { run(.audio, videos) }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("元の動画を残し、同じフォルダにM4Aを保存します。") }
        .alert("処理できなかったファイル", isPresented: $showErrors) {
            Button("閉じる") {}
        } message: { Text(errorMessage) }
    }

    @ViewBuilder private var actions: some View {
        if running {
            HStack {
                ProgressView()
                Text(library.status).font(.subheadline).monospacedDigit()
            }.frame(maxWidth: .infinity, minHeight: 56).background(.bar)
        } else {
            HStack(spacing: 0) {
                Button { moving = true } label: { action("移動", "folder") }
                Button { converting = true } label: { action("音声に変換", "music.note") }
                    .disabled(videos.isEmpty || library.busy)
                Button { exporting = true } label: { action("ファイルに保存", "square.and.arrow.up") }
                Button(role: .destructive) { deleting = true } label: { action("削除", "trash") }
            }
            .disabled(selection.isEmpty || library.localOperation)
            .background(.bar)
        }
    }

    private func action(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.body)
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }

    private func run(_ action: MediaLibrary.BatchAction, _ urls: [URL]) {
        guard !running, !urls.isEmpty else { return }
        running = true
        Task {
            let errors = await library.perform(action, files: urls)
            running = false
            if errors.isEmpty {
                selecting = false
            } else {
                selection = Set(errors.keys).intersection(library.files)
                errorMessage = urls.compactMap { url in
                    errors[url].map { "\(url.lastPathComponent) — \($0)" }
                }.joined(separator: "\n")
                showErrors = true
            }
        }
    }
}

private struct MoveDestination: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: MediaLibrary
    let current: String
    let move: (String) -> Void
    @State private var creating = false
    @State private var name = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Button { creating = true } label: {
                    Label("新規フォルダ", systemImage: "folder.badge.plus")
                }
                if !current.isEmpty {
                    Button { move("") } label: { Label("JOMON BOX", systemImage: "house") }
                }
                ForEach(library.folders.filter { $0 != current }, id: \.self) { folder in
                    Button { move(folder) } label: { Label(folder, systemImage: "folder") }
                        .accessibilityIdentifier("moveTo-" + folder)
                }
            }
            .navigationTitle("移動先を選択")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
            }
            .alert("新規フォルダ", isPresented: $creating) {
                TextField("フォルダ名", text: $name)
                Button("作成して移動") {
                    if let folder = library.createFolder(name) { move(folder) }
                    else { failed = true }
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("フォルダを作成できません", isPresented: $failed) {
                Button("閉じる") {}
            } message: { Text(library.status) }
        }
    }
}
