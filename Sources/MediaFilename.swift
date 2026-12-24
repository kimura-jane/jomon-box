import Foundation

enum MediaFilename {
    static func playbackTitle(_ file: URL) -> String {
        let title = file.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "JOMON BOX" : title
    }

    static func clean(_ requested: String) -> String {
        let clean = requested.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        var shortened = ""
        for character in clean {
            guard shortened.utf8.count + String(character).utf8.count <= 180 else { break }
            shortened.append(character)
        }
        shortened = shortened.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return shortened.isEmpty ? "動画" : shortened
    }

    static func available(_ name: String, in folder: URL, ext: String) -> URL {
        var index = 1
        while true {
            let stem = index == 1 ? name : "\(name) (\(index))"
            let target = folder.appendingPathComponent(stem).appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: target.path) { return target }
            index += 1
        }
    }
}
