import Foundation
import AVFoundation

struct MediaDownloadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ResolvedMedia: Decodable {
    let url: URL?
    let headers: [String: String]?
    let chunk: Int64?
    let audioChunk: Int64?
    let audioURL: URL?
    let audioHeaders: [String: String]?
    let title: String?
    let duration: Double?
    let error: String?
}

enum MediaDownload {
    static let extensions = ["mp4", "m4a", "mp3", "mov", "wav", "aac"]
    static let sources = ["youtube.com", "youtu.be", "x.com", "twitter.com", "tiktok.com", "instagram.com"]

    static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    static func isPost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return sources.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func request(for input: URL, compact: Bool) async throws -> (URLRequest, String?, URLRequest?, Int64?, Int64?, Double?) {
        guard isHTTPS(input) else { throw MediaDownloadError(message: "HTTPSのURLを入力してください。") }
        guard isPost(input) else { return (URLRequest(url: input), nil, nil, nil, nil, nil) }
        let raw = await Task.detached(priority: .userInitiated) {
            compact ? JBResolveCompactMedia(input.absoluteString) : JBResolveMedia(input.absoluteString)
        }.value
        guard let resolved = try? JSONDecoder().decode(ResolvedMedia.self, from: Data(raw.utf8)) else {
            throw MediaDownloadError(message: "動画取得エンジンを起動できませんでした。")
        }
        if let error = resolved.error { throw MediaDownloadError(message: error) }
        guard let url = resolved.url, isHTTPS(url) else {
            throw MediaDownloadError(message: "保存用URLを取得できませんでした。")
        }
        if let audio = resolved.audioURL, !isHTTPS(audio) {
            throw MediaDownloadError(message: "音声のURLが無効です。")
        }
        return (makeRequest(url, resolved.headers), resolved.title,
                resolved.audioURL.map { makeRequest($0, resolved.audioHeaders) }, resolved.chunk, resolved.audioChunk, resolved.duration)
    }

    private static func makeRequest(_ url: URL, _ headers: [String: String]?) -> URLRequest {
        var request = URLRequest(url: url)
        let allowed = ["user-agent", "referer", "origin", "accept", "accept-language"]
        for (name, value) in headers ?? [:] where allowed.contains(name.lowercased()) {
            guard !value.contains("\r"), !value.contains("\n") else { continue }
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    static func save(input: URL, folder: URL, preferredName: String = "", compact: Bool = false, wifiOnly: Bool = false, progress: DownloadProgress = DownloadProgress()) async throws -> URL {
        progress.begin(.preparing)
        let (request, title, audio, chunk, audioChunk, expected) = try await request(for: input, compact: compact)
        let ((temp, response), audioFile) = try await MediaParts.receive(
            MediaTransfer.applyingNetworkPolicy(request, wifiOnly: wifiOnly),
            audio: audio.map { MediaTransfer.applyingNetworkPolicy($0, wifiOnly: wifiOnly) },
            chunk: chunk, audioChunk: audioChunk, progress: progress)
        defer { if let audioFile { try? FileManager.default.removeItem(at: audioFile.0) } }
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
              let final = http.url, isHTTPS(final) else {
            throw MediaDownloadError(message: "ダウンロードに失敗しました。")
        }
        let types = ["video/mp4":"mp4", "audio/mp4":"m4a", "audio/mpeg":"mp3",
                     "video/quicktime":"mov", "audio/wav":"wav", "audio/x-wav":"wav",
                     "audio/aac":"aac"]
        let mime = response.mimeType?.lowercased() ?? ""
        let opaque = mime == "application/octet-stream" || mime == "binary/octet-stream"
        let ext = types[mime] ?? (opaque ? (isPost(input) ? "mp4" : final.pathExtension.lowercased()) : "")
        guard extensions.contains(ext) else {
            throw MediaDownloadError(message: "保存できる動画・音声ファイルではありません。")
        }
        // Never publish a partial or non-playable file to the library.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: temp, to: staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        if let (sound, response) = audioFile {
            guard let http = response as? HTTPURLResponse, [200, 206].contains(http.statusCode),
                  let url = http.url, isHTTPS(url) else {
                throw MediaDownloadError(message: "音声を取得できませんでした。")
            }
            let track = staging.deletingPathExtension().appendingPathExtension("m4a")
            try FileManager.default.moveItem(at: sound, to: track)
            defer { try? FileManager.default.removeItem(at: track) }
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            progress.begin(.merging)
            try await MediaMux.combine(video: staging, audio: track, output: output, expected: expected)
            progress.begin(.finishing)
            try await validate(output, requireVideo: true)
            if expected == nil { try await MediaMux.verifyDownload(output, expected: nil) }
            return try place(output, title: title ?? "動画", folder: folder, preferredName: preferredName, useTitle: isPost(input))
        }
        progress.begin(.finishing)
        try await validate(staging, requireVideo: isPost(input))
        let name = title ?? final.deletingPathExtension().lastPathComponent
        if isPost(input), ext == "mp4" {
            try await MediaMux.normalizeDownload(staging, expected: expected)
        }
        return try place(staging, title: name, folder: folder, preferredName: preferredName, useTitle: isPost(input))
    }

    static func importFile(_ input: URL, folder: URL) async throws -> URL {
        let access = input.startAccessingSecurityScopedResource()
        defer { if access { input.stopAccessingSecurityScopedResource() } }
        let ext = input.pathExtension.lowercased()
        guard extensions.contains(ext) else { throw MediaDownloadError(message: "対応していないファイル形式です。") }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.copyItem(at: input, to: staging)
        try await validate(staging, requireVideo: false)
        return try place(staging, title: input.deletingPathExtension().lastPathComponent, folder: folder)
    }

    private static func validate(_ file: URL, requireVideo: Bool) async throws {
        let asset = AVURLAsset(url: file)
        let playable = try await asset.load(.isPlayable)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard playable, (!video.isEmpty || !audio.isEmpty), !requireVideo || (!video.isEmpty && !audio.isEmpty) else {
            throw MediaDownloadError(message: "再生可能な動画・音声ではありません。")
        }
    }

    static func stem(_ value: String, explicit: Bool) -> String {
        let raw = value as NSString
        return MediaFilename.clean(explicit && extensions.contains(raw.pathExtension.lowercased())
                                   ? raw.deletingPathExtension : value)
    }

    // Only collapse alternate URLs when the provider supplies a video ID.
    static func videoKey(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        let parts = url.path.split(separator: "/")
        var id: String?
        if host == "youtu.be" {
            id = parts.first.map { String($0) }
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if parts.first == "watch" {
                id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
            } else if parts.count >= 2, ["shorts", "live", "embed"].contains(String(parts[0])) {
                id = String(parts[1])
            }
        }
        if let id, !id.isEmpty { return "youtube:" + id }
        return url.absoluteString
    }

    private static let placementLock = NSLock()

    private static func place(_ file: URL, title: String, folder: URL, preferredName: String = "", useTitle: Bool = false) throws -> URL {
        placementLock.lock()
        defer { placementLock.unlock() }
        let explicit = !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let name = stem(explicit ? preferredName : title, explicit: explicit)
        let ext = file.pathExtension
        let target: URL
        if explicit || useTitle {
            var candidate = folder.appendingPathComponent(name).appendingPathExtension(ext)
            var index = 1
            while FileManager.default.fileExists(atPath: candidate.path) {
                candidate = folder.appendingPathComponent("\(index)-\(name)").appendingPathExtension(ext)
                index += 1
            }
            target = candidate
        } else {
            target = folder.appendingPathComponent(name + "-" + String(UUID().uuidString.prefix(8))).appendingPathExtension(ext)
        }
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }
}
