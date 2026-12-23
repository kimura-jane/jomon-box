import Foundation

@main
struct VerifyTransfer {
    static func main() async throws {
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
        let url = URL(string: "https://raw.githubusercontent.com/kimura-jane/jomon-box/main/Tests/fixtures/sample.mp4")!
        let (file, response) = try await MediaTransfer.fetch(URLRequest(url: url), progress: progress)
        defer { try? FileManager.default.removeItem(at: file) }
        precondition((response as? HTTPURLResponse)?.statusCode == 200)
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
}
