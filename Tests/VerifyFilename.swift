import Foundation

@main
struct VerifyFilename {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let name = MediaFilename.clean("【旅行】東京の休日")
        for suffix in ["", " (2)", " (3)"] {
            let url = MediaFilename.available(name, in: folder, ext: "mp4")
            precondition(url.lastPathComponent == "【旅行】東京の休日" + suffix + ".mp4")
            precondition(MediaFilename.playbackTitle(url) == "【旅行】東京の休日" + suffix)
            try Data([1]).write(to: url, options: .withoutOverwriting)
        }
        for ext in ["m4a", "mp3", "mov", "wav", "aac"] {
            let file = folder.appendingPathComponent("録音 1.2.\(ext)")
            precondition(MediaFilename.playbackTitle(file) == "録音 1.2")
        }
        precondition(MediaFilename.clean("...") == "動画")
        precondition(MediaFilename.clean("../東京:夜") == "東京 夜")
        precondition(MediaFilename.clean(String(repeating: "あ", count: 100)).utf8.count == 180)
    }
}
