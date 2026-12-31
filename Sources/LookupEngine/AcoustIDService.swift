import Foundation

public enum FpcalcStatus: Equatable, Sendable {
    case available(path: String)
    case notFound

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var path: String? {
        if case .available(let p) = self { return p }
        return nil
    }
}

public struct FingerprintOutput: Equatable, Sendable {
    public let duration: Double
    public let fingerprint: String
}

public enum AcoustIDLookupOutcome: Sendable {
    case matched([SearchCandidate])
    case fpcalcNotFound
    case missingAPIKey
    case failed(String)
}

public actor AcoustIDRateLimiter {
    public static let shared = AcoustIDRateLimiter()
    private let minInterval: TimeInterval = 0.35 // <= 3 req/sec
    private var nextAllowedDate: Date = .distantPast

    public func waitTurn() async throws {
        try Task.checkCancellation()
        let now = Date()
        let slot = max(now, nextAllowedDate)
        nextAllowedDate = slot.addingTimeInterval(minInterval)
        let waitSec = slot.timeIntervalSince(now)
        if waitSec > 0 {
            try await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
        }
        try Task.checkCancellation()
    }
}

public enum AcoustIDService {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    /// Searches standard macOS install locations and PATH for `fpcalc` (Chromaprint).
    public static func detectFpcalc(extraSearchDirs: [String] = []) -> FpcalcStatus {
        let fm = FileManager.default
        var candidates: [String] = [
            "/opt/homebrew/bin/fpcalc",
            "/usr/local/bin/fpcalc",
            "/opt/local/bin/fpcalc"
        ]
        for dir in extraSearchDirs {
            candidates.append((dir as NSString).appendingPathComponent("fpcalc"))
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let p = (String(dir) as NSString).appendingPathComponent("fpcalc")
                if !candidates.contains(p) {
                    candidates.append(p)
                }
            }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return .available(path: path)
        }
        return .notFound
    }

    /// Runs `fpcalc -json <file>`. The process is ended after `timeout` and when the task is cancelled.
    public static func computeFingerprint(
        for fileURL: URL,
        fpcalcPath: String? = nil,
        timeout: TimeInterval = 30
    ) async -> FingerprintOutput? {
        let resolvedPath: String
        if let fpcalcPath, FileManager.default.isExecutableFile(atPath: fpcalcPath) {
            resolvedPath = fpcalcPath
        } else if case .available(let detected) = detectFpcalc() {
            resolvedPath = detected
        } else {
            return nil
        }

        let run = FpcalcRun()
        let data = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: run.output(of: resolvedPath, file: fileURL.path, timeout: timeout))
                }
            }
        } onCancel: {
            run.stop()
        }
        return data.flatMap(parseFpcalcOutput)
    }

    /// One `fpcalc` process that can be stopped from another thread, even before it has started
    private final class FpcalcRun: @unchecked Sendable {
        private let lock = NSLock()
        private let process = Process()
        private var isStarted = false
        private var isStopped = false

        func output(of program: String, file: String, timeout: TimeInterval) -> Data? {
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: program)
            process.arguments = ["-json", file]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                lock.lock()
                defer { lock.unlock() }
                guard !isStopped else { return nil }
                do { try process.run() } catch { return nil }
                isStarted = true
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in self?.stop() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationReason == .exit && process.terminationStatus == 0 ? data : nil
        }

        func stop() {
            lock.lock()
            defer { lock.unlock() }
            isStopped = true
            if isStarted && process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    /// Pure parser supporting both `fpcalc -json` and plain `DURATION=... / FINGERPRINT=...` output
    public static func parseFpcalcOutput(_ data: Data) -> FingerprintOutput? {
        struct FpcalcJSON: Decodable {
            let duration: Double
            let fingerprint: String
        }
        if let decoded = try? JSONDecoder().decode(FpcalcJSON.self, from: data),
           decoded.duration > 0, !decoded.fingerprint.isEmpty {
            return FingerprintOutput(duration: decoded.duration, fingerprint: decoded.fingerprint)
        }

        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var duration: Double?
        var fp: String?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("DURATION=") {
                duration = Double(line.dropFirst("DURATION=".count).trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("FINGERPRINT=") {
                fp = String(line.dropFirst("FINGERPRINT=".count).trimmingCharacters(in: .whitespaces))
            }
        }
        if let d = duration, d > 0, let f = fp, !f.isEmpty {
            return FingerprintOutput(duration: d, fingerprint: f)
        }
        return nil
    }

    /// Runs full AcoustID fingerprint lookup for an audio file, safely returning `.fpcalcNotFound` when Chromaprint is unavailable.
    public static func lookupTrack(
        fileURL: URL,
        trackDuration: TimeInterval,
        query: ParsedTrackQuery,
        apiKey: String,
        fpcalcPath: String? = nil,
        bypassCache: Bool = false
    ) async -> AcoustIDLookupOutcome {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return .missingAPIKey }

        let resolvedPath: String
        if let fpcalcPath {
            guard FileManager.default.isExecutableFile(atPath: fpcalcPath) else {
                return .fpcalcNotFound
            }
            resolvedPath = fpcalcPath
        } else {
            switch detectFpcalc() {
            case .available(let p): resolvedPath = p
            case .notFound: return .fpcalcNotFound
            }
        }

        guard let fp = await computeFingerprint(for: fileURL, fpcalcPath: resolvedPath) else {
            return .failed("Failed to compute audio fingerprint with fpcalc")
        }

        let roundedDur = "\(Int(fp.duration.rounded()))"
        let cacheKey = LookupCache.makeKey(provider: "acoustid", kind: "lookup", parts: [roundedDur, fp.fingerprint])
        do {
            let data: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: cacheKey) {
                data = cached
            } else {
                try await AcoustIDRateLimiter.shared.waitTurn()
                var comps = URLComponents(string: "https://api.acoustid.org/v2/lookup")
                comps?.queryItems = [
                    URLQueryItem(name: "client", value: trimmedKey),
                    URLQueryItem(name: "duration", value: roundedDur),
                    URLQueryItem(name: "fingerprint", value: fp.fingerprint),
                    URLQueryItem(name: "meta", value: "recordings releasegroups releases")
                ]
                guard let url = comps?.url else { return .failed("Invalid AcoustID URL") }

                var req = URLRequest(url: url)
                req.setValue(AppUserAgent.value, forHTTPHeaderField: "User-Agent")
                let (fetched, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return .failed("AcoustID service returned an error")
                }
                if !OnlineProviders.hasAPIError(fetched),
                   let decoded = try? JSONDecoder().decode(AcoustIDResponseDTO.self, from: fetched),
                   decoded.status == "ok" {
                    await LookupCache.shared.set(key: cacheKey, payload: fetched)
                }
                data = fetched
            }

            let effectiveDuration = trackDuration > 10 ? trackDuration : fp.duration
            let candidates = parseAcoustIDResponse(data: data, trackDuration: effectiveDuration, query: query)
            return .matched(candidates)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Pure parser for AcoustID v2/lookup JSON responses (offline unit-testable)
    public static func parseAcoustIDResponse(
        data: Data,
        trackDuration: TimeInterval,
        query: ParsedTrackQuery
    ) -> [SearchCandidate] {
        guard let decoded = try? JSONDecoder().decode(AcoustIDResponseDTO.self, from: data),
              decoded.status == "ok",
              let results = decoded.results
        else {
            return []
        }

        var candidates: [SearchCandidate] = []
        var seenIDs = Set<String>()

        for res in results.sorted(by: { $0.score > $1.score }) {
            let fpScore = min(max(res.score, 0.0), 1.0)
            for rec in (res.recordings ?? []) {
                guard let title = rec.title, !title.isEmpty else { continue }
                let artist = rec.artists?.map(\.name).joined(separator: ", ") ?? ""

                // Prefer Album releasegroup over Single/Compilation
                let rgList = rec.releasegroups ?? []
                let preferredRG = rgList.first(where: { $0.type?.lowercased() == "album" && ($0.secondarytypes?.isEmpty ?? true) })
                    ?? rgList.first(where: { $0.type?.lowercased() == "album" })
                    ?? rgList.first

                let release = preferredRG?.releases?.first ?? rec.releases?.first
                let album = release?.title ?? preferredRG?.title ?? ""
                let isComp = preferredRG?.secondarytypes?.contains(where: { $0.lowercased() == "compilation" }) ?? false

                var meta = AudioMetadata()
                meta.title = title
                meta.artist = artist
                meta.album = album
                meta.albumArtist = artist
                if let y = release?.date?.year, y > 0 {
                    meta.year = "\(y)"
                }
                if let med = release?.mediums?.first {
                    if let cnt = med.track_count, cnt > 0 { meta.trackTotal = "\(cnt)" }
                    if let pos = med.tracks?.first?.position, pos > 0 { meta.trackNumber = "\(pos)" }
                    if let dPos = med.position, dPos > 1 { meta.discNumber = "\(dPos)" }
                }

                let releaseID = release?.id
                let caaURL = releaseID.flatMap { URL(string: "https://coverartarchive.org/release/\($0)/front-500") }
                let candID = "acoustid-\(rec.id)-\(releaseID ?? "none")"
                guard seenIDs.insert(candID).inserted else { continue }

                // Combine acoustic fingerprint confidence with metadata/duration agreement
                var combinedScore = fpScore * 0.85
                if let dur = rec.duration, trackDuration > 10, dur > 10 {
                    let diff = abs(trackDuration - dur)
                    if diff <= 3.0 { combinedScore += 0.12 }
                    else if diff <= 6.0 { combinedScore += 0.08 }
                    else if diff > 25.0 { combinedScore -= 0.15 }
                } else {
                    combinedScore += 0.05
                }
                if !query.albumHint.isEmpty && !album.isEmpty {
                    let sim = MetadataMatcher.stringSimilarity(query.albumHint, album)
                    if sim >= 0.80 { combinedScore += 0.06 }
                }
                if isComp { combinedScore -= 0.08 }
                combinedScore = min(max(combinedScore, 0.0), 1.0)

                candidates.append(
                    SearchCandidate(
                        id: candID,
                        source: .acoustID,
                        metadata: meta,
                        artworkURL: caaURL,
                        thumbnailURL: caaURL,
                        duration: rec.duration,
                        score: combinedScore,
                        releaseID: releaseID,
                        isCompilation: isComp
                    )
                )
            }
        }

        return candidates.sorted { $0.score > $1.score }
    }
}

private struct AcoustIDResponseDTO: Decodable {
    struct DateDTO: Decodable { let year: Int? }
    struct TrackDTO: Decodable { let position: Int? }
    struct MediumDTO: Decodable {
        let position: Int?
        let track_count: Int?
        let tracks: [TrackDTO]?
    }
    struct ReleaseDTO: Decodable {
        let id: String
        let title: String?
        let date: DateDTO?
        let mediums: [MediumDTO]?
    }
    struct ReleaseGroupDTO: Decodable {
        let id: String
        let title: String?
        let type: String?
        let secondarytypes: [String]?
        let releases: [ReleaseDTO]?
    }
    struct ArtistDTO: Decodable { let name: String }
    struct RecordingDTO: Decodable {
        let id: String
        let title: String?
        let duration: Double?
        let artists: [ArtistDTO]?
        let releasegroups: [ReleaseGroupDTO]?
        let releases: [ReleaseDTO]?
    }
    struct ResultDTO: Decodable {
        let id: String
        let score: Double
        let recordings: [RecordingDTO]?
    }

    let status: String
    let results: [ResultDTO]?
}
