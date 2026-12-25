import SwiftUI
import Combine
import AVKit
import MediaPlayer

struct PlaybackView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @ObservedObject var library: MediaLibrary
    private var options = VideoOptions()
    private let playlist: [URL]
    private var videos: [URL] { playlist.filter { library.files.contains($0) } }
    @State private var file: URL
    @State private var player = AVPlayer()
    @Environment(\.verticalSizeClass) private var verticalSize
    @State private var showTools = false
    @State private var artworkTask: Task<Void, Never>?
    @State private var preparation: Task<Void, Never>?
    private var landscape: Bool { file.isVideoFile && verticalSize == .compact }
    private var expanded: Bool { landscape && !showTools && !failed }
    @State private var settings = false
    @State private var speed = false
    @State private var repeatOne = false
    @State private var shuffle = false
    @State private var ended = false
    @State private var failed = false
    @State private var exporting: URL?
    @State private var pendingDeletion: URL?

    init(file: URL, siblings: [URL], library: MediaLibrary) {
        _file = State(initialValue: file)
        playlist = siblings.filter(\.isVideoFile)
        self.library = library
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if !file.isVideoFile {
                    Image(systemName: "music.note").font(.largeTitle).padding()
                }
                GeometryReader { geo in
                    let angle = file.isVideoFile ? options.rotation : 0
                    NativeMediaPlayer(player: player, pictureInPicture: file.isVideoFile)
                        .frame(width: angle == 0 ? geo.size.width : geo.size.height,
                               height: angle == 0 ? geo.size.height : geo.size.width)
                        .rotationEffect(.degrees(Double(angle)))
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                if !expanded {
                    Text(file.lastPathComponent).font(.subheadline).lineLimit(2).padding(.horizontal)
                }
                if failed { Text("再生できませんでした。").foregroundStyle(.secondary) }
                if file.isVideoFile && !expanded { controls }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: expanded ? .all : [])
            .overlay(alignment: .leading) {
                if landscape {
                    VStack(spacing: 8) {
                        if expanded {
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }.accessibilityLabel("閉じる")
                        }
                        Button { showTools.toggle() } label: {
                            Image(systemName: expanded ? "ellipsis" : "arrow.up.left.and.arrow.down.right")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(expanded ? "操作を表示" : "全画面に戻る")
                        .accessibilityIdentifier("landscapeTools")
                    }
                    .foregroundStyle(.white).background(.black.opacity(0.45), in: Capsule())
                    .padding(.leading, 4)
                }
            }
            .toolbar(expanded ? .hidden : .visible, for: .navigationBar)
            .onChange(of: verticalSize) { _ in showTools = false }
            .navigationTitle(file.isVideoFile ? "動画" : "音声")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("閉じる") { dismiss() } }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    ShareLink(item: file)
                    if file.isVideoFile {
                        Button { settings = true } label: {
                            Label("動画設定", systemImage: "slider.horizontal.3")
                        }.accessibilityIdentifier("playerSettings")
                    }
                    Menu {
                        if file.isVideoFile {
                            Button {
                                let selected = file
                                dismiss()
                                Task { await library.extractAudio(selected) }
                            } label: { Label("音声に変換（M4A）", systemImage: "music.note") }
                            .disabled(library.busy)
                        }
                        Button { exporting = file } label: {
                            Label("ファイルに保存", systemImage: "folder")
                        }.disabled(library.busy)
                        Button(role: .destructive) { pendingDeletion = file } label: {
                            Label("削除", systemImage: "trash")
                        }.disabled(library.busy)
                        if file.isVideoFile {
                            Menu("動画を選択") {
                                ForEach(videos, id: \.self) { item in
                                    Button(item.lastPathComponent) { open(item, play: true) }
                                }
                            }
                        }
                    } label: { Label("ファイル操作", systemImage: "ellipsis.circle") }
                    .accessibilityIdentifier("playerActions")
                }
            }
            .sheet(isPresented: $settings) {
                NavigationStack {
                    VideoSettings().toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("完了") { settings = false } }
                    }
                }
            }
            .sheet(isPresented: $speed) {
                SpeedControl().padding().presentationDetents([.height(210)]).presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } })) {
                if let exporting { FileExportPicker(file: exporting) }
            }
            .alert("ファイルを削除しますか？", isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ), presenting: pendingDeletion) { selected in
                Button("削除", role: .destructive) {
                    guard !library.busy, library.files.contains(selected) else { return }
                    // Continuous playback may have advanced while the alert was open.
                    if selected == file {
                        player.pause()
                        player.replaceCurrentItem(with: nil)
                        dismiss()
                    }
                    library.remove(selected)
                }
                Button("キャンセル", role: .cancel) {}
            } message: { selected in
                Text(selected.lastPathComponent)
            }
        }
        .statusBarHidden(expanded)
        .onAppear {
            // Playback audio is required by the system for background video and PiP.
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            if player.currentItem == nil { open(file, play: !file.isVideoFile || options.autoplay) }
        }
        .onDisappear {
            artworkTask?.cancel()
            preparation?.cancel()
            remember()
            player.pause()
            player.replaceCurrentItem(with: nil)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        .onChange(of: scene) { if $0 != .active { remember() } }
        .onChange(of: options.thumbnails) { enabled in
            if let item = player.currentItem {
                updateArtwork(item, url: file, enabled: enabled)
            }
        }
        .onChange(of: options.external) { player.allowsExternalPlayback = $0 }
        .onChange(of: options.rate) { value in
            guard file.isVideoFile else { return }
            player.defaultRate = Float(value)
            if player.rate > 0 { player.rate = Float(value) }
        }
        .onReceive(player.publisher(for: \.timeControlStatus, options: [.new]).receive(on: DispatchQueue.main)) { state in
            guard state == .playing, player.currentItem != nil else { return }
            let key = VideoOptions.playedKey(file)
            if !UserDefaults.standard.bool(forKey: key) {
                UserDefaults.standard.set(true, forKey: key)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === player.currentItem, file.isVideoFile else { return }
            ended = true
            UserDefaults.standard.removeObject(forKey: VideoOptions.positionKey(file))
            if repeatOne { open(file, play: true) }
            else if options.continuous { advance(1) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
            if let item = note.object as? AVPlayerItem, item === player.currentItem { failed = true }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            control("前の動画", "backward.end.fill") { advance(-1) }.disabled(file == videos.first)
            control("\(options.back)秒戻る", "gobackward") { skip(-options.back) }
            Button(String(format: "%.2f×", options.rate)) { speed = true }
                .font(.subheadline.monospacedDigit()).frame(minWidth: 54, minHeight: 44)
                .accessibilityLabel("再生速度")
            control("\(options.forward)秒進む", "goforward") { skip(options.forward) }
            control("次の動画", "forward.end.fill") { advance(1) }
                .disabled(videos.count < 2 || (!shuffle && file == videos.last))
            control("シャッフル", "shuffle") { shuffle.toggle() }
                .foregroundStyle(shuffle ? Color.accentColor : .secondary)
                .accessibilityValue(shuffle ? "オン" : "オフ")
            control("1本をリピート", "repeat.1") { repeatOne.toggle() }
                .foregroundStyle(repeatOne ? Color.accentColor : .secondary)
                .accessibilityValue(repeatOne ? "オン" : "オフ")
        }
        .buttonStyle(.plain).padding(.horizontal, 4).padding(.bottom, 8)
    }

    private func control(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(title)
    }

    private func remember() {
        guard options.resume, file.isVideoFile, player.currentItem != nil else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite, seconds >= 0 else { return }
        let key = VideoOptions.positionKey(file)
        let duration = player.currentItem?.duration.seconds ?? .nan
        if seconds < 1 || (duration.isFinite && seconds >= duration - 0.5) {
            UserDefaults.standard.removeObject(forKey: key)
        } else if !ended || seconds < duration - 1 {
            UserDefaults.standard.set(seconds, forKey: key)
        }
    }

    private func open(_ url: URL, play: Bool) {
        if !ended { remember() }
        player.pause()
        file = url
        ended = false
        failed = false
        artworkTask?.cancel()
        preparation?.cancel()
        player.replaceCurrentItem(with: nil)
        preparation = Task { @MainActor in
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            var playback: AVAsset = asset
            if url.isVideoFile, let corrected = try? await MediaMux.correctedPlayback(asset) {
                playback = corrected
            }
            guard !Task.isCancelled, url == file else { return }
            start(AVPlayerItem(asset: playback), url: url, play: play, limit: playback === asset ? .infinity : playback.duration.seconds)
        }
    }

    private func start(_ item: AVPlayerItem, url: URL, play: Bool, limit: Double) {
        updateArtwork(item, url: url, enabled: options.thumbnails)
        player.replaceCurrentItem(with: item)
        player.allowsExternalPlayback = !url.isVideoFile || options.external
        player.defaultRate = url.isVideoFile ? Float(options.rate) : 1
        if options.resume && url.isVideoFile {
            let time = UserDefaults.standard.double(forKey: VideoOptions.positionKey(url))
            if time > 0 && time < limit { player.seek(to: CMTime(seconds: time, preferredTimescale: 600)) }
        }
        if play { player.play() }
    }

    private func updateArtwork(_ item: AVPlayerItem, url: URL, enabled: Bool) {
        artworkTask?.cancel()
        PlaybackMetadata.apply(to: item, url: url)
        guard enabled, url.isVideoFile else { return }
        artworkTask = Task { @MainActor in
            guard let preview = await MediaThumbnail.firstFrame(url, maxSize: 512),
                  !Task.isCancelled, player.currentItem === item else { return }
            PlaybackMetadata.apply(to: item, url: url, preview: preview)
        }
    }

    private func advance(_ delta: Int) {
        if shuffle && delta > 0, let next = videos.filter({ $0 != file }).randomElement() {
            open(next, play: true)
        } else if let index = videos.firstIndex(of: file), videos.indices.contains(index + delta) {
            open(videos[index + delta], play: true)
        }
    }

    private func skip(_ seconds: Int) {
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .nan
        var target = max(0, current + Double(seconds))
        if duration.isFinite { target = min(target, duration) }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

// AVKit owns the system PiP controls and the automatic Home transition.
struct NativeMediaPlayer: UIViewControllerRepresentable {
    let player: AVPlayer
    let pictureInPicture: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.updatesNowPlayingInfoCenter = true
        controller.player = player
        controller.showsPlaybackControls = true
        configure(controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        configure(controller)
    }

    private func configure(_ controller: AVPlayerViewController) {
        controller.allowsPictureInPicturePlayback = pictureInPicture
        controller.canStartPictureInPictureAutomaticallyFromInline = pictureInPicture
    }
}

@MainActor
private enum PlaybackMetadata {
    private static let icon: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String]
        if let name = files?.last, let image = UIImage(named: name) { return image }
        return UIImage(systemName: "play.square.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 120))?
            .withTintColor(.systemBlue, renderingMode: .alwaysOriginal)
    }()

    static func apply(to item: AVPlayerItem, url: URL, preview: UIImage? = nil) {
        let name = MediaFilename.playbackTitle(url)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = name as NSString
        title.extendedLanguageTag = "und"
        var metadata: [AVMetadataItem] = [title]
        var info: [String: Any] = [MPMediaItemPropertyTitle: name]
        if let image = preview ?? icon, let data = image.pngData() {
            let artwork = AVMutableMetadataItem()
            artwork.identifier = .commonIdentifierArtwork
            artwork.value = data as NSData
            artwork.dataType = kCMMetadataBaseDataType_PNG as String
            artwork.extendedLanguageTag = "und"
            metadata.append(artwork)
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        // Leave timing and remote commands under AVKit's control.
        item.externalMetadata = metadata
        item.nowPlayingInfo = info
    }
}
