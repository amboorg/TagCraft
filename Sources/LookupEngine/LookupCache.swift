import CryptoKit
import Foundation

public struct LookupCacheStats: Equatable, Sendable {
    public let entryCount: Int
    public let totalBytes: Int64

    public init(entryCount: Int, totalBytes: Int64) {
        self.entryCount = entryCount
        self.totalBytes = totalBytes
    }
}

/// Lightweight zero-dependency disk cache for provider search/release/AcoustID JSON responses.
/// Uses atomic temp-file writes, TTL expiration, and LRU eviction.
public actor LookupCache {
    public static let shared = LookupCache()

    public static let defaultTTL: TimeInterval = 14 * 24 * 3600 // 14 days
    public static let defaultMaxEntries: Int = 500
    public static let defaultMaxBytes: Int64 = 50 * 1024 * 1024 // 50 MB

    private struct CacheEnvelope: Codable {
        let key: String
        let createdAt: TimeInterval
        var lastAccessedAt: TimeInterval
        let payload: Data
    }

    private let directory: URL
    private let ttl: TimeInterval
    private let maxEntries: Int
    private let maxBytes: Int64
    private var writesSincePrune: Int = 0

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
    }

    /// Normalizes provider + kind + query parts into a stable canonical key.
    public static func makeKey(provider: String, kind: String, parts: [String]) -> String {
        let normProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normKind = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normParts = parts.map { part -> String in
            part.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        return ([normProvider, normKind] + normParts).joined(separator: "|")
    }

    /// Hashes a canonical key into a filesystem-safe filename.
    public static func fileName(forKey key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(hex).json"
    }

    /// Returns cached payload if present and within TTL, updating LRU access timestamp.
    public func get(key: String, now: Date = Date()) -> Data? {
        let url = fileURL(forKey: key)
        guard let raw = try? Data(contentsOf: url),
              var envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: raw)
        else {
            return nil
        }

        let nowTs = now.timeIntervalSince1970
        if nowTs - envelope.createdAt > ttl {
            try? FileManager.default.removeItem(at: url)
            return nil
        }

        // Update access time if older than 60s to avoid excessive disk writes on rapid reads
        if nowTs - envelope.lastAccessedAt > 60 {
            envelope.lastAccessedAt = nowTs
            if let encoded = try? JSONEncoder().encode(envelope) {
                try? atomicWrite(encoded, to: url)
            }
        }

        return envelope.payload
    }

    /// Atomically stores payload under `key` and enforces TTL + LRU limits.
    public func set(key: String, payload: Data, now: Date = Date()) {
        guard !key.isEmpty else { return }
        ensureDirectory()

        let nowTs = now.timeIntervalSince1970
        let envelope = CacheEnvelope(
            key: key,
            createdAt: nowTs,
            lastAccessedAt: nowTs,
            payload: payload
        )
        guard let encoded = try? JSONEncoder().encode(envelope) else { return }
        let url = fileURL(forKey: key)
        try? atomicWrite(encoded, to: url)

        writesSincePrune += 1
        if writesSincePrune >= 16 || maxEntries <= 32 {
            writesSincePrune = 0
            prune(now: now)
        }
    }

    /// Removes expired entries and evicts least-recently-used entries beyond `maxEntries` / `maxBytes`.
    public func prune(now: Date = Date()) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let nowTs = now.timeIntervalSince1970
        struct EntryMeta {
            let url: URL
            let lastAccessedAt: TimeInterval
            let size: Int64
        }

        var valid: [EntryMeta] = []
        for file in files where file.pathExtension == "json" {
            let attrs = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let fileSize = Int64(attrs?.fileSize ?? 0)

            guard let raw = try? Data(contentsOf: file),
                  let env = try? JSONDecoder().decode(CacheEnvelope.self, from: raw)
            else {
                try? fm.removeItem(at: file)
                continue
            }

            if nowTs - env.createdAt > ttl {
                try? fm.removeItem(at: file)
                continue
            }

            valid.append(EntryMeta(url: file, lastAccessedAt: env.lastAccessedAt, size: fileSize))
        }

        var totalBytes = valid.reduce(Int64(0)) { $0 + $1.size }
        if valid.count <= maxEntries && totalBytes <= maxBytes {
            return
        }

        // Oldest lastAccessedAt first -> evict until within both limits
        valid.sort { $0.lastAccessedAt < $1.lastAccessedAt }
        var remainingCount = valid.count
        for item in valid {
            if remainingCount <= maxEntries && totalBytes <= maxBytes {
                break
            }
            try? fm.removeItem(at: item.url)
            remainingCount -= 1
            totalBytes -= item.size
        }
    }

    /// Clears all cached files and returns how many entries were removed.
    @discardableResult
    public func clear() -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for file in files where file.pathExtension == "json" || file.pathExtension == "tmp" {
            if (try? fm.removeItem(at: file)) != nil {
                if file.pathExtension == "json" { removed += 1 }
            }
        }
        writesSincePrune = 0
        return removed
    }

    /// Returns current number of cached entries and total bytes on disk.
    public func stats() -> LookupCacheStats {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return LookupCacheStats(entryCount: 0, totalBytes: 0)
        }
        var count = 0
        var bytes: Int64 = 0
        for file in files where file.pathExtension == "json" {
            count += 1
            if let sz = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                bytes += Int64(sz)
            }
        }
        return LookupCacheStats(entryCount: count, totalBytes: bytes)
    }

    // MARK: - Helpers

    private func fileURL(forKey key: String) -> URL {
        directory.appendingPathComponent(Self.fileName(forKey: key))
    }

    private func ensureDirectory() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private func atomicWrite(_ data: Data, to destination: URL) throws {
        let fm = FileManager.default
        let tempURL = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try data.write(to: tempURL, options: .withoutOverwriting)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: destination)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }
}
