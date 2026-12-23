import Foundation
import AVFoundation

struct MediaDownloadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ResolvedMedia: Decodable {
    let url: URL?
    let headers: [String: String]?
    let audioURL: URL?
    let audioHeaders: [String: String]?
    let title: String?
    let error: String?
}

private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, MediaDownload.isHTTPS(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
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

    static func request(for input: URL) async throws -> (URLRequest, String?, URLRequest?) {
        guard isHTTPS(input) else { throw MediaDownloadError(message: "HTTPSのURLを入力してください。") }
        guard isPost(input) else { return (URLRequest(url: input), nil, nil) }
        let raw = await Task.detached(priority: .userInitiated) {
            JBResolveMedia(input.absoluteString)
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
                resolved.audioURL.map { makeRequest($0, resolved.audioHeaders) })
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

    static func save(input: URL, folder: URL, preferredName: String = "") async throws -> URL {
        let (request, title, audio) = try await request(for: input)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temp, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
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
        if let audio {
            let (sound, response) = try await session.download(for: audio)
            defer { try? FileManager.default.removeItem(at: sound) }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let url = http.url, isHTTPS(url) else {
                throw MediaDownloadError(message: "音声を取得できませんでした。")
            }
            let track = staging.deletingPathExtension().appendingPathExtension("m4a")
            try FileManager.default.moveItem(at: sound, to: track)
            defer { try? FileManager.default.removeItem(at: track) }
            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: output) }
            try await MediaMux.combine(video: staging, audio: track, output: output)
            try await validate(output, requireVideo: true)
            return try place(output, title: title ?? "動画", folder: folder, preferredName: preferredName)
        }
        try await validate(staging, requireVideo: isPost(input))
        let name = title ?? final.deletingPathExtension().lastPathComponent
        return try place(staging, title: name, folder: folder, preferredName: preferredName)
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

    private static func place(_ file: URL, title: String, folder: URL, preferredName: String = "") throws -> URL {
        let explicit = !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var requested = explicit ? preferredName : title
        if explicit, extensions.contains((requested as NSString).pathExtension.lowercased()) {
            requested = (requested as NSString).deletingPathExtension
        }
        let clean = requested.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var shortened = ""
        for character in clean {
            guard shortened.utf8.count + String(character).utf8.count <= 180 else { break }
            shortened.append(character)
        }
        shortened = shortened.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let name = shortened.isEmpty ? "動画" : shortened
        let requestedTarget = folder.appendingPathComponent(name).appendingPathExtension(file.pathExtension)
        // Preserve all existing files, including when a user reuses a filename.
        let target = explicit && !FileManager.default.fileExists(atPath: requestedTarget.path) ? requestedTarget :
            folder.appendingPathComponent(name + "-" + String(UUID().uuidString.prefix(8))).appendingPathExtension(file.pathExtension)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }
}
