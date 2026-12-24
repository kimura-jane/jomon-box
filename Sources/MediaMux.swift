import AVFoundation
import Foundation

enum MediaMux {
    // Ignore only empty edits at the edges. Preserve gaps within the program.
    private static func samples(_ track: AVAssetTrack) async throws -> CMTimeRange {
        let range = try await track.load(.timeRange)
        guard range.start.isNumeric, range.duration.isNumeric, range.duration.seconds > 0 else { throw failure }
        let segments = try await track.load(.segments)
        let edits = segments.filter { !$0.isEmpty }
        guard let first = edits.first, let last = edits.last else { return range }
        let start = CMTimeMaximum(range.start, first.timeMapping.target.start)
        let end = CMTimeMinimum(range.end, last.timeMapping.target.end)
        guard start.isNumeric, end.isNumeric, end > start else { return range }
        return CMTimeRange(start: start, end: end)
    }

    // Older files may have an empty tail in the movie timeline. Never rewrite the file.
    static func correctedPlayback(_ asset: AVAsset) async throws -> AVComposition? {
        let duration = try await asset.load(.duration)
        return try await correctedPlayback(asset, movieDuration: duration)
    }

    static func correctedPlayback(_ asset: AVAsset, movieDuration duration: CMTime) async throws -> AVComposition? {
        guard duration.isNumeric else { return nil }
        let tracks = try await asset.load(.tracks)
        guard tracks.contains(where: { $0.mediaType == .video }) else { return nil }
        var end = CMTime.zero
        for track in tracks {
            let range = try await samples(track)
            end = CMTimeMaximum(end, range.end)
        }
        guard duration.seconds - end.seconds > 0.25, end.seconds > 0 else { return nil }
        let trimmed = AVMutableComposition()
        try await trimmed.insertTimeRange(CMTimeRange(start: .zero, duration: end), of: asset, at: .zero)
        return trimmed
    }

    static func combine(video: URL, audio: URL, output: URL) async throws {
        let composition = AVMutableComposition()
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        let picture = AVURLAsset(url: video, options: options)
        let sound = AVURLAsset(url: audio, options: options)
        guard let v = try await picture.loadTracks(withMediaType: .video).first,
              let a = try await sound.loadTracks(withMediaType: .audio).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw failure }
        let vr = try await samples(v)
        let ar = try await samples(a)
        let length = CMTimeMaximum(vr.duration, ar.duration)
        try videoTrack.insertTimeRange(vr, of: v, at: .zero)
        try audioTrack.insertTimeRange(ar, of: a, at: .zero)
        videoTrack.preferredTransform = try await v.load(.preferredTransform)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw failure }
        export.timeRange = CMTimeRange(start: .zero, duration: length)
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw failure }
        let result = AVURLAsset(url: output, options: options)
        let actual = try await result.load(.duration)
        guard actual.isNumeric, abs(actual.seconds - length.seconds) < 0.25 else { throw failure }
    }

    private static var failure: NSError {
        NSError(domain: "JomonBox.Media", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "映像と音声をMP4に結合できませんでした。"
        ])
    }
}
