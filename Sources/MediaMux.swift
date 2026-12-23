import AVFoundation
import Foundation

enum MediaMux {
    static func combine(video: URL, audio: URL, output: URL) async throws {
        let composition = AVMutableComposition()
        for (kind, url) in [(AVMediaType.video, video), (AVMediaType.audio, audio)] {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: kind).first,
                  let destination = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw failure
            }
            let range = try await source.load(.timeRange)
            guard range.duration.isNumeric, range.duration.seconds > 0 else { throw failure }
            try destination.insertTimeRange(range, of: source, at: .zero)
            if kind == .video { destination.preferredTransform = try await source.load(.preferredTransform) }
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              export.supportedFileTypes.contains(.mp4) else { throw failure }
        export.outputURL = output
        export.outputFileType = .mp4
        await export.export()
        guard export.status == .completed else { throw failure }
    }

    private static var failure: NSError {
        NSError(domain: "JomonBox.Media", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "映像と音声をMP4に結合できませんでした。"
        ])
    }
}
