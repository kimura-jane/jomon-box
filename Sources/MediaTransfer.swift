import Foundation

// Owned by MediaLibrary on the main actor. Each event frees at most one slot.
struct DownloadQueue<Item: Identifiable> {
    private(set) var active: [Item] = []
    private(set) var waiting: [Item] = []

    mutating func enqueue(_ job: Item) -> Item? {
        if active.count == 3 {
            waiting.append(job)
            return nil
        }
        active.append(job)
        return job
    }

    mutating func finish(_ id: Item.ID) -> Item? {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return nil }
        active.remove(at: index)
        guard !waiting.isEmpty else { return nil }
        let next = waiting.removeFirst()
        active.append(next)
        return next
    }
}


enum SaveIssue: String, Codable, CaseIterable {
    case info = "E101", javascript = "E102", format = "E103"
    case timeout = "E201", disconnected = "E202", denied = "E203", limited = "E204"
    case server = "E205", invalidResponse = "E206", network = "E207"
    case merge = "E301", duration = "E302", validation = "E303"
    case space = "E401", write = "E402"

    static func classify(_ error: Error, phase: DownloadProgress.Phase) -> SaveIssue {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == CocoaError.fileWriteOutOfSpace.rawValue ||
           ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC) { return .space }
        if let http = error as? TransferHTTPError {
            switch http.status {
            case 401, 403: return .denied
            case 429: return .limited
            case 408, 504: return .timeout
            case 500...599: return .server
            default: return .invalidResponse
            }
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return .timeout
            case .networkConnectionLost, .notConnectedToInternet, .dataNotAllowed: return .disconnected
            case .cannotWriteToFile, .cannotCreateFile, .cannotMoveFile: return .write
            case .badServerResponse: return .invalidResponse
            default: return .network
            }
        }
        if ns.domain == "JomonBox.Media" { return ns.code == 2 ? .duration : .merge }
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain { return .write }
        switch phase {
        case .preparing:
            let reason = error.localizedDescription
            if reason.contains("（JS）") { return .javascript }
            if reason.contains("（FORMAT）") { return .format }
            if reason.contains("（TIMEOUT）") { return .timeout }
            if reason.contains("（429）") { return .limited }
            if ["（401）", "（403）", "（LOGIN）"].contains(where: { reason.contains($0) }) { return .denied }
            return .info
        case .waitingForWiFi: return .disconnected
        case .merging: return .merge
        case .finishing: return .validation
        default: return .invalidResponse
        }
    }
}

struct TransferHTTPError: LocalizedError {
    let status: Int
    var allowRetry = true
    var errorDescription: String? {
        switch status {
        case 401, 403: return "配信元がダウンロードを許可していません。"
        case 429: return "配信元のリクエスト上限です。時間をおいてください。"
        default: return "配信元からエラーが返されました（HTTP \(status)）。"
        }
    }
}

// A single three-retry budget for all ranges and both tracks of one save.
final class TransferRetries: @unchecked Sendable {
    private let lock = NSLock()
    private var issues: [SaveIssue] = []
    var events: [SaveIssue] {
        lock.lock()
        defer { lock.unlock() }
        return issues
    }

    func reserve(_ issue: SaveIssue) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard issues.count < 3 else { return nil }
        issues.append(issue)
        return issues.count
    }
}

// The session delegate runs on a serial queue, while SwiftUI reads snapshots
// on the main actor. Use a lock to avoid racing or queuing UI updates per packet.
final class DownloadProgress: @unchecked Sendable {
    let retries: TransferRetries
    init(retries: TransferRetries = TransferRetries()) { self.retries = retries }

    enum Phase: String {
        case waitingForWiFi = "Wi-Fi接続待ち"
        case preparing = "動画情報を取得中"
        case media = "ダウンロード中"
        case video = "映像をダウンロード中"
        case audio = "音声をダウンロード中"
        case pair = "映像と音声をダウンロード中"
        case merging = "映像と音声を結合中"
        case finishing = "ファイルを確認・保存中"

        var isTransfer: Bool { self == .media || self == .video || self == .audio || self == .pair }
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
        var bytesPerSecond: Double {
            Double(received) / max(0.001, ProcessInfo.processInfo.systemUptime - started)
        }
        var elapsed: Int { max(0, Int(ProcessInfo.processInfo.systemUptime - started)) }
    }

    private let lock = NSLock()
    private var state = Snapshot()
    private let created = ProcessInfo.processInfo.systemUptime
    private var lines: [String] = []
    private var finished: Double?
    private var requests = 0
    private var reused = 0

    func noteConnection(reusedConnection: Bool) {
        lock.lock()
        defer { lock.unlock() }
        requests += 1
        if reusedConnection { reused += 1 }
    }

    func endTransfer() {
        lock.lock()
        defer { lock.unlock() }
        finished = ProcessInfo.processInfo.systemUptime
    }

    private func transferLine(_ label: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let seconds = max(0.001, (finished ?? ProcessInfo.processInfo.systemUptime) - state.started)
        let mb = Double(state.received) / 1_000_000
        let connection = requests > 0 ? "・接続再利用 \(reused)/\(requests)" : ""
        return String(format: "%@ %.1f秒・%.1f MB・%.2f MB/s", label, seconds, mb, mb / seconds) + connection
    }

    // Called under the parent lock. A pair owns two distinct child trackers.
    private func currentLines() -> [String] {
        let seconds = ProcessInfo.processInfo.systemUptime - state.started
        if let pair {
            return [pair.0.transferLine("映像"), pair.1.transferLine("音声")]
        }
        if state.phase.isTransfer {
            let mb = Double(state.received) / 1_000_000
            let connection = requests > 0 ? "・接続再利用 \(reused)/\(requests)" : ""
            return [String(format: "受信 %.1f秒・%.1f MB・%.2f MB/s", seconds, mb, mb / max(seconds, 0.001)) + connection]
        }
        let label = state.phase == .waitingForWiFi ? "Wi-Fi待機" : (state.phase == .preparing ? "準備" : (state.phase == .merging ? "結合" : "確認・保存"))
        return [String(format: "%@ %.1f秒", label, seconds)]
    }

    func summary() -> String {
        lock.lock()
        defer { lock.unlock() }
        let total = String(format: "合計 %.1f秒", ProcessInfo.processInfo.systemUptime - created)
        return ([total] + lines + currentLines()).joined(separator: "\n")
    }

    private var pair: (DownloadProgress, DownloadProgress)?

    func combine(_ video: DownloadProgress, _ sound: DownloadProgress) {
        lock.lock()
        defer { lock.unlock() }
        lines += currentLines()
        state = Snapshot(phase: .pair)
        pair = (video, sound)
    }

    func begin(_ phase: Phase) {
        lock.lock()
        defer { lock.unlock() }
        if phase != .preparing { lines += currentLines() }
        pair = nil
        state = Snapshot(phase: phase)
        finished = nil
        requests = 0
        reused = 0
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
        guard let pair else { return state }
        let a = pair.0.snapshot(), b = pair.1.snapshot()
        var value = state
        value.received = min(a.received, Int64.max / 2) + min(b.received, Int64.max / 2)
        if a.expected > 0 && b.expected > 0 && a.expected <= Int64.max - b.expected {
            value.expected = a.expected + b.expected
        }
        return value
    }
}

// One delegate and one task per transfer. Move the temporary file before
// returning from didFinishDownloadingTo, then resume exactly once on completion.
final class MediaTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: DownloadProgress
    private let offset: Int64
    private let total: Int64?
    private let continuation: CheckedContinuation<(URL, URLResponse), Error>
    private var result: Result<(URL, URLResponse), Error>?

    private init(progress: DownloadProgress, offset: Int64, total: Int64?, continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        self.offset = offset
        self.total = total
        self.progress = progress
        self.continuation = continuation
    }

    // Separate pools ensure Wi-Fi-only transfers cannot reuse a cellular connection.
    static func configuration(wifiOnly: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 40
        config.timeoutIntervalForResource = 600
        config.urlCache = nil
        config.allowsCellularAccess = !wifiOnly
        return config
    }

    static func applyingNetworkPolicy(_ request: URLRequest, wifiOnly: Bool) -> URLRequest {
        var restricted = request
        restricted.allowsCellularAccess = !wifiOnly
        return restricted
    }

    private static let session = URLSession(configuration: configuration(wifiOnly: false))
    private static let wifiSession = URLSession(configuration: configuration(wifiOnly: true))

    static func fetch(_ request: URLRequest, progress: DownloadProgress, offset: Int64 = 0, total: Int64? = nil) async throws -> (URL, URLResponse) {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = MediaTransfer(progress: progress, offset: offset, total: total, continuation: continuation)
                let pool = request.allowsCellularAccess ? session : wifiSession
                let task = pool.downloadTask(with: request)
                task.delegate = delegate
                cancellation.start(task)
            }
        }, onCancel: { cancellation.cancel() })
    }

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var active: URLSessionTask?
        private var cancelled = false

        func start(_ task: URLSessionTask) {
            lock.lock()
            active = task
            let stop = cancelled
            lock.unlock()
            if stop { task.cancel() } else { task.resume() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let task = active
            lock.unlock()
            task?.cancel()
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
        completionHandler(Self.applyingNetworkPolicy(request, wifiOnly: !session.configuration.allowsCellularAccess))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 206 {
            let size = total ?? MediaParts.bounds(http)?.total ?? 0
            if totalBytesWritten <= Int64.max - offset {
                progress.update(received: offset + totalBytesWritten, expected: size)
            }
        } else {
            progress.update(received: totalBytesWritten, expected: totalBytesExpectedToWrite)
        }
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

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        for transaction in metrics.transactionMetrics where transaction.resourceFetchType == .networkLoad {
            progress.noteConnection(reusedConnection: transaction.isReusedConnection)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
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

enum MediaParts {
    typealias Download = (URL, URLResponse)
    typealias Fetch = (URLRequest, DownloadProgress, Int64, Int64?) async throws -> Download

    static func bounds(_ response: HTTPURLResponse) -> (start: Int64, end: Int64, total: Int64)? {
        guard let header = response.value(forHTTPHeaderField: "Content-Range"),
              header.lowercased().hasPrefix("bytes ") else { return nil }
        let fields = header.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 2, let total = Int64(fields[1]), total > 0, total < Int64.max / 2 else { return nil }
        let span = fields[0].split(separator: "-", omittingEmptySubsequences: false)
        guard span.count == 2, let start = Int64(span[0]), let end = Int64(span[1]),
              start >= 0, start <= end, end < total else { return nil }
        return (start, end, total)
    }

    private static func fetchPart(_ request: URLRequest, _ progress: DownloadProgress,
                                  _ offset: Int64, _ total: Int64?, _ fetch: Fetch) async throws -> Download {
        while true {
            try Task.checkCancellation()
            do {
                let item = try await fetch(request, progress, offset, total)
                if let http = item.1 as? HTTPURLResponse, http.statusCode >= 400,
                   !(offset == 0 && request.value(forHTTPHeaderField: "Range") != nil &&
                     [400, 416].contains(http.statusCode)) {
                    try? FileManager.default.removeItem(at: item.0)
                    // Respect server-directed delays by leaving those requests to manual retry.
                    if http.value(forHTTPHeaderField: "Retry-After") != nil {
                        throw TransferHTTPError(status: http.statusCode, allowRetry: false)
                    }
                    throw TransferHTTPError(status: http.statusCode)
                }
                return item
            } catch {
                try Task.checkCancellation()
                if let http = error as? TransferHTTPError {
                    guard http.allowRetry, [408, 500, 502, 503, 504].contains(http.status) else { throw error }
                } else {
                    guard let url = error as? URLError,
                          [.timedOut, .networkConnectionLost, .notConnectedToInternet,
                           .cannotConnectToHost, .dnsLookupFailed].contains(url.code) else { throw error }
                }
                guard let attempt = progress.retries.reserve(.classify(error, phase: .media)) else { throw error }
                progress.update(received: offset, expected: total ?? 0)
                try await Task.sleep(nanoseconds: UInt64(1 << (attempt - 1)) * 1_000_000_000)
            }
        }
    }

    static func download(_ request: URLRequest, chunk: Int64?, progress: DownloadProgress,
                         fetch: Fetch = MediaTransfer.fetch) async throws -> Download {
        defer { progress.endTransfer() }
        let fm = FileManager.default
        let output = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: output) } }
        var offset: Int64 = 0
        var total: Int64?
        var first: HTTPURLResponse?
        var validator: String?
        var size = chunk.flatMap { $0 > 0 && $0 <= 10 << 20 ? $0 : nil }
        while true {
            try Task.checkCancellation()
            var part = request
            if let size {
                part.setValue("bytes=\(offset)-\(min(offset + size, total ?? Int64.max) - 1)", forHTTPHeaderField: "Range")
                part.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                if let validator { part.setValue(validator, forHTTPHeaderField: "If-Range") }
            }
            let (file, response) = try await fetchPart(part, progress, offset, total, fetch)
            var returnFile = false
            defer { if !returnFile { try? fm.removeItem(at: file) } }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 200 {
                // If Range was ignored, use the complete response by itself.
                if let count = try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber {
                    progress.update(received: count.int64Value, expected: count.int64Value)
                }
                returnFile = true
                return (file, http)
            }
            if size != nil && offset == 0 && [400, 416].contains(http.statusCode) {
                size = nil
                continue
            }
            guard let size, http.statusCode == 206, let range = bounds(http),
                  range.start == offset, total == nil || total == range.total,
                  range.end == min(offset + size, range.total) - 1,
                  let bytes = try fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
                  bytes.int64Value == range.end - offset + 1 else {
                throw URLError(.badServerResponse)
            }
            let tag = http.value(forHTTPHeaderField: "ETag")
            if first == nil {
                first = http
                total = range.total
                if let tag, tag.hasPrefix("\"") { validator = tag }
                try fm.moveItem(at: file, to: output)
            } else {
                guard validator == nil || tag == validator,
                      first?.mimeType == http.mimeType else { throw URLError(.badServerResponse) }
                let writer = try FileHandle(forWritingTo: output)
                defer { try? writer.close() }
                guard try writer.seekToEnd() == UInt64(offset) else { throw URLError(.cannotWriteToFile) }
                try writer.write(contentsOf: Data(contentsOf: file, options: .mappedIfSafe))
            }
            offset = range.end + 1
            progress.update(received: offset, expected: range.total)
            if offset == range.total {
                keep = true
                return (output, http)
            }
        }
    }

    static func receive(_ request: URLRequest, audio: URLRequest?, chunk: Int64?, audioChunk: Int64?,
                        progress: DownloadProgress, fetch: @escaping Fetch = MediaTransfer.fetch) async throws -> (Download, Download?) {
        guard let audio else {
            progress.begin(.media)
            return (try await download(request, chunk: chunk, progress: progress, fetch: fetch), nil)
        }
        let videoProgress = DownloadProgress(retries: progress.retries)
        let audioProgress = DownloadProgress(retries: progress.retries)
        progress.combine(videoProgress, audioProgress)
        return try await withThrowingTaskGroup(of: (Bool, Download).self) { group in
            group.addTask { (false, try await download(request, chunk: chunk, progress: videoProgress, fetch: fetch)) }
            group.addTask { (true, try await download(audio, chunk: audioChunk, progress: audioProgress, fetch: fetch)) }
            var video: Download?, sound: Download?
            var failure: Error?
            while let result = await group.nextResult() {
                switch result {
                case .success(let (isAudio, value)):
                    if isAudio { sound = value } else { video = value }
                case .failure(let error):
                    failure = failure ?? error
                    group.cancelAll()
                }
            }
            guard let video, let sound, failure == nil else {
                for file in [video?.0, sound?.0].compactMap({ $0 }) { try? FileManager.default.removeItem(at: file) }
                throw failure ?? URLError(.badServerResponse)
            }
            return (video, sound)
        }
    }
}
