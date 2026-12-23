import Foundation
import AVFoundation

@main struct VerifyMux {
    static func main() async throws {
        let source = URL(fileURLWithPath: "Tests/fixtures/sample.mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("out.mp4")
        let audio = folder.appendingPathComponent("audio.m4a")
        let asset = AVURLAsset(url: source)
        let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)!
        exporter.outputURL = audio
        exporter.outputFileType = .m4a
        await exporter.export()
        precondition(exporter.status == .completed)
        try await MediaMux.combine(video: source, audio: audio, output: target)
        let result = AVURLAsset(url: target)
        for kind in [AVMediaType.audio, .video] {
            let tracks = try await result.loadTracks(withMediaType: kind)
            precondition(tracks.count == 1)
            let duration = try await tracks[0].load(.timeRange).duration.seconds
            precondition(duration > 0.8 && duration < 1.2)
        }
        print("MP4 video and external audio verified")
    }
}
