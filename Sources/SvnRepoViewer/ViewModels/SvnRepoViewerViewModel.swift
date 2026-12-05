import Foundation
import AppKit

/// 仓库浏览主视图模型。
///
/// 职责：连接管理、懒加载树（缓存 HIT→MISS 流转）、展开/收起、选中、
/// 强制刷新（Cmd+R/F5）、复制 URL、双击预览。
///
/// 线程模型：`@MainActor` 持有全部 UI 状态。阻塞的 svn 调用放在
/// `Task.detached` 后台执行并返回 `Result`，由 `@MainActor` 任务应用
/// 结果并更新状态，避免跨隔离区捕获 `self`。
@MainActor
final class SvnRepoViewerViewModel: ObservableObject {

    // MARK: - 输入与连接

    @Published var repoURL = ""
    @Published var initialPath = ""
    @Published var isConnected = false
    @Published var isConnecting = false

    // MARK: - 历史记录

    /// 最近打开过的仓库 URL（最新在前）。
    @Published private(set) var historyURLs: [String] = []

    private let historyKey = "SvnRepoViewer.historyRepoURLs"
    private let historyLimit = 10

    // MARK: - 树状态

    /// 根目录子节点（初始连接拉取）。由 `childrenByPath` 派生，便于统一缓存流转。
    var rootNodes: [SVNNode] { childrenByPath[rootSubPath] ?? [] }

    /// path → 已加载的直接子节点（懒加载完成后填充）。
    @Published var childrenByPath: [String: [SVNNode]] = [:]

    /// 已展开的目录 path 集合。
    @Published var expandedPaths: Set<String> = []

    /// 正在加载中的 path 集合（避免重复请求）。
    @Published var loadingPaths: Set<String> = []

    @Published var selectedNode: SVNNode?

    /// 展平后的可见树行（含展开目录的子节点与加载/空目录占位行），
    /// 供 `List` 渲染。目录展开时按 `expandedPaths` 决定是否包含子行。
    var visibleRows: [TreeRow] {
        var rows: [TreeRow] = []
        func append(_ nodes: [SVNNode], depth: Int) {
            for node in nodes {
                rows.append(TreeRow(node: node, depth: depth))
                guard node.isDirectory, expandedPaths.contains(node.path) else { continue }
                if let children = childrenByPath[node.path] {
                    if children.isEmpty {
                        rows.append(TreeRow(node: nil, depth: depth + 1,
                                            placeholder: "（空目录）", idSuffix: node.path))
                    } else {
                        append(children, depth: depth + 1)
                    }
                } else if loadingPaths.contains(node.path) {
                    rows.append(TreeRow(node: nil, depth: depth + 1,
                                        placeholder: "加载中…", idSuffix: node.path))
                }
            }
        }
        append(rootNodes, depth: 0)
        return rows
    }

    // MARK: - 预览与错误

    @Published var previewText: String?
    @Published var previewFileName: String?
    @Published var isShowingPreview = false
    @Published var errorMessage: String?

    // MARK: - 提交日志（Show Log）

    @Published var logEntries: [SVNLogEntry] = []
    @Published var logNodeName: String?
    @Published var logNodePath: String?
    @Published var isLogLoading = false

    /// 是否正在加载更早的日志（滚动到底部触发的分页加载）。
    @Published var isLogLoadingMore = false

    /// 是否还有更早的日志可分页加载。
    @Published var logHasMore = true

    /// 日志会话序号：每次全新加载（showLog / reloadLog）自增，
    /// 供视图在切换/刷新日志时重置本地选中状态（分页追加不触发）。
    @Published private(set) var logGeneration = 0

    /// 日志分页单页条数（首次加载 + 每次滚动加载）。
    private let logPageSize = 20

    /// 已加载日志中最早的 revision，用于下一次分页的上限。
    private var logOldestLoadedRevision: Int?

    // MARK: - 依赖

    private let cacheManager: CacheManager
    private var svnService: SVNService?

    init(cacheManager: CacheManager = CacheManager()) {
        self.cacheManager = cacheManager
        loadHistory()
    }

    /// svn 是否可用（用于连接表单提示）。
    var svnAvailable: Bool { SVNService.isSVNAvailable }
    var svnBinaryPath: String? { SVNService.binaryPath }

    // MARK: - 路径工具

    /// 规范化后的根子路径：`initialPath` 补前导 `/`，为空则 `/`。
    var rootSubPath: String {
        let p = initialPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return "/" }
        if p.hasPrefix("/") { return p }
        return "/" + p
    }

    private func parentPath(of path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return "/" }
        return "/" + parts.dropLast().joined(separator: "/")
    }

    // MARK: - 连接

    /// 校验输入并建立连接，初始加载根目录。
    func connect() {
        let url = repoURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            errorMessage = "请输入仓库根 URL"
            return
        }
        guard url.hasPrefix("http://") || url.hasPrefix("https://")
                || url.hasPrefix("svn://") || url.hasPrefix("file://") else {
            errorMessage = "不支持的 URL 协议（支持 http/https/svn/file）"
            return
        }
        guard SVNService.isSVNAvailable else {
            errorMessage = SVNError.svnNotFound.localizedDescription
            return
        }

        // 去掉末尾多余的斜杠，避免 URL 拼装出双斜杠
        repoURL = url.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        svnService = SVNService(repoURL: repoURL)
        isConnected = true
        recordHistory()

        // 重置树状态
        childrenByPath = [:]
        expandedPaths = []
        loadingPaths = []
        selectedNode = nil
        previewText = nil
        isShowingPreview = false

        loadRoot()
    }

    /// 断开连接并返回连接表单。
    func disconnect() {
        isConnected = false
        svnService = nil
        childrenByPath = [:]
        expandedPaths = []
        loadingPaths = []
        selectedNode = nil
        previewText = nil
        isShowingPreview = false
    }

    // MARK: - 历史记录

    /// 从 UserDefaults 加载历史记录。
    private func loadHistory() {
        historyURLs = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    /// 将当前 repoURL 记入历史（去重、置顶、截断到上限）。
    private func recordHistory() {
        let url = repoURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        historyURLs.removeAll { $0 == url }
        historyURLs.insert(url, at: 0)
        if historyURLs.count > historyLimit {
            historyURLs = Array(historyURLs.prefix(historyLimit))
        }
        UserDefaults.standard.set(historyURLs, forKey: historyKey)
    }

    /// 点击历史记录：填入 URL 并直接建立连接。
    func connectToHistory(_ url: String) {
        repoURL = url
        initialPath = ""
        connect()
    }

    // MARK: - 上级目录

    /// 是否能再往上一级切换（repoURL 尚未到主机根）。
    var canGoUp: Bool { Self.parentURL(of: repoURL) != nil }

    /// 将浏览基准 URL 提升一级，重新加载该层目录树。
    ///
    /// 典型场景：连接了一个很深的目录（如某平台子目录），想看到同级
    /// 的其它平台分支，逐级向上直到共享分支层。
    func goUp() {
        guard let parent = Self.parentURL(of: repoURL) else { return }
        repoURL = parent
        svnService = SVNService(repoURL: repoURL)

        // 重置树状态（与 connect() 一致）
        childrenByPath = [:]
        expandedPaths = []
        loadingPaths = []
        selectedNode = nil
        previewText = nil
        isShowingPreview = false

        loadRoot()
        recordHistory()
    }

    /// 计算 URL 的上一级目录；已在主机根（如 `https://host/svn`）时返回 nil。
    static func parentURL(of urlString: String) -> String? {
        var s = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty,
              let components = URLComponents(string: s) else { return nil }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        guard let lastSlash = path.lastIndex(of: "/"), lastSlash != path.startIndex else {
            return nil
        }
        let parentPath = String(path[..<lastSlash])
        guard !parentPath.isEmpty else { return nil }
        var parent = components
        parent.path = parentPath
        return parent.url?.absoluteString
    }

    // MARK: - 懒加载

    private func loadRoot() {
        loadChildren(of: rootSubPath)
    }

    /// 加载某个目录路径的直接子节点。
    ///
    /// 缓存流转（对齐规范 3.2）：
    /// 1. 内存 LRU HIT → 直接渲染；
    /// 2. 磁盘 JSON HIT → 反序列化回填内存并渲染；
    /// 3. 双 MISS → 后台 `svn list --xml`，成功写回两级缓存。
    func loadChildren(of path: String, forceRefresh: Bool = false) {
        guard let service = svnService else { return }
        if loadingPaths.contains(path) { return }

        let cache = cacheManager
        let key = RepoCacheKey(repoURL: repoURL, revision: nil, subPath: path)

        if !forceRefresh, let cached = cache.cachedNodes(for: key) {
            childrenByPath[path] = cached
            return
        }

        loadingPaths.insert(path)

        // 后台执行阻塞的 svn 调用，返回 Result，避免跨隔离区捕获 self
        let task = Task.detached(priority: .userInitiated) { () -> Result<[SVNNode], Error> in
            do {
                let nodes = try service.list(subPath: path)
                cache.store(nodes, for: key)
                return .success(nodes)
            } catch {
                return .failure(error)
            }
        }

        Task { @MainActor [weak self] in
            switch await task.value {
            case .success(let nodes):
                self?.childrenByPath[path] = nodes
                self?.loadingPaths.remove(path)
            case .failure(let error):
                self?.errorMessage = error.localizedDescription
                self?.loadingPaths.remove(path)
            }
        }
    }

    // MARK: - 展开 / 收起

    func isExpanded(_ path: String) -> Bool { expandedPaths.contains(path) }

    func toggleExpansion(of node: SVNNode) {
        guard node.isDirectory else { return }
        if expandedPaths.contains(node.path) {
            expandedPaths.remove(node.path)
        } else {
            expandedPaths.insert(node.path)
            if childrenByPath[node.path] == nil && !loadingPaths.contains(node.path) {
                loadChildren(of: node.path)
            }
        }
    }

    // MARK: - 选中

    func select(_ node: SVNNode) {
        selectedNode = node
    }

    // MARK: - 强制刷新（Cmd+R / F5）

    /// 刷新当前选中节点。选中目录 → 刷新该目录；选中文件 → 刷新其父目录。
    func refreshSelected() {
        guard let node = selectedNode else {
            refreshRoot()
            return
        }
        let path = node.isDirectory ? node.path : parentPath(of: node.path)
        forceRefresh(path)
    }

    /// 刷新根目录。
    func refreshRoot() {
        forceRefresh(rootSubPath)
    }

    /// 绕过缓存强制重新加载指定路径。
    func forceRefresh(_ path: String) {
        let key = RepoCacheKey(repoURL: repoURL, revision: nil, subPath: path)
        cacheManager.invalidate(key)
        childrenByPath[path] = nil
        loadChildren(of: path, forceRefresh: true)
    }

    // MARK: - 复制 URL

    /// 复制节点完整 SVN URL 到剪贴板。
    func copyURL(of node: SVNNode) {
        let url = svnService?.buildURL(subPath: node.path) ?? node.path
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url, forType: .string)
    }

    /// 复制节点仓库相对路径到剪贴板。
    func copyRelativePath(of node: SVNNode) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(node.path, forType: .string)
    }

    // MARK: - 预览（svn cat）

    func preview(node: SVNNode) {
        preview(path: node.path, fileName: node.name)
    }

    /// 预览指定路径，可选定提交版本。
    func preview(path: String, fileName: String, revision: Int? = nil) {
        guard let service = svnService else { return }
        previewFileName = fileName

        let task = Task.detached(priority: .userInitiated) { () -> Result<String, Error> in
            do {
                let data = try service.catData(path: path, revision: revision)
                guard var text = String(data: data, encoding: .utf8) else {
                    throw SVNError.notTextFile
                }
                let limit = 500_000
                if text.count > limit {
                    text = String(text.prefix(limit)) + "\n\n…（内容过长，仅显示前 500KB）"
                }
                return .success(text)
            } catch {
                return .failure(error)
            }
        }

        Task { @MainActor [weak self] in
            switch await task.value {
            case .success(let text):
                self?.previewText = text
                self?.isShowingPreview = true
            case .failure(let error):
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    /// 下载指定路径的原始内容并弹出保存面板。
    func download(path: String, fileName: String, revision: Int? = nil) {
        guard let service = svnService else { return }
        let task = Task.detached(priority: .userInitiated) {
            () -> Result<Data, Error> in
            do { return .success(try service.catData(path: path, revision: revision)) }
            catch { return .failure(error) }
        }

        Task { @MainActor [weak self] in
            switch await task.value {
            case .success(let data):
                let panel = NSSavePanel()
                panel.nameFieldStringValue = fileName
                panel.canCreateDirectories = true
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do { try data.write(to: url, options: .atomic) }
                catch { self?.errorMessage = error.localizedDescription }
            case .failure(let error):
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - Show Log

    /// 拉取指定节点的提交日志（目录含全部子目录变更）。
    func showLog(node: SVNNode) {
        guard let service = svnService else { return }
        logNodeName = node.name
        logNodePath = node.path
        loadLog(path: node.path, service: service)
    }

    /// 重新加载当前日志（配合日志窗口的刷新按钮）。
    func reloadLog() {
        guard let path = logNodePath, let service = svnService else { return }
        loadLog(path: path, service: service)
    }

    // MARK: - 复制 URL

    /// 复制仓库中某个路径的 URL 到剪贴板。
    /// - Parameters:
    ///   - path: 仓库相对路径（如 `/trunk`、`/trunk/file.txt`）。
    ///   - revision: 传入 revision 时追加 ` -r REV` 指定版本。
    func copyURL(path: String, withRevision revision: Int?) {
        guard let service = svnService else { return }
        var url = service.buildURL(subPath: path)
        if let revision {
            url += " -r \(revision)"
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url, forType: .string)
    }

    private func loadLog(path: String, service: SVNService) {
        logEntries = []
        logOldestLoadedRevision = nil
        logHasMore = true
        isLogLoading = true
        isLogLoadingMore = false
        logGeneration += 1

        let task = Task.detached(priority: .userInitiated) { [logPageSize] () -> Result<[SVNLogEntry], Error> in
            do {
                return .success(try service.log(path: path, limit: logPageSize))
            } catch {
                return .failure(error)
            }
        }

        Task { @MainActor [weak self, logPageSize] in
            switch await task.value {
            case .success(let entries):
                self?.logEntries = entries
                if let oldest = entries.last?.revision {
                    self?.logOldestLoadedRevision = oldest
                }
                // 满页说明后面可能还有，继续可加载；不满页说明已到最早。
                self?.logHasMore = entries.count >= logPageSize
                self?.isLogLoading = false
            case .failure(let error):
                self?.errorMessage = error.localizedDescription
                self?.isLogLoading = false
            }
        }
    }

    /// 加载更早的一页日志，追加到现有列表（滚动到底部时调用）。
    func loadMoreLog() {
        guard let service = svnService,
              let path = logNodePath,
              let oldestRev = logOldestLoadedRevision,
              logHasMore,
              !isLogLoadingMore,
              !isLogLoading else { return }

        // 已到最早版本，标记无更多并停止
        guard oldestRev > 1 else {
            logHasMore = false
            return
        }

        isLogLoadingMore = true

        let task = Task.detached(priority: .userInitiated) { [logPageSize] () -> Result<[SVNLogEntry], Error> in
            do {
                return .success(try service.log(path: path, limit: logPageSize, revisionMax: oldestRev - 1))
            } catch {
                return .failure(error)
            }
        }

        Task { @MainActor [weak self] in
            switch await task.value {
            case .success(let entries):
                guard let self else { return }
                self.logEntries += entries
                if let oldest = entries.last?.revision {
                    self.logOldestLoadedRevision = oldest
                }
                self.logHasMore = entries.count >= self.logPageSize
                self.isLogLoadingMore = false
            case .failure(let error):
                self?.errorMessage = error.localizedDescription
                self?.isLogLoadingMore = false
            }
        }
    }
}
