import Foundation

/// SVN 命令执行相关错误。
enum SVNError: LocalizedError {
    case svnNotFound
    case svnFailed(message: String)
    case timeout
    case xmlParseFailed
    case notTextFile

    var errorDescription: String? {
        switch self {
        case .svnNotFound:
            return "未找到 svn 命令，请先安装：brew install subversion"
        case .svnFailed(let message):
            return "svn 执行失败：\(message)"
        case .timeout:
            return "svn 命令执行超时（30 秒）"
        case .xmlParseFailed:
            return "无法解析 svn list 的 XML 输出"
        case .notTextFile:
            return "该文件不是文本内容，无法预览"
        }
    }
}

/// 直接调用本地 svn CLI，实现目录列举与文件内容读取。
///
/// - `list`：`svn list --xml --non-interactive <URL>`，用内置 `XMLParser` 解析。
/// - `cat`：`svn cat --non-interactive <URL>`，用于双击预览文本文件。
///
/// 零第三方依赖；svn 可执行文件通过固定候选路径 + PATH 定位。
///
/// 并发安全：实例仅持有不可变的 `repoURL`，每次调用各自创建新的 `Process`，
/// 可安全跨线程使用，故标记 `@unchecked Sendable`。
final class SVNService: @unchecked Sendable {
    let repoURL: String

    init(repoURL: String) {
        self.repoURL = repoURL
    }

    // MARK: - svn 二进制定位

    /// 已解析的 svn 可执行文件绝对路径（缓存）。
    private static let resolvedBinary: String? = {
        let candidates = [
            "/opt/homebrew/bin/svn",
            "/usr/local/bin/svn",
            "/usr/bin/svn",
            "/usr/local/opt/subversion/bin/svn"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        // 回退：遍历 PATH
        let env = ProcessInfo.processInfo.environment
        guard let pathValue = env["PATH"] else { return nil }
        let fm = FileManager.default
        for dir in pathValue.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("svn").path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }()

    /// svn 是否可用。
    static var isSVNAvailable: Bool { resolvedBinary != nil }

    /// 可执行文件路径；不可用时为 nil。
    static var binaryPath: String? { resolvedBinary }

    private var svnBinaryPath: String {
        if let path = Self.resolvedBinary { return path }
        // 走到这里说明解析失败，但方法会在 runProcess 前抛出更清晰的错误；
        // 返回一个占位避免强解包。
        return "/usr/bin/env"
    }

    // MARK: - 目录列举

    /// 列举指定子路径下的直接子节点。
    func list(subPath: String) throws -> [SVNNode] {
        guard Self.resolvedBinary != nil else { throw SVNError.svnNotFound }
        let url = buildURL(subPath: subPath)
        let result = try runProcess(["--non-interactive", "list", "--xml", url])
        guard result.status == 0 else {
            let msg = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
            throw SVNError.svnFailed(message: msg)
        }
        return Self.parseListXML(data: result.stdout, subPath: normalize(subPath))
    }

    // MARK: - 文件读取（预览）

    /// 读取指定路径的文件内容（UTF-8 文本）。
    func cat(path: String) throws -> String {
        let data = try catData(path: path)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SVNError.notTextFile
        }
        return text
    }

    /// 读取指定路径的原始内容，可选定 SVN revision，适用于下载二进制文件。
    func catData(path: String, revision: Int? = nil) throws -> Data {
        guard Self.resolvedBinary != nil else { throw SVNError.svnNotFound }
        let url = buildURL(subPath: path)
        var arguments = ["--non-interactive", "cat"]
        if let revision { arguments += ["-r", "\(revision)"] }
        arguments.append(url)
        let result = try runProcess(arguments)
        guard result.status == 0 else {
            let msg = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
            throw SVNError.svnFailed(message: msg)
        }
        return result.stdout
    }

    // MARK: - 提交日志（Show Log）

    /// 拉取指定路径的提交日志（目录含全部子目录变更）。`limit` 限制返回条数，
    /// `revisionMax` 指定上限版本（用于分页：`-r revisionMax:1`，倒序输出，
    /// 取 `revisionMax` 及更早的最新 `limit` 条）。首次调用不传则获取最新条目。
    func log(path: String, limit: Int = 100, revisionMax: Int? = nil) throws -> [SVNLogEntry] {
        guard Self.resolvedBinary != nil else { throw SVNError.svnNotFound }
        let url = buildURL(subPath: path)
        var args = ["--non-interactive", "log", "--xml", "-v", "-l", "\(limit)"]
        if let revisionMax {
            args += ["-r", "\(revisionMax):1"]
        }
        args += [url]
        let result = try runProcess(args)
        guard result.status == 0 else {
            let msg = String(data: result.stderr, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "未知错误"
            throw SVNError.svnFailed(message: msg)
        }
        return Self.parseLogXML(data: result.stdout)
    }

    // MARK: - URL 拼装

    func buildURL(subPath: String) -> String {
        let base = repoURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let norm = normalize(subPath)
        if norm == "/" { return base }
        return base + norm
    }

    private func normalize(_ subPath: String) -> String {
        let trimmed = subPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "/" : "/" + trimmed
    }

    // MARK: - XML 解析（可独立测试）

    /// 解析 `svn list --xml` 输出。`subPath` 为当前列举的仓库相对路径。
    static func parseListXML(data: Data, subPath: String) -> [SVNNode] {
        let delegate = SVNListXMLParser(subPath: subPath)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        if !parser.parse() { return [] }
        return delegate.nodes
    }

    /// 解析 `svn log --xml` 输出为日志条目数组。
    static func parseLogXML(data: Data) -> [SVNLogEntry] {
        let delegate = SVNLogXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        if !parser.parse() { return [] }
        return delegate.entries
    }

    // MARK: - Process 执行

    private struct ProcessResult {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    private func runProcess(_ arguments: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: svnBinaryPath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        // 并行排空管道，避免输出量大时缓冲填满导致死锁。
        var stdoutData = Data()
        var stderrData = Data()
        let outLock = NSLock()
        let errLock = NSLock()

        let queue = DispatchQueue.global(qos: .userInitiated)
        let group = DispatchGroup()

        group.enter()
        queue.async {
            defer { group.leave() }
            while true {
                let chunk = outHandle.availableData
                if chunk.isEmpty { break }
                outLock.lock()
                stdoutData.append(chunk)
                outLock.unlock()
            }
        }
        group.enter()
        queue.async {
            defer { group.leave() }
            while true {
                let chunk = errHandle.availableData
                if chunk.isEmpty { break }
                errLock.lock()
                stderrData.append(chunk)
                errLock.unlock()
            }
        }

        try process.run()

        // 带超时等待退出
        let timeout: TimeInterval = 30
        let start = Date()
        var timedOut = false
        while process.isRunning {
            if Date().timeIntervalSince(start) > timeout {
                timedOut = true
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        group.wait()

        if timedOut { throw SVNError.timeout }
        return ProcessResult(status: process.terminationStatus, stdout: stdoutData, stderr: stderrData)
    }
}

// MARK: - svn list --xml 解析代理

/// `XMLParser` 代理：从 `svn list --xml` 输出中提取 `<entry>` 节点信息。
final class SVNListXMLParser: NSObject, XMLParserDelegate {
    private(set) var nodes: [SVNNode] = []
    private let subPath: String

    private var elementBuffer = ""
    private var inEntry = false
    private var currentKind: String?
    private var currentName: String?
    private var currentRevision: Int?
    private var currentAuthor: String?
    private var currentDate: Date?
    private var currentSize: Int64?

    init(subPath: String) {
        self.subPath = subPath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        elementBuffer = ""
        switch elementName {
        case "entry":
            inEntry = true
            currentKind = attributeDict["kind"]
            currentName = nil
            currentRevision = nil
            currentAuthor = nil
            currentDate = nil
            currentSize = nil
        case "commit":
            currentRevision = Int(attributeDict["revision"] ?? "")
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        elementBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "name":
            currentName = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "size":
            currentSize = Int64(elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines))
        case "author":
            currentAuthor = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "date":
            currentDate = SVNDateParser.parse(elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines))
        case "entry":
            guard inEntry, let name = currentName else { return }
            let isDirectory = currentKind == "dir"
            let path = Self.childPath(base: subPath, name: name)
            nodes.append(SVNNode(
                name: name,
                path: path,
                isDirectory: isDirectory,
                revision: currentRevision ?? 0,
                author: currentAuthor ?? "",
                date: currentDate ?? Date(),
                size: isDirectory ? nil : currentSize,
                children: nil
            ))
            inEntry = false
        default:
            break
        }
    }

    /// 拼接子节点完整相对路径。
    private static func childPath(base: String, name: String) -> String {
        if base == "/" { return "/" + name }
        return base + "/" + name
    }
}

/// `XMLParser` 代理：从 `svn log --xml` 输出中提取 `<logentry>` 提交日志。
///
/// 格式要点：`<logentry revision="N">` 内含 `<author>`、`<date>`、
/// `<paths><path action="M" kind="file">/path</path>…</paths>` 与 `<msg>`。
final class SVNLogXMLParser: NSObject, XMLParserDelegate {
    private(set) var entries: [SVNLogEntry] = []

    private var elementBuffer = ""
    private var currentElement = ""
    private var inLogEntry = false
    private var currentRevision: Int?
    private var currentAuthor = ""
    private var currentDate: Date?
    private var currentMsg = ""
    private var currentPaths: [SVNLogPath] = []
    private var pathAction = ""
    private var pathKind = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        elementBuffer = ""
        currentElement = elementName
        switch elementName {
        case "logentry":
            inLogEntry = true
            currentRevision = Int(attributeDict["revision"] ?? "")
            currentAuthor = ""
            currentDate = nil
            currentMsg = ""
            currentPaths = []
        case "path":
            pathAction = attributeDict["action"] ?? ""
            pathKind = attributeDict["kind"] ?? ""
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        elementBuffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "author":
            currentAuthor = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "date":
            currentDate = SVNDateParser.parse(elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines))
        case "path":
            let path = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty {
                currentPaths.append(SVNLogPath(path: path, action: pathAction, kind: pathKind))
            }
        case "msg":
            currentMsg = elementBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "logentry":
            guard inLogEntry else { return }
            entries.append(SVNLogEntry(
                revision: currentRevision ?? 0,
                author: currentAuthor,
                date: currentDate ?? Date(),
                msg: currentMsg,
                paths: currentPaths
            ))
            inLogEntry = false
        default:
            break
        }
    }
}
