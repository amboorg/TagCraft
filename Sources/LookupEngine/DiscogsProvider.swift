import Foundation

public struct DiscogsRateLimitDecision: Equatable, Sendable {
    public let remaining: Int?
    public let retryAfterSeconds: Double?
    public let shouldRetry: Bool
    public let suggestedDelaySeconds: Double
}

public enum DiscogsError: Error, LocalizedError, Equatable, Sendable {
    case missingToken
    case unauthorized
    case rateLimited(retryAfter: Double?)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken: return "Discogs token is empty"
        case .unauthorized: return "Invalid Discogs Personal Access Token"
        case .rateLimited: return "Discogs rate limit reached — try again shortly"
        case .network(let msg): return msg
        }
    }
}

/// Rate limiter enforcing <= 55 req/min (~1.1s pacing), respecting X-Discogs-Ratelimit-Remaining and 429 Retry-After.
public actor DiscogsRateLimiter {
    public static let shared = DiscogsRateLimiter()

    private let minInterval: TimeInterval = 60.0 / 55.0 // <= 55 req/min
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

    public func recordResponse(statusCode: Int, headers: [AnyHashable: Any]) -> DiscogsRateLimitDecision {
        let decision = Self.evaluateHeaders(statusCode: statusCode, headers: headers)
        if decision.suggestedDelaySeconds > 0 {
            let candidateNext = Date().addingTimeInterval(decision.suggestedDelaySeconds)
            if candidateNext > nextAllowedDate {
                nextAllowedDate = candidateNext
            }
        }
        return decision
    }

    /// Pure header evaluator for unit testing and rate-limit enforcement
    public static func evaluateHeaders(statusCode: Int, headers: [AnyHashable: Any]) -> DiscogsRateLimitDecision {
        func headerValue(_ target: String) -> String? {
            let lowerTarget = target.lowercased()
            for (k, v) in headers {
                if String(describing: k).lowercased() == lowerTarget {
                    return String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        let remaining = headerValue("X-Discogs-Ratelimit-Remaining").flatMap(Int.init)
        let retryAfter = headerValue("Retry-After").flatMap(Double.init)

        if statusCode == 429 {
            let delay = min(max(retryAfter ?? 5.0, 1.0), 30.0)
            return DiscogsRateLimitDecision(
                remaining: remaining ?? 0,
                retryAfterSeconds: retryAfter,
                shouldRetry: true,
                suggestedDelaySeconds: delay
            )
        }

        if let rem = remaining {
            if rem <= 1 {
                return DiscogsRateLimitDecision(remaining: rem, retryAfterSeconds: nil, shouldRetry: false, suggestedDelaySeconds: 6.0)
            } else if rem <= 5 {
                return DiscogsRateLimitDecision(remaining: rem, retryAfterSeconds: nil, shouldRetry: false, suggestedDelaySeconds: 2.2)
            }
        }

        return DiscogsRateLimitDecision(remaining: remaining, retryAfterSeconds: retryAfter, shouldRetry: false, suggestedDelaySeconds: 0)
    }
}

public enum DiscogsProvider {
    public static let userAgent = "TagCraft/1.1.0 (+https://github.com/amboorg/TagCraft)"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    private static func authorizedRequest(url: URL, token: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("Discogs token=\(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    private static func fetchWithRateLimit(url: URL, token: String, maxRetries: Int = 2) async throws -> (Data, HTTPURLResponse)? {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else { return nil }

        for attempt in 0...maxRetries {
            try await DiscogsRateLimiter.shared.waitTurn()
            let req = authorizedRequest(url: url, token: cleanToken)
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }

            let decision = await DiscogsRateLimiter.shared.recordResponse(
                statusCode: http.statusCode,
                headers: http.allHeaderFields
            )

            if (200...299).contains(http.statusCode) {
                return (data, http)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw DiscogsError.unauthorized
            }
            if decision.shouldRetry && attempt < maxRetries {
                let waitSec = min(max(decision.suggestedDelaySeconds, 1.0), 12.0)
                try await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                continue
            }
            if http.statusCode == 429 {
                throw DiscogsError.rateLimited(retryAfter: decision.retryAfterSeconds)
            }
            return nil
        }
        return nil
    }

    /// Validates a Discogs Personal Access Token against /oauth/identity
    public static func testToken(_ token: String) async -> Result<String, DiscogsError> {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.missingToken) }
        guard let url = URL(string: "https://api.discogs.com/oauth/identity") else {
            return .failure(.network("Invalid URL"))
        }
        do {
            guard let (data, _) = try await fetchWithRateLimit(url: url, token: trimmed, maxRetries: 1) else {
                return .failure(.network("Unexpected response from Discogs"))
            }
            struct Identity: Decodable { let username: String? }
            let identity = try JSONDecoder().decode(Identity.self, from: data)
            return .success(identity.username ?? "Discogs user")
        } catch let err as DiscogsError {
            return .failure(err)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    /// Searches Discogs for album releases and fetches up to 2 full release tracklists
    public static func searchReleases(
        artist: String,
        album: String,
        token: String,
        maxDetails: Int = 2,
        bypassCache: Bool = false
    ) async -> [AlbumRelease] {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return [] }
        let searchTerm = [artist, album].filter { !$0.isEmpty }.joined(separator: " ")
        guard !searchTerm.isEmpty else { return [] }

        let cacheKey = LookupCache.makeKey(provider: "discogs", kind: "release-search", parts: [artist, album])
        do {
            let data: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: cacheKey) {
                data = cached
            } else {
                var comps = URLComponents(string: "https://api.discogs.com/database/search")
                var items = [
                    URLQueryItem(name: "type", value: "release"),
                    URLQueryItem(name: "per_page", value: "6")
                ]
                if !artist.isEmpty && !album.isEmpty {
                    items.append(URLQueryItem(name: "artist", value: artist))
                    items.append(URLQueryItem(name: "release_title", value: album))
                } else {
                    items.append(URLQueryItem(name: "q", value: searchTerm))
                }
                comps?.queryItems = items
                guard let url = comps?.url,
                      let (fetched, http) = try await fetchWithRateLimit(url: url, token: trimmedToken),
                      (200...299).contains(http.statusCode)
                else { return [] }
                if !OnlineProviders.hasAPIError(fetched), !parseSearchReleaseIDs(data: fetched).isEmpty {
                    await LookupCache.shared.set(key: cacheKey, payload: fetched)
                }
                data = fetched
            }

            let releaseIDs = parseSearchReleaseIDs(data: data)
            var releases: [AlbumRelease] = []
            for id in releaseIDs.prefix(maxDetails) {
                guard !Task.isCancelled else { break }
                if let detail = await fetchRelease(id: id, token: trimmedToken, bypassCache: bypassCache) {
                    releases.append(detail)
                }
            }
            return releases
        } catch {
            return []
        }
    }

    /// Searches Discogs for a single track via release search + top release detail match
    public static func searchTrack(
        query: ParsedTrackQuery,
        trackDuration: TimeInterval,
        token: String,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return [] }

        let cacheKey = LookupCache.makeKey(provider: "discogs", kind: "track-search", parts: [query.artist, query.title, query.albumHint])
        do {
            let data: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: cacheKey) {
                data = cached
            } else {
                var comps = URLComponents(string: "https://api.discogs.com/database/search")
                var items = [
                    URLQueryItem(name: "type", value: "release"),
                    URLQueryItem(name: "per_page", value: "5")
                ]
                if !query.artist.isEmpty { items.append(URLQueryItem(name: "artist", value: query.artist)) }
                if !query.title.isEmpty { items.append(URLQueryItem(name: "track", value: query.title)) }
                if !query.albumHint.isEmpty { items.append(URLQueryItem(name: "release_title", value: query.albumHint)) }
                if query.artist.isEmpty && query.title.isEmpty {
                    items.append(URLQueryItem(name: "q", value: query.searchQuery))
                }
                comps?.queryItems = items
                guard let url = comps?.url,
                      let (fetched, http) = try await fetchWithRateLimit(url: url, token: trimmedToken),
                      (200...299).contains(http.statusCode)
                else { return [] }
                if !OnlineProviders.hasAPIError(fetched), !parseSearchReleaseIDs(data: fetched).isEmpty {
                    await LookupCache.shared.set(key: cacheKey, payload: fetched)
                }
                data = fetched
            }

            let releaseIDs = parseSearchReleaseIDs(data: data)
            var candidates: [SearchCandidate] = []
            for id in releaseIDs.prefix(2) {
                guard !Task.isCancelled else { break }
                if let release = await fetchRelease(id: id, token: trimmedToken, bypassCache: bypassCache) {
                    candidates.append(contentsOf: candidatesFromRelease(release, query: query, trackDuration: trackDuration))
                }
            }
            return candidates
        } catch {
            return []
        }
    }

    public static func fetchRelease(id: Int, token: String, bypassCache: Bool = false) async -> AlbumRelease? {
        let cacheKey = LookupCache.makeKey(provider: "discogs", kind: "release-detail", parts: ["\(id)"])
        if !bypassCache, let cached = await LookupCache.shared.get(key: cacheKey) {
            return parseReleaseDetail(data: cached)
        }
        guard let url = URL(string: "https://api.discogs.com/releases/\(id)") else { return nil }
        do {
            guard let (data, http) = try await fetchWithRateLimit(url: url, token: token),
                  (200...299).contains(http.statusCode),
                  !OnlineProviders.hasAPIError(data),
                  let parsed = parseReleaseDetail(data: data)
            else { return nil }
            await LookupCache.shared.set(key: cacheKey, payload: data)
            return parsed
        } catch {
            return nil
        }
    }

    // MARK: - Pure Parsers (Offline Unit-Testable)

    public static func parseSearchReleaseIDs(data: Data) -> [Int] {
        struct SearchResp: Decodable {
            struct Item: Decodable { let id: Int }
            let results: [Item]?
        }
        guard let decoded = try? JSONDecoder().decode(SearchResp.self, from: data) else { return [] }
        return (decoded.results ?? []).map(\.id)
    }

    public static func parseReleaseDetail(data: Data) -> AlbumRelease? {
        guard let decoded = try? JSONDecoder().decode(DiscogsReleaseDTO.self, from: data) else { return nil }
        let title = decoded.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        let releaseArtist = cleanDiscogsArtist(
            decoded.artists_sort
                ?? decoded.artists?.map(\.name).joined(separator: ", ")
                ?? ""
        )
        let isComp = releaseArtist.lowercased().contains("various")
            || (decoded.formats?.contains(where: { f in
                f.descriptions?.contains(where: { $0.lowercased().contains("compilation") }) ?? false
            }) ?? false)

        let firstLabel = decoded.labels?.first
        let labelName = firstLabel.map { cleanDiscogsArtist($0.name) } ?? ""
        let rawCatno = firstLabel?.catno?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let catalogNumber = (rawCatno.lowercased() == "none" || rawCatno == "-") ? "" : rawCatno

        let genreParts = (decoded.genres ?? []) + (decoded.styles ?? [])
        var uniqueGenres: [String] = []
        for g in genreParts where !g.isEmpty && !uniqueGenres.contains(g) {
            uniqueGenres.append(g)
            if uniqueGenres.count >= 2 { break }
        }
        let genre = uniqueGenres.joined(separator: ", ")

        let yearStr: String = {
            if let y = decoded.year, y > 0 { return "\(y)" }
            if let rel = decoded.released { return ID3Codec.extractYear(rel) }
            return ""
        }()

        let primaryImage = decoded.images?.first(where: { $0.type == "primary" }) ?? decoded.images?.first
        let artURL = primaryImage?.uri.flatMap(URL.init(string:))
        let thumbURL = (primaryImage?.uri150 ?? primaryImage?.uri).flatMap(URL.init(string:))

        var tracks: [AlbumReleaseTrack] = []
        var autoNumber = 0
        var headingDisc = 1
        var perHeadingTrack = 0
        for item in (decoded.tracklist ?? []) {
            if let t = item.type_, t.lowercased() == "heading" {
                if let parsedHeadingDisc = FilenameParser.parseDiscNumberFromText(item.title) {
                    headingDisc = parsedHeadingDisc
                    perHeadingTrack = 0
                }
                continue
            }
            if let t = item.type_, t.lowercased() != "track" && !t.isEmpty {
                continue
            }
            let trackTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trackTitle.isEmpty else { continue }
            autoNumber += 1
            perHeadingTrack += 1

            let (parsedDisc, trackNum) = parseDiscogsPosition(
                item.position ?? "",
                fallbackIndex: headingDisc > 1 ? perHeadingTrack : autoNumber,
                defaultDisc: headingDisc
            )
            let discNum = parsedDisc
            let trackArtist: String
            if let tArtists = item.artists, !tArtists.isEmpty {
                trackArtist = cleanDiscogsArtist(tArtists.map(\.name).joined(separator: ", "))
            } else {
                trackArtist = releaseArtist
            }
            let dur = parseDuration(item.duration ?? "")

            tracks.append(
                AlbumReleaseTrack(
                    trackNumber: trackNum,
                    discNumber: discNum,
                    title: trackTitle,
                    artist: trackArtist,
                    duration: dur
                )
            )
        }

        return AlbumRelease(
            id: "discogs-\(decoded.id)",
            source: .discogs,
            title: title,
            artist: releaseArtist,
            year: yearStr,
            genre: genre,
            label: labelName,
            catalogNumber: catalogNumber,
            artworkURL: artURL,
            thumbnailURL: thumbURL,
            tracks: tracks,
            isCompilation: isComp
        )
    }

    public static func candidatesFromRelease(
        _ release: AlbumRelease,
        query: ParsedTrackQuery,
        trackDuration: TimeInterval
    ) -> [SearchCandidate] {
        let totalTracks = release.tracks.count
        return release.tracks.map { trk in
            var meta = AudioMetadata()
            meta.title = trk.title
            meta.artist = trk.artist.isEmpty ? release.artist : trk.artist
            meta.album = release.title
            meta.albumArtist = release.artist
            meta.year = release.year
            meta.genre = release.genre
            meta.label = release.label
            meta.catalogNumber = release.catalogNumber
            meta.trackNumber = "\(trk.trackNumber)"
            if totalTracks > 0 { meta.trackTotal = "\(totalTracks)" }
            if trk.discNumber > 1 { meta.discNumber = "\(trk.discNumber)" }

            let base = SearchCandidate(
                id: "\(release.id)-t\(trk.discNumber)-\(trk.trackNumber)",
                source: .discogs,
                metadata: meta,
                artworkURL: release.artworkURL,
                thumbnailURL: release.thumbnailURL,
                duration: trk.duration,
                score: 0,
                releaseID: release.id,
                isCompilation: release.isCompilation
            )
            let computed = MetadataMatcher.score(candidate: base, query: query, trackDuration: trackDuration)
            return SearchCandidate(
                id: base.id,
                source: base.source,
                metadata: base.metadata,
                artworkURL: base.artworkURL,
                thumbnailURL: base.thumbnailURL,
                duration: base.duration,
                score: computed,
                releaseID: base.releaseID,
                isCompilation: base.isCompilation
            )
        }
    }

    /// Cleans Discogs disambiguation numbers such as "Daft Punk (2)" -> "Daft Punk"
    public static func cleanDiscogsArtist(_ name: String) -> String {
        name.replacingOccurrences(of: #"\s*\(\d+\)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses "MM:SS" or "HH:MM:SS" into seconds
    public static func parseDuration(_ str: String) -> TimeInterval? {
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 {
            return parts[0] * 60 + parts[1]
        } else if parts.count == 3 {
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        }
        return nil
    }

    /// Parses Discogs track positions like "1", "2-03", "CD2-03", "A1", "B2" into (disc, track)
    public static func parseDiscogsPosition(_ pos: String, fallbackIndex: Int, defaultDisc: Int = 1) -> (Int, Int) {
        let trimmed = pos.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (max(1, defaultDisc), fallbackIndex) }

        // "2-03", "1.04", "CD2-03", "D1-02"
        if let regex = try? NSRegularExpression(pattern: #"^(?:(?:cd|disc|disk|d)\s*)?(\d{1,2})[\-\.](\d{1,3})$"#, options: [.caseInsensitive]) {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let m = regex.firstMatch(in: trimmed, options: [], range: range),
               let r1 = Range(m.range(at: 1), in: trimmed),
               let r2 = Range(m.range(at: 2), in: trimmed),
               let d = Int(trimmed[r1]), let t = Int(trimmed[r2]) {
                return (max(1, d), max(1, t))
            }
        }
        // Simple numeric "1", "05"
        if let n = Int(trimmed), n > 0 {
            return (max(1, defaultDisc), n)
        }
        // Vinyl side positions like "A1", "B2" -> keep sequential fallbackIndex so track numbers stay 1..N
        return (max(1, defaultDisc), fallbackIndex)
    }
}

private struct DiscogsReleaseDTO: Decodable {
    struct Artist: Decodable { let name: String }
    struct Label: Decodable { let name: String; let catno: String? }
    struct Image: Decodable { let type: String?; let uri: String?; let uri150: String? }
    struct Format: Decodable { let name: String?; let descriptions: [String]? }
    struct Track: Decodable {
        let position: String?
        let type_: String?
        let title: String
        let duration: String?
        let artists: [Artist]?
    }

    let id: Int
    let title: String
    let artists: [Artist]?
    let artists_sort: String?
    let year: Int?
    let released: String?
    let labels: [Label]?
    let genres: [String]?
    let styles: [String]?
    let formats: [Format]?
    let images: [Image]?
    let tracklist: [Track]?
}
