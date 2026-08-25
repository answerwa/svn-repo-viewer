import Foundation

/// 单个 SVN 仓库节点（目录或文件）。
///
/// `children` 为 `nil` 表示「未加载」——目录节点在用户展开前不持有子节点，
/// 这是懒加载（Lazy Loading）的核心语义。
struct SVNNode: Identifiable, Codable {
    var id: String { path }
    let name: String
    let path: String              // 相对路径或绝对 URL
    let isDirectory: Bool
    let revision: Int
    let author: String
    let date: Date
    let size: Int64?
    var children: [SVNNode]?      // nil 表示未加载或属于文件节点
}

/// 缓存键：标识「某个仓库的某个路径」的一级列表。
struct RepoCacheKey: Hashable, Codable {
    let repoURL: String
    let revision: Int?
    let subPath: String
}

/// 解析 SVN 输出的时间戳（如 `2024-01-01T00:00:00.000000Z`）。
enum SVNDateParser {
    static func parse(_ string: String) -> Date {
        // ISO8601DateFormatter 优先（可带小数秒）
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: string) {
            return date
        }
        // 兜底：显式格式（SVN 通常输出 6 位小数秒）
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS'Z'"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.date(from: string) ?? Date()
    }
}

/// 一条 SVN 提交日志（`svn log --xml` 的 `<logentry>`）。
struct SVNLogEntry: Identifiable {
    var id: Int { revision }
    let revision: Int
    let author: String
    let date: Date
    let msg: String
    let paths: [SVNLogPath]
}

/// 单次提交中变更的一个路径。
struct SVNLogPath: Identifiable {
    var id: String { path }
    let path: String
    let action: String   // A/M/D/R
    let kind: String     // file / dir
}
