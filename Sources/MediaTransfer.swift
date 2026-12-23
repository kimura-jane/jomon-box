import Foundation

// The session delegate runs on a serial queue, while SwiftUI reads snapshots
// on the main actor. Use a lock to avoid racing or queuing UI updates per packet.
final class DownloadProgress: @unchecked Sendable {
    enum Phase: String {
        case preparing = "動画情報を取得中"
        case media = "ダウンロード中"
        case video = "映像をダウンロード中"
        case audio = "音声をダウンロード中"
        case merging = "映像と音声を結合中"
        case finishing = "ファイルを確認・保存中"

        var isTransfer: Bool { self == .media || self == .video || self == .audio }
    }

    struct Snapshot {
        var phase: Phase = .preparing
        var received: Int64 = 0
        var expected: Int64 = 0
        var started = ProcessInfo.processInfo.systemUptime

        var fraction: Double? {
            guard expected > 0, phase.isTransfer else { return nil }
            return min(1, Double(max(0, received)) / Double(expected))
        }

        var percent: Int? { fraction.map { Int($0 * 100) } }
        var elapsed: Int { max(0, Int(ProcessInfo.processInfo.systemUptime - started)) }
    }

    private let lock = NSLock()
    private var state = Snapshot()

    func begin(_ phase: Phase) {
        lock.lock()
        defer { lock.unlock() }
        state = Snapshot(phase: phase)
    }

    func update(received: Int64, expected: Int64) {
        lock.lock()
        defer { lock.unlock() }
        state.received = max(0, received)
        state.expected = expected
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return state
    }
}

// One delegate and one task per transfer. Move the temporary file before
// returning from didFinishDownloadingTo, then resume exactly once on completion.
final class MediaTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: DownloadProgress
    private let continuation: CheckedContinuation<(URL, URLResponse), Error>
    private var result: Result<(URL, URLResponse), Error>?

    private init(progress: DownloadProgress, continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        self.progress = progress
        self.continuation = continuation
    }

    static func fetch(_ request: URLRequest, progress: DownloadProgress) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 40
            config.timeoutIntervalForResource = 600
            let delegate = MediaTransfer(progress: progress, continuation: continuation)
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        progress.update(received: totalBytesWritten, expected: totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let response = downloadTask.response else {
            result = .failure(URLError(.badServerResponse))
            return
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: file)
            result = .success((file, response))
        } catch {
            result = .failure(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        if let error {
            if case .success(let (file, _))? = result { try? FileManager.default.removeItem(at: file) }
            continuation.resume(throwing: error)
        } else if let result {
            continuation.resume(with: result)
        } else {
            continuation.resume(throwing: URLError(.badServerResponse))
        }
    }
}
