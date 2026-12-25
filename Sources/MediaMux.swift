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

    // Probe compressed packets, not decoded pixels. A static shot still has
    // timestamps. A held last frame with no more packets does not.
    private static func packetEnd(_ asset: AVAsset, track: AVAssetTrack, range: CMTimeRange) throws -> CMTime {
        let start = range.start.seconds
        let end = range.end.seconds
        guard end - start > 8 else { return range.end }
        func read(from seconds: Double, firstOnly: Bool) throws -> Double? {
            try Task.checkCancellation()
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw failure }
            reader.add(output)
            let from = CMTime(seconds: seconds, preferredTimescale: 60000)
            reader.timeRange = CMTimeRange(start: from, end: range.end)
            guard reader.startReading() else { throw failure }
            defer { reader.cancelReading() }
            var latest: Double?
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                guard pts.isFinite else { throw failure }
                if pts < seconds - 0.001 { continue }
                let length = CMSampleBufferGetDuration(buffer).seconds
                let finish = pts + (length.isFinite && length > 0 && length < 5 ? length : 0.05)
                latest = max(latest ?? finish, finish)
                if firstOnly { return latest }
            }
            guard reader.status == .completed else { throw failure }
            return latest
        }
        if try read(from: end - 4, firstOnly: true) != nil { return range.end }
        var low = start, high = end - 4
        while high - low > 3 {
            let mid = (low + high) / 2
            if try read(from: mid, firstOnly: true) == nil { high = mid }
            else { low = mid }
        }
        guard let last = try read(from: max(start, low - 1), firstOnly: false),
              last > start, end - last >= 5 else { return range.end }
        return CMTime(seconds: last, preferredTimescale: 60000)
    }

    static func boundedLength(_ length: CMTime, expected: Double?) -> CMTime {
        guard let expected, expected.isFinite, expected > 0,
              length.seconds - expected > 2 else { return length }
        // Whole-second source metadata may be rounded down.
        let margin = expected.rounded() == expected ? 0.999 : 0.05
        return CMTime(seconds: expected + margin, preferredTimescale: 60000)
    }

    // Older files may have an empty tail in the movie timeline. Never rewrite the file.
    static func correctedPlayback(_ asset: AVAsset) async throws -> AVComposition? {
        let duration = try await asset.load(.duration)
        return try await correctedPlayback(asset, movieDuration: duration)
    }

    static func correctedPlayback(_ asset: AVAsset, movieDuration duration: CMTime) async throws -> AVComposition? {
        guard duration.isNumeric else { return nil }
        let tracks = try await asset.load(.tracks).filter { $0.mediaType == .video || $0.mediaType == .audio }
        guard tracks.contains(where: { $0.mediaType == .video }) else { return nil }
        var end = CMTime.zero
        for track in tracks {
            let range = try await samples(track)
            let finalPacket = (try? packetEnd(asset, track: track, range: range)) ?? range.end
            end = CMTimeMaximum(end, finalPacket)
        }
        guard duration.seconds - end.seconds > 0.25, end.seconds > 0 else { return nil }
        let trimmed = AVMutableComposition()
        try await trimmed.insertTimeRange(CMTimeRange(start: .zero, duration: end), of: asset, at: .zero)
        return trimmed
    }

    // Only rewrite an unpublished staging file. Keep the original if export fails.
    static func normalizeDownload(_ file: URL, expected: Double) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        let bound = boundedLength(duration, expected: expected)
        guard bound < duration else { return }
        let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        try await exportMP4(asset, length: bound, output: temp)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
    }

    static func combine(video: URL, audio: URL, output: URL, expected: Double? = nil) async throws {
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
        let length = boundedLength(CMTimeMaximum(vr.duration, ar.duration), expected: expected)
        try videoTrack.insertTimeRange(vr, of: v, at: .zero)
        try audioTrack.insertTimeRange(ar, of: a, at: .zero)
        videoTrack.preferredTransform = try await v.load(.preferredTransform)
        try await exportMP4(composition, length: length, output: output)
    }

    private static func exportMP4(_ asset: AVAsset, length: CMTime, output: URL) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw failure }
        export.timeRange = CMTimeRange(start: .zero, duration: length)
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw failure }
        let result = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let actual = try await result.load(.duration)
        guard actual.isNumeric, abs(actual.seconds - length.seconds) < 0.25 else { throw failure }
    }

    private static var failure: NSError {
        NSError(domain: "JomonBox.Media", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "映像と音声をMP4に結合できませんでした。"
        ])
    }
}
