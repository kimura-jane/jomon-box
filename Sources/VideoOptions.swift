import SwiftUI
import AVFoundation

struct VideoOptions: DynamicProperty {
    @AppStorage("video.thumbnails") var thumbnails = true
    @AppStorage("video.continuous") var continuous = true
    @AppStorage("video.resume") var resume = true
    @AppStorage("video.autoplay") var autoplay = true
    @AppStorage("video.forward") var forward = 15
    @AppStorage("video.back") var back = 10
    @AppStorage("video.rate") var rate = 1.0
    @AppStorage("video.external") var external = true
    @AppStorage("video.rotation") var rotation = 0
    static func playedKey(_ file: URL) -> String {
        "media.played." + file.pathComponents.suffix(2).joined(separator: "/")
    }

    static func clearPlayback(_ file: URL) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: playedKey(file))
        defaults.removeObject(forKey: positionKey(file))
    }

    static func movePlayback(from file: URL, to target: URL) {
        let defaults = UserDefaults.standard
        for key in [positionKey, playedKey] {
            let source = key(file), destination = key(target)
            guard source != destination else { continue }
            defaults.set(defaults.object(forKey: source), forKey: destination)
            defaults.removeObject(forKey: source)
        }
    }

    static func positionKey(_ file: URL) -> String {
        "video.position." + file.pathComponents.suffix(2).joined(separator: "/")
    }
}

struct VideoSettings: View {
    private var options = VideoOptions()
    var body: some View {
        Form {
            Section("再生") {
                Toggle("開いたら自動再生", isOn: options.$autoplay)
                Toggle("同じフォルダの動画を連続再生", isOn: options.$continuous)
                Toggle("前回の続きから再生", isOn: options.$resume)
                    .onChange(of: options.resume) { enabled in
                        if !enabled {
                            let defaults = UserDefaults.standard
                            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("video.position.") {
                                defaults.removeObject(forKey: key)
                            }
                        }
                    }
            }
            Section {
                SpeedControl()
                interval("早送り", options.$forward)
                interval("巻き戻し", options.$back)
            }
            Section("表示") {
                Toggle("動画のサムネイル", isOn: options.$thumbnails)
                Toggle("外部ディスプレイで再生を許可", isOn: options.$external)
                Picker("映像の向き", selection: options.$rotation) {
                    Text("標準").tag(0)
                    Text("左に90°").tag(-90)
                    Text("右に90°").tag(90)
                }
            }
        }
        .navigationTitle("動画設定")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func interval(_ label: String, _ seconds: Binding<Int>) -> some View {
        Picker(label, selection: seconds) {
            ForEach([5, 10, 15, 20, 30, 60], id: \.self) { Text("\($0)秒").tag($0) }
        }
    }
}

struct SpeedControl: View {
    @AppStorage("video.rate") private var rate = 1.0
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text("再生速度")
                Spacer()
                Text(String(format: "%.2f倍", rate)).monospacedDigit()
                    .accessibilityIdentifier("currentVideoRate")
            }
            Slider(value: $rate, in: 0.5...2, step: 0.05)
                .accessibilityLabel("再生速度")
            HStack {
                ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { speed in
                    Button(speed == 1 ? "標準" : String(format: "%.1f×", speed)) { rate = speed }
                        .buttonStyle(.borderless)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
    }
}

extension URL {
    var isVideoFile: Bool { ["mp4", "mov", "m4v"].contains(pathExtension.lowercased()) }
}

enum MediaThumbnail {
    static func firstFrame(_ file: URL, maxSize: CGFloat) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSize, height: maxSize)
        guard let frame = try? await generator.image(at: .zero), !Task.isCancelled else { return nil }
        return UIImage(cgImage: frame.image)
    }
}

struct MediaPreview: View {
    let file: URL
    @AppStorage("video.thumbnails") private var enabled = true
    @State private var image: UIImage?
    var body: some View {
        Group {
            if enabled, let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 72, height: 44).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: file.isVideoFile ? "play.rectangle" : "music.note")
                    .font(.title2).foregroundStyle(Color.accentColor)
            }
        }
        .accessibilityHidden(true)
        .task(id: enabled) {
            image = nil
            guard enabled, file.isVideoFile else { return }
            let preview = await MediaThumbnail.firstFrame(file, maxSize: 216)
            if !Task.isCancelled { image = preview }
        }
    }
}
