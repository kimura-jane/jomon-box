import Foundation

enum FileSort: String, CaseIterable, Identifiable {
    case nameAscending = "名前（昇順）"
    case nameDescending = "名前（降順）"
    case newest = "保存日時（新しい順）"
    case oldest = "保存日時（古い順）"
    case largest = "容量（大きい順）"
    case smallest = "容量（小さい順）"

    var id: String { rawValue }

    struct Entry {
        let url: URL
        let date: Date
        let size: Int
    }

    func sorted(_ urls: [URL]) -> [URL] {
        ordered(urls.map { url in
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
            return Entry(url: url, date: values?.creationDate ?? values?.contentModificationDate ?? .distantPast,
                         size: values?.fileSize ?? -1)
        }).map(\.url)
    }

    func ordered(_ entries: [Entry]) -> [Entry] {
        entries.sorted { a, b in
            switch self {
            case .newest: if a.date != b.date { return a.date > b.date }
            case .oldest: if a.date != b.date { return a.date < b.date }
            case .largest: if a.size != b.size { return a.size > b.size }
            case .smallest: if a.size != b.size { return a.size < b.size }
            case .nameAscending, .nameDescending: break
            }
            let comparison = a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
            if comparison != .orderedSame {
                return self == .nameDescending ? comparison == .orderedDescending : comparison == .orderedAscending
            }
            return a.url.path < b.url.path
        }
    }
}
