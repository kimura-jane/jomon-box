import Foundation
import AVFoundation

@main struct VerifyMux {
    // 12 seconds of samples followed by one frame held until 24 seconds.
    static func frozenTail(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 128, AVVideoHeightKey: 128,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: 128, kCVPixelBufferHeightKey as String: 128])
        writer.add(input)
        precondition(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<24 {
            for _ in 0..<500 where !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var buffer: CVPixelBuffer?
            precondition(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer) == kCVReturnSuccess)
            let pixel = buffer!
            CVPixelBufferLockBaseAddress(pixel, [])
            memset(CVPixelBufferGetBaseAddress(pixel)!, Int32(i * 8), CVPixelBufferGetDataSize(pixel))
            CVPixelBufferUnlockBaseAddress(pixel, [])
            precondition(adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(i), timescale: 2)))
        }
        writer.endSession(atSourceTime: CMTime(value: 24, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        precondition(writer.status == .completed)
    }

    // Synthetic timing-only boxes, no personal media or file names.
    static func checkLongLastSample(in folder: URL) throws {
        func words(_ values: [UInt32]) -> Data {
            var data = Data()
            for value in values {
                withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
            }
            return data
        }
        func box(_ name: String, _ body: Data) -> Data {
            words([UInt32(body.count + 8)]) + Data(name.utf8) + body
        }
        let header = box("tkhd", words([1, 0, 0, 1]))
        let edit = box("edts", box("elst", words([0, 1, 99457358, 1001, 65536])))
        let time = box("mdhd", words([0, 0, 0, 30000, 99458359]))
        let stts = box("stts", words([0, 2, 49678, 1001, 1, 49730681]))
        let ctts = box("ctts", words([0, 1, 49679, 1001]))
        let media = box("mdia", time + box("minf", box("stbl", stts + ctts)))
        let movie = box("moov", box("trak", header + edit + media))
        let url = folder.appendingPathComponent("timing.mp4")
        let extended = words([1]) + Data("mdat".utf8) + words([0, 16])
        try (extended + movie).write(to: url)
        let actual = MediaMux.mediaLengths(AVURLAsset(url: url))[1] ?? 0
        precondition(abs(actual - 1657.622633) < 0.00001)
    }

    static func main() async throws {
        let source = URL(fileURLWithPath: "Tests/fixtures/sample.mp4")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try checkLongLastSample(in: folder)
        let heldURL = folder.appendingPathComponent("held.mp4")
        try await frozenTail(heldURL)
        let held = AVURLAsset(url: heldURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let reported = try await held.load(.duration)
        precondition(abs(reported.seconds - 24) < 0.1)
        let repaired = try await MediaMux.correctedPlayback(held)
        guard let repaired else {
            let data = try Data(contentsOf: heldURL)
            for name in ["mdhd", "stts", "tkhd", "elst", "ctts", "mvex", "stsz"] {
                if let found = data.range(of: Data(name.utf8)) {
                    let raw = data[found.upperBound...].prefix(60).map { String(format: "%02x", $0) }.joined()
                    FileHandle.standardError.write(Data("\(name) = \(raw)\n".utf8))
                }
            }
            fatalError("Held last frame not detected")
        }
        let playable = try await repaired.load(.duration)
        precondition(playable.seconds >= 11.5 && playable.seconds <= 12.1)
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
        let remux = folder.appendingPathComponent("held-with-audio.mp4")
        try await MediaMux.combine(video: heldURL, audio: first, output: remux)
        let remuxLength = try await AVURLAsset(url: remux).load(.duration)
        precondition(abs(remuxLength.seconds - 12) < 0.1)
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
        func time(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 60000) }
        for (video, audio, expected, target) in [
            (6000.0, 3000.0, 3000.0, 3000.0),
            (3000, 6000, 3000, 3000),
            (3315.245267, 1657.647868, 1657.648, 1657.647868),
            (2844, 2844, 1422, 1422),
            (100.5, 100.5, 100.25, 100.25),
            (1657.622633, 1657.647868, 1658, 1657.647868)
        ] {
            let result = try MediaMux.targetLength(video: time(video), audio: time(audio), expected: expected)
            precondition(abs(result.seconds - target) < 0.0001)
        }
        let unknown = try MediaMux.targetLength(video: time(60), audio: time(60), expected: nil)
        precondition(unknown == time(60))
        for (video, audio) in [(1500.0, 3000.0), (3000, 1500), (1500, 1500)] {
            do {
                _ = try MediaMux.targetLength(video: time(video), audio: time(audio), expected: 3000)
                fatalError("Truncated source accepted")
            } catch { precondition((error as NSError).code == 2) }
        }
        try await MediaMux.verifyDownload(target, expected: 1)
        do {
            try await MediaMux.verifyDownload(remux, expected: 12)
            fatalError("Short audio masked by full video")
        } catch { precondition((error as NSError).code == 2) }
        // Exercise real compressed packet reads on a continuous movie longer than 8s.
        let continuous = AVMutableComposition()
        for i in 0..<12 {
            try await continuous.insertTimeRange(CMTimeRange(start: .zero, duration: movieLength), of: result,
                                                 at: CMTimeMultiply(movieLength, multiplier: Int32(i)))
        }
        let staged = folder.appendingPathComponent("oversized.mp4")
        let stageExport = AVAssetExportSession(asset: continuous, presetName: AVAssetExportPresetPassthrough)!
        stageExport.outputURL = staged
        stageExport.outputFileType = .mp4
        await stageExport.export()
        precondition(stageExport.status == .completed)
        let split = folder.appendingPathComponent("split.mp4")
        try await MediaMux.combine(video: staged, audio: staged, output: split, expected: 6.25)
        try await MediaMux.normalizeDownload(staged, expected: 6.25)
        for file in [staged, split] {
            let seconds = try await AVURLAsset(url: file).load(.duration).seconds
            precondition(abs(seconds - 6.25) < 0.05)
            try await MediaMux.verifyDownload(file, expected: 6.25)
        }
        let continuousFix = try await MediaMux.correctedPlayback(continuous)
        precondition(continuousFix == nil)
        let normal = try await MediaMux.correctedPlayback(result)
        precondition(normal == nil)
        // AVMutableComposition may discard trailing empty edits. Supply the
        // inflated container duration separately, keeping the real MP4 tracks.
        let doubled = CMTimeAdd(movieLength, movieLength)
        precondition(abs(doubled.seconds - 2 * movieLength.seconds) < 0.05)
        let fixed = try await MediaMux.correctedPlayback(result, movieDuration: doubled)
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
