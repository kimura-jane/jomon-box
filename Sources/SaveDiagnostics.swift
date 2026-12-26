import SwiftUI
import UIKit
import CryptoKit
import Darwin

// File metadata follows moves and disappears with the file. No raw source URL here.
enum SaveIdentity {
    private static let attribute = "com.jomonbox.app.source.v1"

    static func digest(_ source: URL) -> Data {
        Data(SHA256.hash(data: Data(MediaDownload.videoKey(source).utf8)))
    }

    @discardableResult static func write(_ source: URL, to file: URL) -> Bool {
        let data = digest(source)
        return data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            setxattr(file.path, attribute, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW) == 0
        }
    }

    static func read(_ file: URL) -> Data? {
        var data = Data(count: 32)
        let count = data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            getxattr(file.path, attribute, buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
        }
        return count == 32 ? data : nil
    }
}

extension SaveIssue {
    var label: String {
        switch self {
        case .info: return "動画情報の取得"
        case .javascript: return "JavaScript処理"
        case .format: return "対応形式なし"
        case .timeout: return "タイムアウト"
        case .disconnected: return "通信切断・オフライン"
        case .denied: return "認証・アクセス拒否"
        case .limited: return "リクエスト上限"
        case .server: return "配信元の一時障害"
        case .invalidResponse: return "応答・データ異常"
        case .network: return "その他の通信エラー"
        case .merge: return "映像・音声の結合"
        case .duration: return "再生時間の不一致"
        case .validation: return "再生確認"
        case .space: return "空き容量不足"
        case .write: return "ファイルの読み書き"
        }
    }
}

struct SaveReport {
    let attempts: Int
    let successes: Int
    let recovered: Int
    let failures: [SaveIssue: Int]
    let retries: [SaveIssue: Int]
    let unknown: Int
    var rate: String {
        attempts == 0 ? "—" : String(format: "%.1f%%", 100 * Double(successes) / Double(attempts))
    }

    init(_ history: [DownloadRecord]) {
        let completed = history.filter { $0.result == "完了" }
        let failed = history.filter { $0.result == "失敗" }
        attempts = completed.count + failed.count
        successes = completed.count
        recovered = completed.filter { !($0.retries ?? []).isEmpty }.count
        failures = Dictionary(grouping: failed.compactMap(\.issue), by: { $0 }).mapValues(\.count)
        unknown = failed.filter { $0.issue == nil }.count
        let events = (completed + failed).flatMap { $0.retries ?? [] }
        retries = Dictionary(grouping: events, by: { $0 }).mapValues(\.count)
    }

    // Export only aggregate counts, known enum labels and application version.
    var text: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        var lines = ["JOMON BOX \(version) (\(build))", "直近の保存履歴（最大100件・取消を除く）",
                     "保存試行 \(attempts)件　成功率 \(rate)",
                     "成功 \(successes)件（うち転送の自動復旧 \(recovered)件）",
                     "失敗 \(attempts - successes)件"]
        if unknown > 0 { lines.append("コード未記録 \(unknown)件") }
        for issue in SaveIssue.allCases {
            let count = failures[issue] ?? 0
            let retried = retries[issue] ?? 0
            if count + retried > 0 {
                lines.append("\(issue.rawValue) \(issue.label)　最終失敗 \(count)件・再試行 \(retried)回")
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct SaveReportView: View {
    let report: SaveReport
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Text(report.text).font(.callout.monospacedDigit()).lineSpacing(5)
                    .accessibilityIdentifier("saveReport")
                Button(copied ? "コピーしました" : "診断情報をコピー") {
                    UIPasteboard.general.setItems([["public.utf8-plain-text": report.text]], options: [.localOnly: true])
                    copied = true
                }.accessibilityIdentifier("copySaveReport")
            } footer: {
                Text("コピー内容は上の集計のみです。URL、ファイル名、エラーの原文は含みません。手動での再ダウンロードは別の1件に数えます。")
            }
        }
        .navigationTitle("保存の診断")
        .navigationBarTitleDisplayMode(.inline)
    }
}
