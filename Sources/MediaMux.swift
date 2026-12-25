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

    // AVAssetReader can report a held frame at the requested seek time.
    // Inspect the final MP4 decoding-time run instead, without reading media data.
    private struct TimingTable {
        let file: FileHandle
        typealias Box = Range<UInt64>

        func word(_ offset: UInt64) throws -> UInt64 {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: 4), data.count == 4 else { throw failure }
            return data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        }

        func children(_ parent: Box, _ name: String) throws -> [Box] {
            let kind = name.utf8.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            var result: [Box] = []
            var offset = parent.lowerBound
            for _ in 0..<4096 {
                let remaining = parent.upperBound - offset
                if remaining < 8 { return result }
                var size = try word(offset)
                let type = try word(offset + 4)
                var header: UInt64 = 8
                if size == 1 {
                    guard remaining >= 16 else { throw failure }
                    size = try (word(offset + 8) << 32) | word(offset + 12)
                    header = 16
                } else if size == 0 { size = remaining }
                guard size >= header, size <= remaining else { throw failure }
                if type == kind { result.append((offset + header)..<(offset + size)) }
                offset += size
            }
            throw failure
        }

        func field(_ box: Box, _ index: UInt64) throws -> UInt64 {
            guard box.upperBound - box.lowerBound >= index + 4 else { throw failure }
            return try word(box.lowerBound + index)
        }

        func mediaLengths() throws -> [Int32: Double] {
            let root = UInt64(0)..<(try file.seekToEnd())
            guard let movie = try children(root, "moov").first,
                  try children(movie, "mvex").isEmpty else { return [:] }
            var lengths: [Int32: Double] = [:]
            for track in try children(movie, "trak") {
                guard let header = try children(track, "tkhd").first,
                      let media = try children(track, "mdia").first,
                      let timing = try children(media, "mdhd").first,
                      let info = try children(media, "minf").first,
                      let table = try children(info, "stbl").first,
                      let times = try children(table, "stts").first else { continue }
                let id = try field(header, field(header, 0) >> 24 == 1 ? 20 : 12)
                let scale = try field(timing, field(timing, 0) >> 24 == 1 ? 20 : 12)
                let count = try field(times, 4)
                guard scale > 0, count > 0 else { continue }
                // A single, unit-rate edit may extend past the media duration.
                // Do not collapse intentional repeats, offsets or slow motion.
                var offset: UInt64 = 0
                if let edits = try children(track, "edts").first,
                   let list = try children(edits, "elst").first {
                    let wide = try field(list, 0) >> 24 == 1
                    guard try field(list, 4) == 1,
                          try field(list, wide ? 24 : 16) == 65536 else { continue }
                    if wide, try field(list, 16) != 0 { continue }
                    offset = try field(list, wide ? 20 : 12)
                    guard offset <= scale else { continue } // Allow small codec priming offsets.
                }
                let wide = try field(timing, 0) >> 24 == 1
                let ticks = wide ? try (field(timing, 24) << 32) | field(timing, 28) : try field(timing, 16)
                guard ticks > offset, ticks != UInt64.max, ticks != UInt64(UInt32.max) else { continue }
                let key = Int32(truncatingIfNeeded: id)
                lengths[key] = Double(ticks - offset) / Double(scale)
                guard count >= 2 else { continue }
                let last = 8 * count
                guard try field(times, last) == 1 else { continue }
                let delta = try field(times, last + 4)
                let previous = try field(times, last - 4)
                guard previous > 0, previous <= scale, delta > scale * 5,
                      delta > previous * 10 else { continue }
                if ticks > delta + offset {
                    // With composition offsets the first decode timestamp precedes
                    // presentation. Keep the final frame's full normal duration.
                    let priming = try children(table, "ctts").isEmpty ? offset : 0
                    lengths[key] = Double(ticks - priming - delta + previous) / Double(scale)
                }
            }
            return lengths
        }
    }

    static func mediaLengths(_ asset: AVAsset) -> [Int32: Double] {
        guard let url = (asset as? AVURLAsset)?.url, url.isFileURL,
              let file = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? file.close() }
        return (try? TimingTable(file: file).mediaLengths()) ?? [:]
    }

    private static func boundedSamples(_ track: AVAssetTrack, lengths: [Int32: Double]) async throws -> CMTimeRange {
        let range = try await samples(track)
        guard let length = lengths[track.trackID], length > 0,
              range.duration.seconds - length > 2,
              range.duration.seconds - length >= range.duration.seconds * 0.1 else { return range }
        return CMTimeRange(start: range.start, duration: CMTime(seconds: length, preferredTimescale: 60000))
    }

    // Whole-second page times may be rounded in either direction. Within that
    // uncertainty use the real packet end, never append a guessed extra second.
    private static func tolerance(_ expected: Double) -> Double {
        expected.rounded() == expected ? min(0.999, expected * 0.1) : min(0.25, expected * 0.1)
    }

    private static func mismatch(_ label: String, actual: Double, expected: Double) -> NSError {
        let detail = String(format: "元動画 %.3f秒、%@ %.3f秒。再生時間が一致しないため保存しませんでした（DURATION）。",
                            expected, label, actual)
        return NSError(domain: "JomonBox.Media", code: 2, userInfo: [NSLocalizedDescriptionKey: detail])
    }

    static func targetLength(video: CMTime, audio: CMTime, expected: Double?) throws -> CMTime {
        guard video.isNumeric, audio.isNumeric, video.seconds > 0, audio.seconds > 0 else { throw failure }
        let actual = CMTimeMaximum(video, audio)
        guard let expected, expected.isFinite, expected > 0 else { return actual }
        let slack = tolerance(expected)
        for (label, time) in [("映像", video), ("音声", audio)] {
            guard time.seconds + slack >= expected else {
                throw mismatch(label, actual: time.seconds, expected: expected)
            }
        }
        if actual.seconds <= expected { return actual }
        let shorter = CMTimeMinimum(video, audio)
        if actual.seconds - expected > slack, abs(shorter.seconds - expected) <= slack {
            // One track matches the source, including its sub-second packet end.
            return shorter
        }
        if expected.rounded() == expected, actual.seconds - expected <= slack,
           abs(video.seconds - audio.seconds) <= 0.25 { return actual }
        return CMTime(seconds: expected, preferredTimescale: 60000)
    }

    // Validate the file that will actually be published, not just the export request.
    static func verifyDownload(_ file: URL, expected: Double?) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds > 0 else { throw failure }
        let reference = expected ?? duration.seconds
        let slack = expected == nil ? 0.25 : tolerance(reference)
        guard abs(duration.seconds - reference) <= slack else {
            throw mismatch("MP4", actual: duration.seconds, expected: reference)
        }
        let lengths = mediaLengths(asset)
        for (kind, label) in [(AVMediaType.video, "映像"), (AVMediaType.audio, "音声")] {
            guard let track = try await asset.loadTracks(withMediaType: kind).first else { throw failure }
            let range = try await boundedSamples(track, lengths: lengths)
            guard abs(range.end.seconds - reference) <= slack,
                  abs(range.duration.seconds - reference) <= slack else {
                throw mismatch(label, actual: range.duration.seconds, expected: reference)
            }
        }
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
        let lengths = mediaLengths(asset)
        var end = CMTime.zero
        for track in tracks {
            let range = try await boundedSamples(track, lengths: lengths)
            end = CMTimeMaximum(end, range.end)
        }
        guard duration.seconds - end.seconds > 0.25, end.seconds > 0 else { return nil }
        let trimmed = AVMutableComposition()
        try await trimmed.insertTimeRange(CMTimeRange(start: .zero, duration: end), of: asset, at: .zero)
        return trimmed
    }

    // Only rewrite an unpublished staging file. Keep the original if export fails.
    static func normalizeDownload(_ file: URL, expected: Double?) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let duration = try await asset.load(.duration)
        guard let v = try await asset.loadTracks(withMediaType: .video).first,
              let a = try await asset.loadTracks(withMediaType: .audio).first else { throw failure }
        let lengths = mediaLengths(asset)
        let video = try await boundedSamples(v, lengths: lengths)
        let audio = try await boundedSamples(a, lengths: lengths)
        let bound = try targetLength(video: video.end, audio: audio.end, expected: expected)
        if duration.seconds - bound.seconds > 0.05 {
            let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: temp) }
            try await exportMP4(asset, length: bound, output: temp)
            try await verifyDownload(temp, expected: expected)
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
        } else {
            try await verifyDownload(file, expected: expected)
        }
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
        let vr = try await boundedSamples(v, lengths: mediaLengths(picture))
        let ar = try await boundedSamples(a, lengths: mediaLengths(sound))
        let length = try targetLength(video: vr.duration, audio: ar.duration, expected: expected)
        // Constrain both tracks before muxing so no surplus samples enter the timeline.
        let pictureRange = CMTimeRange(start: vr.start, duration: CMTimeMinimum(vr.duration, length))
        let soundRange = CMTimeRange(start: ar.start, duration: CMTimeMinimum(ar.duration, length))
        try videoTrack.insertTimeRange(pictureRange, of: v, at: .zero)
        try audioTrack.insertTimeRange(soundRange, of: a, at: .zero)
        videoTrack.preferredTransform = try await v.load(.preferredTransform)
        try await exportMP4(composition, length: length, output: output)
        if let expected { try await verifyDownload(output, expected: expected) }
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
