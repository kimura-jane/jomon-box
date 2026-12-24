import Foundation
import AVFoundation

@main struct VerifyMux {
    static func main() async throws {
        let source = URL(fileURLWithPath: "Tests/fixtures/sample.mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("動画.mp4")
        try FileManager.default.copyItem(at: source, to: original)
        let first = try await AudioExport.extract(from: original)
        let second = try await AudioExport.extract(from: original)
        precondition(first.lastPathComponent == "動画.m4a")
        precondition(second.lastPathComponent == "動画 (2).m4a")
        let unchanged = try Data(contentsOf: original) == Data(contentsOf: source)
        precondition(unchanged)
        let music = AVURLAsset(url: first)
        let length = try await music.load(.duration).seconds
        let sound = try await music.loadTracks(withMediaType: .audio)
        let picture = try await music.loadTracks(withMediaType: .video)
        precondition(length > 0.8 && length < 1.2 && sound.count == 1 && picture.isEmpty)
        do {
            _ = try await AudioExport.extract(from: first)
            fatalError("audio-only input accepted")
        } catch is AudioExport.Failure {}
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
        let movieLength = try await result.load(.duration)
        precondition(movieLength.seconds > 0.8 && movieLength.seconds < 1.2)
        let normal = try await MediaMux.correctedPlayback(result)
        precondition(normal == nil)
        let padded = AVMutableComposition()
        try await padded.insertTimeRange(CMTimeRange(start: .zero, duration: movieLength), of: result, at: .zero)
        for track in padded.tracks {
            let tail = CMTimeRange(start: track.timeRange.end, duration: movieLength)
            track.segments = track.segments + [AVCompositionTrackSegment(timeRange: tail)]
        }
        let doubled = try await padded.load(.duration)
        precondition(abs(doubled.seconds - 2 * movieLength.seconds) < 0.05)
        let fixed = try await MediaMux.correctedPlayback(padded)
        let corrected = try await fixed!.load(.duration)
        precondition(abs(corrected.seconds - movieLength.seconds) < 0.05)
        for kind in [AVMediaType.audio, .video] {
            let tracks = try await result.loadTracks(withMediaType: kind)
            precondition(tracks.count == 1)
            let duration = try await tracks[0].load(.timeRange).duration.seconds
            precondition(duration > 0.8 && duration < 1.2)
            let start = try await tracks[0].load(.timeRange).start.seconds
            precondition(abs(start) < 0.1)
        }
        print("MP4 video and external audio verified")
    }
}
