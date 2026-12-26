import Foundation

@main
struct VerifyTransfer {
    static func main() async throws {
        struct Item: Identifiable { let id: Int }
        var queue = DownloadQueue<Item>()
        let started = (1...5).compactMap { queue.enqueue(Item(id: $0))?.id }
        precondition(started == [1, 2, 3])
        precondition(queue.waiting.map { $0.id } == [4, 5])
        let fourth = queue.finish(2)
        let duplicate = queue.finish(2)
        let fifth = queue.finish(1)
        precondition(fourth?.id == 4 && duplicate == nil && fifth?.id == 5)
        precondition(queue.active.map { $0.id } == [3, 4, 5])
        for id in [5, 3, 4] { _ = queue.finish(id) }
        precondition(queue.active.isEmpty && queue.waiting.isEmpty)
        print("Verified concurrent limit, FIFO and out-of-order completion")
        verifyPreferences()
        try await verifyParts()
        if let host = ProcessInfo.processInfo.environment["TEST_MEDIA_HOST"] {
            try await benchmark(host)
        }
        let progress = DownloadProgress()
        precondition(progress.snapshot().fraction == nil)
        progress.begin(.video)
        progress.update(received: 30, expected: 100)
        precondition(progress.snapshot().percent == 30)
        progress.update(received: 30, expected: -1)
        precondition(progress.snapshot().fraction == nil)
        precondition(progress.snapshot().received == 30)
        progress.update(received: 101, expected: 100)
        precondition(progress.snapshot().percent == 100)
        progress.begin(.audio)
        precondition(progress.snapshot().received == 0)
        precondition(progress.snapshot().fraction == nil)
        progress.begin(.merging)
        precondition(progress.snapshot().fraction == nil)

        // Exercise the real URLSession delegate, not a simulated percentage.
        progress.begin(.media)
        let url = URL(string: "https://cdn.jsdelivr.net/gh/kimura-jane/jomon-box@8f24ca125e782bee83079834ca44577d90a91766/Tests/fixtures/sample.mp4")!
        var downloaded: URL?
        let fixture = try Data(contentsOf: URL(fileURLWithPath: "Tests/fixtures/sample.mp4"))
        for attempt in 1...3 {
            let (candidate, response) = try await MediaTransfer.fetch(URLRequest(url: url), progress: progress)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if status == 200 {
                let bytes = try Data(contentsOf: candidate)
                precondition(bytes == fixture)
                downloaded = candidate
                break
            }
            try? FileManager.default.removeItem(at: candidate)
            guard attempt < 3, [408, 429, 500, 502, 503, 504].contains(status) else {
                fatalError("Sample transfer failed with HTTP \(status) on attempt \(attempt)")
            }
            try await Task.sleep(nanoseconds: UInt64(attempt) * 3_000_000_000)
            progress.begin(.media)
        }
        guard let file = downloaded else { fatalError("No sample downloaded") }
        defer { try? FileManager.default.removeItem(at: file) }
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! NSNumber
        let snapshot = progress.snapshot()
        precondition(snapshot.received > 0)
        precondition(snapshot.received == size.int64Value)
        if snapshot.expected > 0 {
            precondition(snapshot.percent == 100)
        }
        progress.begin(.finishing)
        precondition(progress.snapshot().percent == nil)
        print("Verified real download byte counts and phase transitions")
    }

    static func verifyPreferences() {
        let entries = [
            FileSort.Entry(url: URL(fileURLWithPath: "/B.mp4"), date: Date(timeIntervalSince1970: 3), size: 20),
            FileSort.Entry(url: URL(fileURLWithPath: "/A.mp4"), date: Date(timeIntervalSince1970: 1), size: 30),
            FileSort.Entry(url: URL(fileURLWithPath: "/C.mp4"), date: Date(timeIntervalSince1970: 2), size: 10)
        ]
        let expected: [(FileSort, [String])] = [
            (.nameAscending, ["A.mp4", "B.mp4", "C.mp4"]),
            (.nameDescending, ["C.mp4", "B.mp4", "A.mp4"]),
            (.newest, ["B.mp4", "C.mp4", "A.mp4"]),
            (.oldest, ["A.mp4", "C.mp4", "B.mp4"]),
            (.largest, ["A.mp4", "B.mp4", "C.mp4"]),
            (.smallest, ["C.mp4", "B.mp4", "A.mp4"])
        ]
        for (option, names) in expected {
            precondition(option.ordered(entries).map { $0.url.lastPathComponent } == names)
        }
        let request = URLRequest(url: URL(string: "https://example.org/media")!)
        precondition(!MediaTransfer.applyingNetworkPolicy(request, wifiOnly: true).allowsCellularAccess)
        precondition(MediaTransfer.applyingNetworkPolicy(request, wifiOnly: false).allowsCellularAccess)
        precondition(!MediaTransfer.configuration(wifiOnly: true).allowsCellularAccess)
        precondition(MediaTransfer.configuration(wifiOnly: false).allowsCellularAccess)
        print("Verified all six file orders and Wi-Fi-only transfer configuration")
    }

    static func verifyParts() async throws {
        let url = URL(string: "https://example.org/media")!
        let request = URLRequest(url: url)
        let progress = DownloadProgress()
        let fm = FileManager.default
        let original = Data(0..<11)
        func fixture(_ data: Data, _ code: Int, _ range: String) throws -> MediaParts.Download {
            let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: file)
            let http = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                headerFields: ["Content-Range": range, "ETag": "\"a\""])!
            return (file, http)
        }
        let fetch: MediaParts.Fetch = { req, _, offset, total in
            let end = min(offset + 4, 11)
            precondition(req.value(forHTTPHeaderField: "Range") == "bytes=\(offset)-\(end-1)")
            if offset > 0 {
                precondition(total == 11 && req.value(forHTTPHeaderField: "If-Range") == "\"a\"")
            }
            return try fixture(original.subdata(in: Int(offset)..<Int(end)), 206, "bytes \(offset)-\(end-1)/11")
        }
        // Fail only the second range. Reuse the validated first range and keep Wi-Fi policy.
        let retryProgress = DownloadProgress()
        var offsets = [Int64]()
        let wifi = MediaTransfer.applyingNetworkPolicy(request, wifiOnly: true)
        let resumed = try await MediaParts.download(wifi, chunk: 4, progress: retryProgress) { req, tracker, offset, total in
            precondition(!req.allowsCellularAccess)
            offsets.append(offset)
            if offsets.count == 2 { throw URLError(.networkConnectionLost) }
            return try await fetch(req, tracker, offset, total)
        }
        let resumedBytes = try Data(contentsOf: resumed.0)
        try fm.removeItem(at: resumed.0)
        precondition(offsets == [0, 4, 4, 8] && resumedBytes == original)
        precondition(retryProgress.retries.events == [.disconnected])

        let exhausted = DownloadProgress()
        var attempts = 0
        do {
            _ = try await MediaParts.download(request, chunk: nil, progress: exhausted) { _,_,_,_ in
                attempts += 1
                throw URLError(.timedOut)
            }
            fatalError("unbounded retry")
        } catch let error as URLError {
            precondition(error.code == .timedOut && attempts == 4)
            precondition(exhausted.retries.events == [.timeout, .timeout, .timeout])
        }
        for status in [401, 403, 429, 404] {
            let blocked = DownloadProgress()
            var path: URL?
            do {
                _ = try await MediaParts.download(request, chunk: nil, progress: blocked) { _,_,_,_ in
                    let part = try fixture(Data(), status, "")
                    path = part.0
                    return part
                }
                fatalError("HTTP error accepted")
            } catch let error as TransferHTTPError {
                let issue = SaveIssue.classify(error, phase: .media)
                precondition(issue == (status == 429 ? .limited : status == 404 ? .invalidResponse : .denied))
                precondition(blocked.retries.events.isEmpty && !fm.fileExists(atPath: path!.path))
            }
        }
        let both = DownloadProgress()
        let pair = try await MediaParts.receive(request, audio: request, chunk: nil, audioChunk: nil,
                                               progress: both) { _, tracker, _, _ in
            if tracker.retries.reserve(.server) != nil {
                return try fixture(original, 200, "")
            }
            throw URLError(.timedOut)
        }
        try fm.removeItem(at: pair.0.0)
        try fm.removeItem(at: pair.1!.0)
        precondition(both.retries.events.count == 2)
        precondition(both.retries.reserve(.timeout) == 3 && both.retries.reserve(.timeout) == nil)
        precondition(SaveIssue.classify(NSError(domain: "JomonBox.Media", code: 2), phase: .merging) == .duration)
        precondition(SaveIssue.classify(CocoaError(.fileWriteOutOfSpace), phase: .finishing) == .space)
        print("Verified retry limits, shared budget, range recovery, Wi-Fi and permanent errors")
        let (video, audio) = try await MediaParts.receive(request, audio: request, chunk: 4, audioChunk: 4,
                                                         progress: progress, fetch: fetch)
        for file in [video.0, audio!.0] {
            let data = try Data(contentsOf: file)
            precondition(data == original)
            try fm.removeItem(at: file)
        }
        precondition(progress.snapshot().received == 22 && progress.snapshot().percent == 100)
        progress.begin(.merging)
        progress.begin(.finishing)
        let summary = progress.summary()
        for label in ["準備", "映像", "音声", "結合", "確認・保存", "合計"] { precondition(summary.contains(label)) }
        precondition(!summary.contains("https"))
        for bad in ["bytes 1-4/11", "bytes 0-3/2", "bytes 0-3/11", "invalid"] {
            do {
                _ = try await MediaParts.download(request, chunk: 4, progress: progress) { _,_,_,_ in
                    try fixture(Data([0,1]), 206, bad)
                }
                fatalError("invalid partial response accepted")
            } catch is URLError {}
        }
        let (full, _) = try await MediaParts.download(request, chunk: 4, progress: progress) { _,_,offset,_ in
            if offset == 0 { return try fixture(original.prefix(4), 206, "bytes 0-3/11") }
            return try fixture(original, 200, "")
        }
        let data = try Data(contentsOf: full)
        precondition(data == original)
        try fm.removeItem(at: full)
    }

    static func benchmark(_ host: String) async throws {
        let video = URLRequest(url: URL(string: host + "/video")!)
        let audio = URLRequest(url: URL(string: host + "/audio")!)
        let progress = DownloadProgress()
        func check(_ pair: MediaParts.Download, _ length: Int) throws {
            defer { try? FileManager.default.removeItem(at: pair.0) }
            let bytes = try Data(contentsOf: pair.0)
            precondition(bytes == Data((0..<length).map { UInt8(truncatingIfNeeded: $0) }))
        }
        for _ in 0..<3 {
            let start = Date()
            let v = try await MediaTransfer.fetch(video, progress: progress)
            let a = try await MediaTransfer.fetch(audio, progress: progress)
            let middle = Date()
            let result = try await MediaParts.receive(video, audio: audio, chunk: 65536,
                                                       audioChunk: 65536, progress: progress)
            let finish = Date()
            try check(v, 150001)
            try check(a, 42001)
            try check(result.0, 150001)
            try check(result.1!, 42001)
            precondition(progress.snapshot().received == 192002)
            print(progress.summary())
            print("Loopback sequential and concurrent ranges (s)", middle.timeIntervalSince(start), finish.timeIntervalSince(middle))
        }
    }
}
