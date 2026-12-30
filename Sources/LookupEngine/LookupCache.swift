import CryptoKit
import Darwin
import Foundation

public struct LookupCacheStats: Equatable, Sendable {
    public let entryCount: Int
    public let totalBytes: Int64

    public init(entryCount: Int, totalBytes: Int64) {
        self.entryCount = entryCount
        self.totalBytes = totalBytes
    }
}

/// Scalable zero-dependency disk cache for provider search/release/AcoustID JSON responses.
/// Uses 256-way directory sharding, an in-memory + persisted compact index (`_index.v1`),
/// O(log N) lazy min-heap LRU eviction, atomic POSIX rename writes, and TTL expiration.
public actor LookupCache {
    public static let shared = LookupCache()

    public static let defaultTTL: TimeInterval = 14 * 24 * 3600 // 14 days
    public static let defaultMaxEntries: Int = 20_000
    public static let defaultMaxBytes: Int64 = 500 * 1024 * 1024 // 500 MB

    private static let indexFileName = "_index.v1"
    private static let indexHeader = "TAGCRAFT_CACHE_INDEX_V1"

    private struct CacheEnvelope: Codable {
        let key: String
        let createdAt: TimeInterval
        var lastAccessedAt: TimeInterval
        let payload: Data
    }

    private struct IndexEntry {
        var createdAt: Int64
        var lastAccessedAt: Int64
        var size: Int64
        var seq: UInt64
    }

    private struct HeapNode {
        let lastAccessedAt: Int64
        let seq: UInt64
        let id: String

        @inline(__always)
        static func < (lhs: HeapNode, rhs: HeapNode) -> Bool {
            if lhs.lastAccessedAt != rhs.lastAccessedAt {
                return lhs.lastAccessedAt < rhs.lastAccessedAt
            }
            return lhs.seq < rhs.seq
        }
    }

    private let directory: URL
    private let ttl: TimeInterval
    private let maxEntries: Int
    private let maxBytes: Int64
    private let flushThreshold: Int

    private var indexLoaded = false
    private var hasLegacyFlatFiles = false
    private var entries: [String: IndexEntry] = [:]
    private var totalBytes: Int64 = 0
    private var lruHeap: [HeapNode] = []
    private var nextSeq: UInt64 = 1
    private var dirtyMutations: Int = 0
    private var writesSinceSweep: Int = 0
    private var createdShards = Set<String>()

    public init(
        directory: URL? = nil,
        ttl: TimeInterval = LookupCache.defaultTTL,
        maxEntries: Int = LookupCache.defaultMaxEntries,
        maxBytes: Int64 = LookupCache.defaultMaxBytes
    ) {
        if let directory {
            self.directory = directory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.directory = base
                .appendingPathComponent("com.amboorg.TagCraft", isDirectory: true)
                .appendingPathComponent("LookupCache", isDirectory: true)
        }
        self.ttl = max(1, ttl)
        self.maxEntries = max(1, maxEntries)
        self.maxBytes = max(1024, maxBytes)
        self.flushThreshold = min(256, max(16, self.maxEntries / 40))
    }

    public static let cacheKeyVersion = "v2"

    /// Normalizes provider + kind + query parts into a stable canonical key.
    public static func makeKey(provider: String, kind: String, parts: [String]) -> String {
        let normProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normKind = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normParts = parts.map { part -> String in
            part.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        return ([cacheKeyVersion, normProvider, normKind] + normParts).joined(separator: "|")
    }

    /// Hashes a canonical key into a 32-char lowercase hex entry ID.
    public static func entryID(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes a canonical key into a filesystem-safe filename (`<hex>.json`).
    public static func fileName(forKey key: String) -> String {
        "\(entryID(forKey: key)).json"
    }

    /// Returns cached payload if present and within TTL, updating LRU timestamp in memory (0 disk writes).
    public func get(key: String, now: Date = Date()) -> Data? {
        ensureIndexLoaded()
        let id = Self.entryID(forKey: key)
        let nowTs = Int64(now.timeIntervalSince1970)
        let ttlSecs = Int64(ttl)

        // Fast-path TTL check from index before touching disk
        if let meta = entries[id], nowTs - meta.createdAt > ttlSecs {
            removeEntryFromDiskAndIndex(id: id)
            maybeFlushIndex()
            return nil
        }

        var url = shardedURL(forID: id)
        var raw = try? Data(contentsOf: url)
        var fromLegacy = false
        if raw == nil && hasLegacyFlatFiles {
            let legacy = legacyURL(forID: id)
            if let legacyData = try? Data(contentsOf: legacy) {
                url = legacy
                raw = legacyData
                fromLegacy = true
            }
        }

        guard let data = raw,
              let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: data)
        else {
            if entries[id] != nil {
                removeEntryFromIndexOnly(id: id)
                maybeFlushIndex()
            }
            return nil
        }

        if now.timeIntervalSince1970 - envelope.createdAt > ttl {
            try? FileManager.default.removeItem(at: url)
            removeEntryFromIndexOnly(id: id)
            maybeFlushIndex()
            return nil
        }

        let created = Int64(envelope.createdAt)
        let size = Int64(data.count)
        if var existing = entries[id] {
            if nowTs > existing.lastAccessedAt {
                existing.lastAccessedAt = nowTs
                existing.createdAt = created
                existing.size = size
                let seq = allocSeq()
                existing.seq = seq
                let oldSize = entries[id]?.size ?? 0
                totalBytes += (size - oldSize)
                entries[id] = existing
                heapPush(HeapNode(lastAccessedAt: nowTs, seq: seq, id: id))
                compactHeapIfBloated()
                dirtyMutations += 1
                maybeFlushIndex()
            }
        } else if !fromLegacy {
            recordEntry(id: id, createdAt: created, lastAccessedAt: nowTs, size: size)
            maybeFlushIndex()
        }

        return envelope.payload
    }

    /// Atomically stores payload under `key` and enforces TTL + LRU limits in O(log N) memory.
    public func set(key: String, payload: Data, now: Date = Date()) {
        guard !key.isEmpty else { return }
        ensureIndexLoaded()

        let id = Self.entryID(forKey: key)
        ensureShardDirectory(forID: id)

        let nowDouble = now.timeIntervalSince1970
        let nowTs = Int64(nowDouble)
        let envelope = CacheEnvelope(
            key: key,
            createdAt: nowDouble,
            lastAccessedAt: nowDouble,
            payload: payload
        )
        guard let encoded = try? JSONEncoder().encode(envelope) else { return }

        let url = shardedURL(forID: id)
        do {
            try atomicWrite(encoded, to: url)
        } catch {
            return
        }

        if hasLegacyFlatFiles {
            let legacy = legacyURL(forID: id)
            if FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.removeItem(at: legacy)
            }
        }

        recordEntry(id: id, createdAt: nowTs, lastAccessedAt: nowTs, size: Int64(encoded.count))

        writesSinceSweep += 1
        if writesSinceSweep >= 512 {
            writesSinceSweep = 0
            evictExpiredInMemory(nowTs: nowTs)
        }

        if entries.count > maxEntries || totalBytes > maxBytes {
            evictLRU(protecting: id)
        }

        maybeFlushIndex()
    }

    /// Removes expired entries and evicts least-recently-used entries beyond `maxEntries` / `maxBytes`.
    /// Operates purely from the in-memory index (zero JSON file reads).
    public func prune(now: Date = Date()) {
        ensureIndexLoaded()
        let nowTs = Int64(now.timeIntervalSince1970)
        evictExpiredInMemory(nowTs: nowTs)
        if entries.count > maxEntries || totalBytes > maxBytes {
            evictLRU(protecting: nil)
        }
        flushIndex()
    }

    /// Persists the compact index to disk immediately if dirty.
    public func flushIndex() {
        guard indexLoaded, dirtyMutations > 0 else { return }
        writeIndexToDisk()
    }

    /// Clears all cached files (sharded + legacy) and returns how many entries were removed.
    @discardableResult
    public func clear() -> Int {
        let fm = FileManager.default
        var removed = 0

        if let topLevel = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) {
            for item in topLevel {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir && isShardDirName(item.lastPathComponent) {
                    if let children = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                        for child in children {
                            let ext = child.pathExtension
                            if ext == "json" || ext == "tmp" {
                                if (try? fm.removeItem(at: child)) != nil && ext == "json" {
                                    removed += 1
                                }
                            }
                        }
                    }
                    try? fm.removeItem(at: item)
                } else {
                    let name = item.lastPathComponent
                    let ext = item.pathExtension
                    if ext == "json" || ext == "tmp" || name == Self.indexFileName {
                        if (try? fm.removeItem(at: item)) != nil && ext == "json" {
                            removed += 1
                        }
                    }
                }
            }
        }

        entries.removeAll(keepingCapacity: false)
        lruHeap.removeAll(keepingCapacity: false)
        createdShards.removeAll(keepingCapacity: false)
        totalBytes = 0
        nextSeq = 1
        dirtyMutations = 0
        writesSinceSweep = 0
        hasLegacyFlatFiles = false
        indexLoaded = true
        return removed
    }

    /// Returns current number of cached entries and total bytes in O(1) from the index.
    public func stats() -> LookupCacheStats {
        ensureIndexLoaded()
        return LookupCacheStats(entryCount: entries.count, totalBytes: totalBytes)
    }

    // MARK: - Index Management

    private func ensureIndexLoaded() {
        guard !indexLoaded else { return }
        indexLoaded = true

        let indexURL = directory.appendingPathComponent(Self.indexFileName)
        if let raw = try? String(contentsOf: indexURL, encoding: .utf8),
           loadIndexFromText(raw) {
            // Quick check if any legacy flat .json files remain at top level
            if let top = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                hasLegacyFlatFiles = top.contains { $0.hasSuffix(".json") }
            }
            return
        }

        rebuildIndexFromDisk()
    }

    private func loadIndexFromText(_ text: String) -> Bool {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first, first == Self.indexHeader else {
            return false
        }
        lines.removeFirst()

        entries.removeAll(keepingCapacity: true)
        entries.reserveCapacity(lines.count)
        lruHeap.removeAll(keepingCapacity: true)
        lruHeap.reserveCapacity(lines.count)
        totalBytes = 0

        for line in lines {
            let cols = line.split(separator: "\t")
            guard cols.count == 4,
                  let created = Int64(cols[1]),
                  let accessed = Int64(cols[2]),
                  let size = Int64(cols[3])
            else {
                continue
            }
            let id = String(cols[0])
            let seq = allocSeq()
            entries[id] = IndexEntry(createdAt: created, lastAccessedAt: accessed, size: size, seq: seq)
            totalBytes += size
            heapPush(HeapNode(lastAccessedAt: accessed, seq: seq, id: id))
        }
        dirtyMutations = 0
        return true
    }

    /// Cold-start fallback when `_index.v1` does not exist yet: stat-only scan (zero JSON reads).
    private func rebuildIndexFromDisk() {
        let fm = FileManager.default
        guard let topLevel = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        entries.removeAll(keepingCapacity: true)
        lruHeap.removeAll(keepingCapacity: true)
        totalBytes = 0
        hasLegacyFlatFiles = false

        func indexFileURL(_ file: URL) {
            guard file.pathExtension == "json" else { return }
            let id = file.deletingPathExtension().lastPathComponent
            guard !id.isEmpty else { return }
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let mtime = Int64((values?.contentModificationDate ?? Date()).timeIntervalSince1970)
            let seq = allocSeq()
            entries[id] = IndexEntry(createdAt: mtime, lastAccessedAt: mtime, size: size, seq: seq)
            totalBytes += size
            heapPush(HeapNode(lastAccessedAt: mtime, seq: seq, id: id))
        }

        for item in topLevel {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir && isShardDirName(item.lastPathComponent) {
                createdShards.insert(item.lastPathComponent)
                if let children = try? fm.contentsOfDirectory(
                    at: item,
                    includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for child in children {
                        indexFileURL(child)
                    }
                }
            } else if item.pathExtension == "json" {
                hasLegacyFlatFiles = true
                indexFileURL(item)
            }
        }

        if !entries.isEmpty {
            writeIndexToDisk()
        }
    }

    private func writeIndexToDisk() {
        ensureRootDirectory()
        var out = String()
        out.reserveCapacity(entries.count * 56 + 32)
        out.append(Self.indexHeader)
        out.append("\n")
        for (id, meta) in entries {
            out.append(id)
            out.append("\t")
            out.append(String(meta.createdAt))
            out.append("\t")
            out.append(String(meta.lastAccessedAt))
            out.append("\t")
            out.append(String(meta.size))
            out.append("\n")
        }
        let indexURL = directory.appendingPathComponent(Self.indexFileName)
        if let data = out.data(using: .utf8), (try? atomicWrite(data, to: indexURL)) != nil {
            dirtyMutations = 0
        }
    }

    private func maybeFlushIndex() {
        if dirtyMutations >= flushThreshold {
            writeIndexToDisk()
        }
    }

    // MARK: - In-Memory Accounting & Eviction

    private func allocSeq() -> UInt64 {
        let s = nextSeq
        nextSeq &+= 1
        return s
    }

    private func recordEntry(id: String, createdAt: Int64, lastAccessedAt: Int64, size: Int64) {
        if let old = entries[id] {
            totalBytes -= old.size
        }
        let seq = allocSeq()
        entries[id] = IndexEntry(createdAt: createdAt, lastAccessedAt: lastAccessedAt, size: size, seq: seq)
        totalBytes += size
        heapPush(HeapNode(lastAccessedAt: lastAccessedAt, seq: seq, id: id))
        compactHeapIfBloated()
        dirtyMutations += 1
    }

    private func removeEntryFromIndexOnly(id: String) {
        if let old = entries.removeValue(forKey: id) {
            totalBytes = max(0, totalBytes - old.size)
            dirtyMutations += 1
        }
    }

    private func removeEntryFromDiskAndIndex(id: String) {
        let fm = FileManager.default
        let sharded = shardedURL(forID: id)
        try? fm.removeItem(at: sharded)
        if hasLegacyFlatFiles {
            try? fm.removeItem(at: legacyURL(forID: id))
        }
        removeEntryFromIndexOnly(id: id)
    }

    private func evictExpiredInMemory(nowTs: Int64) {
        let ttlSecs = Int64(ttl)
        var expiredIDs: [String] = []
        for (id, meta) in entries {
            if nowTs - meta.createdAt > ttlSecs {
                expiredIDs.append(id)
            }
        }
        for id in expiredIDs {
            removeEntryFromDiskAndIndex(id: id)
        }
    }

    private func evictLRU(protecting protectedID: String?) {
        var deferred: HeapNode? = nil
        while entries.count > maxEntries || totalBytes > maxBytes {
            guard let node = heapPop() else { break }
            guard let current = entries[node.id], current.seq == node.seq else {
                // Stale heap entry from an earlier update or deletion
                continue
            }
            if node.id == protectedID && entries.count > 1 {
                deferred = node
                continue
            }
            removeEntryFromDiskAndIndex(id: node.id)
        }
        if let deferred {
            heapPush(deferred)
        }
    }

    // MARK: - Binary Min-Heap (O(log N))

    private func heapPush(_ node: HeapNode) {
        lruHeap.append(node)
        var idx = lruHeap.count - 1
        while idx > 0 {
            let parent = (idx - 1) >> 1
            if lruHeap[idx] < lruHeap[parent] {
                lruHeap.swapAt(idx, parent)
                idx = parent
            } else {
                break
            }
        }
    }

    private func heapPop() -> HeapNode? {
        guard !lruHeap.isEmpty else { return nil }
        if lruHeap.count == 1 {
            return lruHeap.removeLast()
        }
        let minNode = lruHeap[0]
        lruHeap[0] = lruHeap.removeLast()
        siftDown(0)
        return minNode
    }

    private func siftDown(_ startIndex: Int) {
        var idx = startIndex
        let count = lruHeap.count
        while true {
            let left = (idx << 1) + 1
            let right = left + 1
            var smallest = idx
            if left < count && lruHeap[left] < lruHeap[smallest] {
                smallest = left
            }
            if right < count && lruHeap[right] < lruHeap[smallest] {
                smallest = right
            }
            if smallest == idx { break }
            lruHeap.swapAt(idx, smallest)
            idx = smallest
        }
    }

    private func compactHeapIfBloated() {
        let limit = max(entries.count * 2, 128)
        guard lruHeap.count > limit else { return }
        lruHeap.removeAll(keepingCapacity: true)
        lruHeap.reserveCapacity(entries.count)
        for (id, meta) in entries {
            lruHeap.append(HeapNode(lastAccessedAt: meta.lastAccessedAt, seq: meta.seq, id: id))
        }
        // Floyd's O(N) heapify
        if lruHeap.count > 1 {
            for i in stride(from: (lruHeap.count >> 1) - 1, through: 0, by: -1) {
                siftDown(i)
            }
        }
    }

    // MARK: - Path & File I/O Helpers

    private func shardName(forID id: String) -> String {
        String(id.prefix(2))
    }

    private func isShardDirName(_ name: String) -> Bool {
        guard name.count == 2 else { return false }
        return name.unicodeScalars.allSatisfy { sc in
            (sc.value >= 48 && sc.value <= 57) || (sc.value >= 97 && sc.value <= 102)
        }
    }

    private func shardedURL(forID id: String) -> URL {
        directory
            .appendingPathComponent(shardName(forID: id), isDirectory: true)
            .appendingPathComponent("\(id).json")
    }

    private func legacyURL(forID id: String) -> URL {
        directory.appendingPathComponent("\(id).json")
    }

    private func ensureRootDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private func ensureShardDirectory(forID id: String) {
        let shard = shardName(forID: id)
        if createdShards.contains(shard) { return }
        let shardURL = directory.appendingPathComponent(shard, isDirectory: true)
        try? FileManager.default.createDirectory(at: shardURL, withIntermediateDirectories: true)
        createdShards.insert(shard)
    }

    private func atomicWrite(_ data: Data, to destination: URL) throws {
        let parent = destination.deletingLastPathComponent()
        let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            if Darwin.rename(tempURL.path, destination.path) != 0 {
                let code = errno
                try? FileManager.default.removeItem(at: tempURL)
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        }
    }
}
