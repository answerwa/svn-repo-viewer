import Foundation

/// 二级缓存管理器。
///
/// - 内存层：手写 LRU（`MemoryLRUCache`），容量内 O(1) 访问，超容量淘汰最久未使用。
/// - 磁盘层：`~/Library/Caches/SvnRepoViewer/<Repo_Hash>/<subPath>.json`，JSON 持久化。
///
/// 查找顺序：先内存，未命中读磁盘，磁盘命中回填内存。所有方法线程安全。
///
/// 并发安全：内部通过 `NSLock` 保护内存 LRU，磁盘 IO 使用局部变量，
/// 可安全跨线程使用，故标记 `@unchecked Sendable`。
final class CacheManager: @unchecked Sendable {

    private let memory = MemoryLRUCache<RepoCacheKey, [SVNNode]>(capacity: 512)
    private let diskRoot: URL

    /// 磁盘缓存根目录：`~/Library/Caches/SvnRepoViewer/`
    static func defaultDiskRoot() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("SvnRepoViewer", isDirectory: true)
    }

    init(diskRoot: URL = CacheManager.defaultDiskRoot()) {
        self.diskRoot = diskRoot
    }

    // MARK: - 公开接口

    /// 读取节点列表：内存 → 磁盘（命中回填内存）。
    func cachedNodes(for key: RepoCacheKey) -> [SVNNode]? {
        if let nodes = memory.value(forKey: key) {
            return nodes
        }
        guard let nodes = readFromDisk(for: key) else { return nil }
        memory.setValue(nodes, forKey: key)
        return nodes
    }

    /// 写入节点列表到内存与磁盘。
    func store(_ nodes: [SVNNode], for key: RepoCacheKey) {
        memory.setValue(nodes, forKey: key)
        writeToDisk(nodes, for: key)
    }

    /// 使指定键失效（强制刷新时绕过缓存）。仅清理内存，磁盘缓存文件一并删除。
    func invalidate(_ key: RepoCacheKey) {
        memory.removeValue(forKey: key)
        removeFromDisk(for: key)
    }

    /// 清除指定仓库的全部缓存（内存 + 磁盘目录）。
    func clear(repoURL: String) {
        memory.removeAll { $0.repoURL == repoURL }
        let dir = repoDirectory(repoURL: repoURL)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - 磁盘路径

    private func repoDirectory(repoURL: String) -> URL {
        diskRoot.appendingPathComponent(FNV1a.hashString(repoURL), isDirectory: true)
    }

    private func cacheFileURL(for key: RepoCacheKey) -> URL {
        let fileName = FNV1a.hashString("\(key.repoURL)|\(key.subPath)|\(key.revision.map(String.init) ?? "HEAD")")
        return repoDirectory(repoURL: key.repoURL)
            .appendingPathComponent("\(fileName).json")
    }

    // MARK: - 磁盘读写

    private struct DiskEnvelope: Codable {
        let repoURL: String
        let subPath: String
        let revision: Int?
        let savedAt: Date
        let nodes: [SVNNode]
    }

    private func readFromDisk(for key: RepoCacheKey) -> [SVNNode]? {
        let fileURL = cacheFileURL(for: key)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard
            let envelope = try? decoder.decode(DiskEnvelope.self, from: data),
            envelope.repoURL == key.repoURL,
            envelope.subPath == key.subPath,
            envelope.revision == key.revision
        else {
            // 缓存文件损坏或键不匹配：视为 MISS
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return envelope.nodes
    }

    private func writeToDisk(_ nodes: [SVNNode], for key: RepoCacheKey) {
        let envelope = DiskEnvelope(
            repoURL: key.repoURL,
            subPath: key.subPath,
            revision: key.revision,
            savedAt: Date(),
            nodes: nodes
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(envelope) else { return }

        let dir = repoDirectory(repoURL: key.repoURL)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fileURL = cacheFileURL(for: key)
            let tempURL = fileURL.appendingPathExtension("tmp")
            try data.write(to: tempURL, options: .atomic)
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempURL)
        } catch {
            // 磁盘写入失败不影响内存缓存，静默忽略
        }
    }

    private func removeFromDisk(for key: RepoCacheKey) {
        try? FileManager.default.removeItem(at: cacheFileURL(for: key))
    }
}

// MARK: - 内存 LRU

/// 极简内存 LRU 缓存：字典 + 双向链表。
///
/// - `get`/`set`/`remove` 均为 O(1)。
/// - 容量上限：`capacity`，超出时淘汰表尾（最久未使用）。
final class MemoryLRUCache<Key: Hashable, Value> {

    private final class Node {
        let key: Key
        var value: Value
        var prev: Node?
        var next: Node?
        init(key: Key, value: Value) {
            self.key = key
            self.value = value
        }
    }

    private let capacity: Int
    private let lock = NSLock()

    private var cache: [Key: Node] = [:]
    private var head: Node?   // 最近使用
    private var tail: Node?   // 最久未使用

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func value(forKey key: Key) -> Value? {
        lock.lock(); defer { lock.unlock() }
        guard let node = cache[key] else { return nil }
        moveToHead(node)
        return node.value
    }

    func setValue(_ value: Value, forKey key: Key) {
        lock.lock(); defer { lock.unlock() }
        if let node = cache[key] {
            node.value = value
            moveToHead(node)
            return
        }
        let node = Node(key: key, value: value)
        cache[key] = node
        pushToHead(node)
        if cache.count > capacity {
            evictTail()
        }
    }

    func removeValue(forKey key: Key) {
        lock.lock(); defer { lock.unlock() }
        guard let node = cache.removeValue(forKey: key) else { return }
        unlink(node)
    }

    func removeAll(where predicate: (Key) -> Bool) {
        lock.lock(); defer { lock.unlock() }
        for (key, node) in cache where predicate(key) {
            cache.removeValue(forKey: key)
            unlink(node)
        }
    }

    // MARK: - 链表操作（须持锁调用）

    private func unlink(_ node: Node) {
        node.prev?.next = node.next
        node.next?.prev = node.prev
        if head === node { head = node.next }
        if tail === node { tail = node.prev }
        node.prev = nil
        node.next = nil
    }

    private func pushToHead(_ node: Node) {
        node.next = head
        node.prev = nil
        head?.prev = node
        head = node
        if tail == nil { tail = node }
    }

    private func moveToHead(_ node: Node) {
        guard head !== node else { return }
        unlink(node)
        pushToHead(node)
    }

    private func evictTail() {
        guard let tail else { return }
        cache.removeValue(forKey: tail.key)
        unlink(tail)
    }
}

// MARK: - 稳定哈希（FNV-1a 64）

/// FNV-1a 64 位哈希。
///
/// 用自实现而非 Swift 的 `Hasher`，因为 `Hasher` 每次进程启动 seed 随机，
/// 无法作为跨进程的持久化文件名/目录名依据。
enum FNV1a {
    private static let offsetBasis: UInt64 = 0xcbf29ce484222325
    private static let prime: UInt64 = 0x100000001b3

    static func hash(_ string: String) -> UInt64 {
        var hash = offsetBasis
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return hash
    }

    /// 返回十六进制字符串（固定 16 位），用于文件名/目录名。
    static func hashString(_ string: String) -> String {
        String(format: "%016llx", hash(string))
    }
}
