import AVFoundation
import Foundation

enum AudioExport {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func extract(from source: URL) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
            throw Failure("この動画には音声がありません。")
        }
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure("このファイルから音声を取り出せません。")
        }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? fm.removeItem(at: temp) }
        session.outputURL = temp
        session.outputFileType = .m4a
        await session.export()
        guard session.status == .completed else {
            throw session.error ?? Failure("音声の変換に失敗しました。")
        }
        let output = AVURLAsset(url: temp)
        guard try await output.load(.isPlayable),
              try await output.load(.duration).seconds > 0,
              try await !output.loadTracks(withMediaType: .audio).isEmpty,
              try await output.loadTracks(withMediaType: .video).isEmpty else {
            throw Failure("変換した音声を再生できません。")
        }
        let name = MediaFilename.clean(source.deletingPathExtension().lastPathComponent)
        let target = MediaFilename.available(name, in: source.deletingLastPathComponent(), ext: "m4a")
        try fm.moveItem(at: temp, to: target)
        return target
    }
}
