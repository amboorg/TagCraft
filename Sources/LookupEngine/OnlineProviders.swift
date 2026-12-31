import Foundation

/// MusicBrainz and Discogs ask for a real name, version and address
public enum AppUserAgent {
    private static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"

    public static let value = "TagCraft/\(version) (+https://github.com/amboorg/TagCraft)"
    /// LRCLIB asks for "name version (homepage)"
    public static let lrclib = "TagCraft/\(version) (https://github.com/amboorg/TagCraft)"
    /// Sent to Karalyr in `X-Karalyr-Client`
    public static let karalyrClient = "TagCraft/\(version)"
    /// Bandcamp pages are asked for like a browser does
    public static let web = "Mozilla/5.0 (compatible; TagCraft/\(version); +https://github.com/amboorg/TagCraft)"
}

public actor ArtworkImageCache {
    public static let shared = ArtworkImageCache()

    private final class ArtworkBox: NSObject {
        let value: ArtworkData
        init(_ value: ArtworkData) { self.value = value }
    }

    private let cache: NSCache<NSURL, ArtworkBox> = {
        let c = NSCache<NSURL, ArtworkBox>()
        c.countLimit = 400
        c.totalCostLimit = 200 * 1024 * 1024
        return c
    }()
    private var inFlight: [URL: Task<ArtworkData?, Never>] = [:]
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 12
        self.session = URLSession(configuration: config)
    }

    public func fetchArtwork(from url: URL) async -> ArtworkData? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached.value
        }
        if let existing = inFlight[url] {
            return await existing.value
        }

        let task = Task<ArtworkData?, Never> {
            var req = URLRequest(url: url)
            req.setValue(AppUserAgent.value, forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count > 512
            else {
                return nil
            }
            return ArtworkData(data: data).normalizedForEmbedding(maxDimension: 1200)
        }

        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if let result {
            cache.setObject(ArtworkBox(result), forKey: url as NSURL, cost: result.data.count)
        }
        return result
    }

    public func clear() {
        cache.removeAllObjects()
    }
}

public actor MusicBrainzRateLimiter {
    public static let shared = MusicBrainzRateLimiter()
    private let minInterval: TimeInterval = 1.05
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

public enum OnlineProviders {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        config.httpMaximumConnectionsPerHost = 12
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    public static func fetchDataWithRetry(for request: URLRequest, maxRetries: Int = 2) async throws -> (Data, HTTPURLResponse)? {
        for attempt in 0...maxRetries {
            try Task.checkCancellation()
            let (data, resp) = try await session.data(for: request)
            guard let http = resp as? HTTPURLResponse else { return nil }
            if (200...299).contains(http.statusCode) {
                return (data, http)
            }
            let shouldRetry = (http.statusCode == 429 || (500...599).contains(http.statusCode))
            if shouldRetry && attempt < maxRetries {
                let retryAfterSec = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                let delaySec = retryAfterSec ?? pow(2.0, Double(attempt)) * 0.6
                let waitNs = UInt64(min(max(delaySec, 0.25), 5.0) * 1_000_000_000)
                try await Task.sleep(nanoseconds: waitNs)
                continue
            }
            return nil
        }
        return nil
    }

    /// Returns true if the payload is not a JSON object or carries a top-level `"error"` field
    /// (e.g. Deezer quota errors returned as HTTP 200) or `"status": "error"` (AcoustID).
    public static func hasAPIError(_ data: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return true
        }
        if let err = obj["error"], !(err is NSNull) {
            return true
        }
        if let status = obj["status"] as? String, status.lowercased() == "error" {
            return true
        }
        return false
    }

    /// Fetches and decodes JSON, writing to `cache` only after HTTP 2xx, no API error field, and successful decoding.
    public static func fetchCachedJSON<T>(
        key: String,
        bypassCache: Bool = false,
        cache: LookupCache = .shared,
        decode: (Data) throws -> T,
        fetch: () async throws -> (Data, Int)?
    ) async -> T? {
        if !bypassCache,
           let cached = await cache.get(key: key),
           !hasAPIError(cached),
           let decoded = try? decode(cached) {
            return decoded
        }
        guard let (data, statusCode) = try? await fetch(),
              (200...299).contains(statusCode),
              !hasAPIError(data),
              let decoded = try? decode(data)
        else {
            return nil
        }
        await cache.set(key: key, payload: data)
        return decoded
    }

    // MARK: - 1. iTunes Search API (Fast, HD Artwork, Global + CIS Catalog)

    public static func searchITunes(
        query: ParsedTrackQuery,
        trackDuration: TimeInterval,
        limit: Int = 10,
        includeAlbumInTerm: Bool = false,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        let term = includeAlbumInTerm ? query.searchQueryWithAlbum : query.searchQuery
        guard !term.isEmpty else { return [] }

        let country = query.containsCyrillic ? "RU" : "US"
        var candidates = await fetchITunesTracks(term: term, country: country, limit: limit, query: query, duration: trackDuration, bypassCache: bypassCache)

        // If RU returned nothing, retry US storefront (some international tracks or storefronts vary)
        if candidates.isEmpty && country == "RU" {
            candidates = await fetchITunesTracks(term: term, country: "US", limit: limit, query: query, duration: trackDuration, bypassCache: bypassCache)
        }

        return candidates
    }

    private static func fetchITunesTracks(
        term: String,
        country: String,
        limit: Int,
        query: ParsedTrackQuery,
        duration: TimeInterval,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        guard let url = comps?.url else { return [] }

        let cacheKey = LookupCache.makeKey(provider: "itunes", kind: "song-search", parts: [country, term, "\(limit)"])
        guard let decoded: ITunesSearchResponse = await fetchCachedJSON(
            key: cacheKey,
            bypassCache: bypassCache,
            decode: { try JSONDecoder().decode(ITunesSearchResponse.self, from: $0) },
            fetch: {
                guard let (fetched, http) = try await fetchDataWithRetry(for: URLRequest(url: url)) else { return nil }
                return (fetched, http.statusCode)
            }
        ) else {
            return []
        }

        return decoded.results.compactMap { item -> SearchCandidate? in
                guard let title = item.trackName, !title.isEmpty else { return nil }
                var meta = AudioMetadata()
                meta.title = title
                meta.artist = item.artistName ?? ""
                meta.album = item.collectionName ?? ""
                meta.albumArtist = item.collectionArtistName ?? item.artistName ?? ""
                meta.genre = item.primaryGenreName ?? ""
                if let release = item.releaseDate {
                    meta.year = ID3Codec.extractYear(release)
                }
                if let trk = item.trackNumber, trk > 0 { meta.trackNumber = "\(trk)" }
                if let tot = item.trackCount, tot > 0 { meta.trackTotal = "\(tot)" }
                if let dsk = item.discNumber, dsk > 0 { meta.discNumber = "\(dsk)" }
                if let dtot = item.discCount, dtot > 0 { meta.discTotal = "\(dtot)" }

                let thumbURL = item.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "300x300bb")) }
                let hdURL = item.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) }
                let dur = item.trackTimeMillis.map { Double($0) / 1000.0 }
                let isComp = (item.collectionName?.lowercased().contains("various") ?? false) ||
                             (item.collectionArtistName?.lowercased().contains("various") ?? false)

                var cand = SearchCandidate(
                    id: "itunes-\(item.trackId ?? Int.random(in: 1...9999999))",
                    source: .itunes,
                    metadata: meta,
                    artworkURL: hdURL,
                    thumbnailURL: thumbURL,
                    duration: dur,
                    score: 0,
                    releaseID: item.collectionId.map { "\($0)" },
                    isCompilation: isComp
                )
                let computedScore = MetadataMatcher.score(candidate: cand, query: query, trackDuration: duration)
                cand = SearchCandidate(
                    id: cand.id,
                    source: cand.source,
                    metadata: cand.metadata,
                    artworkURL: cand.artworkURL,
                    thumbnailURL: cand.thumbnailURL,
                    duration: cand.duration,
                    score: computedScore,
                    releaseID: cand.releaseID,
                    isCompilation: cand.isCompilation
                )
                return cand
            }
    }

    // MARK: - 2. Deezer Public API (Fast, HD Artwork, Exact Duration, Electronic/CIS/Global)

    public static func searchDeezer(
        query: ParsedTrackQuery,
        trackDuration: TimeInterval,
        limit: Int = 10,
        includeAlbumInTerm: Bool = false,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        var qString: String
        if includeAlbumInTerm && !query.artist.isEmpty && !query.title.isEmpty && !query.albumHint.isEmpty {
            qString = "artist:\"\(query.artist)\" track:\"\(query.title)\" album:\"\(query.albumHint)\""
        } else if !query.artist.isEmpty && !query.title.isEmpty {
            qString = "artist:\"\(query.artist)\" track:\"\(query.title)\""
        } else {
            qString = includeAlbumInTerm ? query.searchQueryWithAlbum : query.searchQuery
        }
        guard !qString.isEmpty else { return [] }

        var results = await fetchDeezerTracks(q: qString, limit: limit, query: query, duration: trackDuration, bypassCache: bypassCache)
        if results.isEmpty && !query.artist.isEmpty {
            // Broad free-text fallback
            let broad = includeAlbumInTerm ? query.searchQueryWithAlbum : query.searchQuery
            results = await fetchDeezerTracks(q: broad, limit: limit, query: query, duration: trackDuration, bypassCache: bypassCache)
        }
        return results
    }

    private static func fetchDeezerTracks(
        q: String,
        limit: Int,
        query: ParsedTrackQuery,
        duration: TimeInterval,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        var comps = URLComponents(string: "https://api.deezer.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        guard let url = comps?.url else { return [] }

        let cacheKey = LookupCache.makeKey(provider: "deezer", kind: "track-search", parts: [q, "\(limit)"])
        guard let decoded: DeezerSearchResponse = await fetchCachedJSON(
            key: cacheKey,
            bypassCache: bypassCache,
            decode: { try JSONDecoder().decode(DeezerSearchResponse.self, from: $0) },
            fetch: {
                guard let (fetched, http) = try await fetchDataWithRetry(for: URLRequest(url: url)) else { return nil }
                return (fetched, http.statusCode)
            }
        ) else {
            return []
        }

        return decoded.data.compactMap { item -> SearchCandidate? in
                guard !item.title.isEmpty else { return nil }
                var meta = AudioMetadata()
                meta.title = item.title
                meta.artist = item.artist?.name ?? ""
                meta.album = item.album?.title ?? ""
                meta.albumArtist = item.artist?.name ?? ""
                if let pos = item.track_position, pos > 0 { meta.trackNumber = "\(pos)" }
                if let dsk = item.disk_number, dsk > 0 { meta.discNumber = "\(dsk)" }
                if let bpm = item.bpm, bpm > 0 { meta.bpm = "\(Int(bpm.rounded()))" }
                if let isrc = item.isrc, !isrc.isEmpty { meta.isrc = isrc }

                let hdURL = (item.album?.cover_xl ?? item.album?.cover_big ?? item.album?.cover_medium).flatMap { URL(string: $0) }
                let thumbURL = (item.album?.cover_medium ?? item.album?.cover_big).flatMap { URL(string: $0) }
                let dur = item.duration.map { Double($0) }
                let isComp = item.album?.title.lowercased().contains("various") ?? false

                let baseCand = SearchCandidate(
                    id: "deezer-\(item.id)",
                    source: .deezer,
                    metadata: meta,
                    artworkURL: hdURL,
                    thumbnailURL: thumbURL,
                    duration: dur,
                    score: 0,
                    releaseID: item.album.map { "\($0.id)" },
                    isCompilation: isComp
                )
                let computedScore = MetadataMatcher.score(candidate: baseCand, query: query, trackDuration: duration)
                return SearchCandidate(
                    id: baseCand.id,
                    source: baseCand.source,
                    metadata: baseCand.metadata,
                    artworkURL: baseCand.artworkURL,
                    thumbnailURL: baseCand.thumbnailURL,
                    duration: baseCand.duration,
                    score: computedScore,
                    releaseID: baseCand.releaseID,
                    isCompilation: baseCand.isCompilation
                )
            }
    }

    /// Enriches a winning Deezer candidate with Album Release Date, Genre, Track Total & BPM
    public static func enrichDeezerTrack(trackID: String, albumID: String?, bypassCache: Bool = false) async -> (year: String?, genre: String?, trackTotal: String?, bpm: String?, trackPos: String?) {
        var year: String?
        var genre: String?
        var trackTotal: String?
        var bpm: String?
        var trackPos: String?

        let numID = trackID.replacingOccurrences(of: "deezer-", with: "")
        if let encodedID = numID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "https://api.deezer.com/track/\(encodedID)") {
            let trackKey = LookupCache.makeKey(provider: "deezer", kind: "track-detail", parts: [numID])
            if let detail: DeezerTrackDetail = await fetchCachedJSON(
                key: trackKey,
                bypassCache: bypassCache,
                decode: { try JSONDecoder().decode(DeezerTrackDetail.self, from: $0) },
                fetch: {
                    guard let (fetched, http) = try await fetchDataWithRetry(for: URLRequest(url: url)) else { return nil }
                    return (fetched, http.statusCode)
                }
            ) {
                if let r = detail.release_date { year = ID3Codec.extractYear(r) }
                if let b = detail.bpm, b > 0 { bpm = "\(Int(b.rounded()))" }
                if let p = detail.track_position, p > 0 { trackPos = "\(p)" }
            }
        }

        if let albumID, let url = URL(string: "https://api.deezer.com/album/\(albumID)") {
            let albumKey = LookupCache.makeKey(provider: "deezer", kind: "album-detail", parts: [albumID])
            if let album: DeezerAlbumDetail = await fetchCachedJSON(
                key: albumKey,
                bypassCache: bypassCache,
                decode: { try JSONDecoder().decode(DeezerAlbumDetail.self, from: $0) },
                fetch: {
                    guard let (fetched, http) = try await fetchDataWithRetry(for: URLRequest(url: url)) else { return nil }
                    return (fetched, http.statusCode)
                }
            ) {
                if year == nil, let r = album.release_date { year = ID3Codec.extractYear(r) }
                if let nb = album.nb_tracks, nb > 0 { trackTotal = "\(nb)" }
                if let firstGenre = album.genres?.data.first?.name, !firstGenre.isEmpty {
                    genre = firstGenre
                }
            }
        }

        return (year, genre, trackTotal, bpm, trackPos)
    }

    // MARK: - 3. MusicBrainz + Cover Art Archive (Rate-Limited Deep Fallback)

    public static func searchMusicBrainz(
        query: ParsedTrackQuery,
        trackDuration: TimeInterval,
        limit: Int = 6,
        bypassCache: Bool = false
    ) async -> [SearchCandidate] {
        guard !query.searchQuery.isEmpty else { return [] }

        let luceneQuery: String
        if !query.artist.isEmpty && !query.title.isEmpty {
            let escapedTitle = query.title.replacingOccurrences(of: "\"", with: "")
            let escapedArtist = query.artist.replacingOccurrences(of: "\"", with: "")
            luceneQuery = "recording:\"\(escapedTitle)\" AND artist:\"\(escapedArtist)\""
        } else {
            luceneQuery = query.searchQuery
        }

        let cacheKey = LookupCache.makeKey(provider: "musicbrainz", kind: "recording-search", parts: [luceneQuery, "\(limit)"])
        guard let decoded: MBRecordingResponse = await fetchCachedJSON(
            key: cacheKey,
            bypassCache: bypassCache,
            decode: { try JSONDecoder().decode(MBRecordingResponse.self, from: $0) },
            fetch: {
                try await MusicBrainzRateLimiter.shared.waitTurn()
                var comps = URLComponents(string: "https://musicbrainz.org/ws/2/recording/")
                comps?.queryItems = [
                    URLQueryItem(name: "query", value: luceneQuery),
                    URLQueryItem(name: "fmt", value: "json"),
                    URLQueryItem(name: "limit", value: "\(limit)")
                ]
                guard let url = comps?.url else { return nil }

                var req = URLRequest(url: url)
                req.setValue(AppUserAgent.value, forHTTPHeaderField: "User-Agent")

                guard let (fetched, http) = try await fetchDataWithRetry(for: req) else { return nil }
                return (fetched, http.statusCode)
            }
        ) else {
            return []
        }

        return decoded.recordings.compactMap { rec -> SearchCandidate? in
                var meta = AudioMetadata()
                meta.title = rec.title
                meta.artist = rec.artistCredit?.map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined() ?? ""

                // Pick best non-compilation official release
                let release = rec.releases?.first(where: { $0.status == "Official" }) ?? rec.releases?.first
                meta.album = release?.title ?? ""
                meta.albumArtist = meta.artist
                if let date = release?.date ?? rec.firstReleaseDate {
                    meta.year = ID3Codec.extractYear(date)
                }
                if let media = release?.media?.first {
                    if let pos = media.track?.first?.number { meta.trackNumber = pos }
                    if let cnt = media.trackCount, cnt > 0 { meta.trackTotal = "\(cnt)" }
                }
                if let topTag = rec.tags?.max(by: { ($0.count ?? 0) < ($1.count ?? 0) })?.name {
                    meta.genre = topTag.capitalized
                }

                let caaURL = release.flatMap { URL(string: "https://coverartarchive.org/release/\($0.id)/front-500") }
                let dur = rec.length.map { Double($0) / 1000.0 }

                let baseCand = SearchCandidate(
                    id: "mb-\(rec.id)",
                    source: .musicBrainz,
                    metadata: meta,
                    artworkURL: caaURL,
                    thumbnailURL: caaURL,
                    duration: dur,
                    score: 0,
                    releaseID: release?.id,
                    isCompilation: false
                )
                let computedScore = MetadataMatcher.score(candidate: baseCand, query: query, trackDuration: trackDuration)
                return SearchCandidate(
                    id: baseCand.id,
                    source: baseCand.source,
                    metadata: baseCand.metadata,
                    artworkURL: baseCand.artworkURL,
                    thumbnailURL: baseCand.thumbnailURL,
                    duration: baseCand.duration,
                    score: computedScore,
                    releaseID: baseCand.releaseID,
                    isCompilation: baseCand.isCompilation
                )
            }
    }

    // MARK: - Cover Art Gallery Search (iTunes Albums + Deezer Albums in parallel)

    public static func searchCoverGallery(query: String) async -> [CoverArtOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        async let itunesAlbums = fetchITunesAlbumCovers(term: trimmed)
        async let deezerAlbums = fetchDeezerAlbumCovers(term: trimmed)

        let combined = await (itunesAlbums + deezerAlbums)
        var seen = Set<String>()
        var unique: [CoverArtOption] = []
        for item in combined {
            let key = item.fullResURL.absoluteString
            if seen.insert(key).inserted {
                unique.append(item)
            }
        }
        return unique
    }

    private static func fetchITunesAlbumCovers(term: String) async -> [CoverArtOption] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "12")
        ]
        guard let url = comps?.url,
              let (data, _) = try? await session.data(from: url),
              let decoded = try? JSONDecoder().decode(ITunesSearchResponse.self, from: data)
        else { return [] }

        return decoded.results.compactMap { item in
            guard let raw = item.artworkUrl100,
                  let thumb = URL(string: raw.replacingOccurrences(of: "100x100bb", with: "300x300bb")),
                  let hd = URL(string: raw.replacingOccurrences(of: "100x100bb", with: "1200x1200bb"))
            else { return nil }
            return CoverArtOption(
                id: "itunes-alb-\(item.collectionId ?? Int.random(in: 1...999999))",
                source: .itunes,
                title: item.collectionName ?? "Album",
                subtitle: item.artistName ?? "",
                thumbnailURL: thumb,
                fullResURL: hd
            )
        }
    }

    private static func fetchDeezerAlbumCovers(term: String) async -> [CoverArtOption] {
        var comps = URLComponents(string: "https://api.deezer.com/search/album")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "12")
        ]
        guard let url = comps?.url,
              let (data, _) = try? await session.data(from: url),
              let decoded = try? JSONDecoder().decode(DeezerAlbumSearchResponse.self, from: data)
        else { return [] }

        return decoded.data.compactMap { item in
            guard let thumbStr = item.cover_medium ?? item.cover_big,
                  let hdStr = item.cover_xl ?? item.cover_big,
                  let thumb = URL(string: thumbStr),
                  let hd = URL(string: hdStr)
            else { return nil }
            return CoverArtOption(
                id: "deezer-alb-\(item.id)",
                source: .deezer,
                title: item.title,
                subtitle: item.artist?.name ?? "",
                thumbnailURL: thumb,
                fullResURL: hd
            )
        }
    }
}

// MARK: - JSON DTOs

private struct ITunesSearchResponse: Decodable {
    let results: [ITunesItem]
}

private struct ITunesItem: Decodable {
    let trackId: Int?
    let collectionId: Int?
    let trackName: String?
    let artistName: String?
    let collectionName: String?
    let collectionArtistName: String?
    let primaryGenreName: String?
    let releaseDate: String?
    let trackNumber: Int?
    let trackCount: Int?
    let discNumber: Int?
    let discCount: Int?
    let trackTimeMillis: Int?
    let artworkUrl100: String?
}

private struct DeezerSearchResponse: Decodable {
    let data: [DeezerTrackItem]
}

private struct DeezerTrackItem: Decodable {
    let id: Int
    let title: String
    let duration: Int?
    let track_position: Int?
    let disk_number: Int?
    let bpm: Double?
    let isrc: String?
    let artist: DeezerArtist?
    let album: DeezerAlbum?
}

private struct DeezerArtist: Decodable {
    let name: String
}

private struct DeezerAlbum: Decodable {
    let id: Int
    let title: String
    let cover_medium: String?
    let cover_big: String?
    let cover_xl: String?
}

private struct DeezerTrackDetail: Decodable {
    let release_date: String?
    let bpm: Double?
    let track_position: Int?
}

private struct DeezerAlbumDetail: Decodable {
    let release_date: String?
    let nb_tracks: Int?
    let genres: DeezerGenresWrapper?
}

private struct DeezerGenresWrapper: Decodable {
    let data: [DeezerGenreItem]
}

private struct DeezerGenreItem: Decodable {
    let name: String
}

private struct DeezerAlbumSearchResponse: Decodable {
    let data: [DeezerAlbumSearchItem]
}

private struct DeezerAlbumSearchItem: Decodable {
    let id: Int
    let title: String
    let cover_medium: String?
    let cover_big: String?
    let cover_xl: String?
    let artist: DeezerArtist?
}

private struct MBRecordingResponse: Decodable {
    let recordings: [MBRecording]
}

private struct MBRecording: Decodable {
    let id: String
    let title: String
    let length: Int?
    let firstReleaseDate: String?
    let artistCredit: [MBArtistCredit]?
    let releases: [MBRelease]?
    let tags: [MBTag]?

    enum CodingKeys: String, CodingKey {
        case id, title, length, releases, tags
        case firstReleaseDate = "first-release-date"
        case artistCredit = "artist-credit"
    }
}

private struct MBArtistCredit: Decodable {
    let name: String?
    let joinphrase: String?
    let artist: MBArtist?
}

private struct MBArtist: Decodable {
    let name: String?
}

private struct MBRelease: Decodable {
    let id: String
    let title: String?
    let status: String?
    let date: String?
    let media: [MBMedia]?
}

private struct MBMedia: Decodable {
    let trackCount: Int?
    let track: [MBTrackNum]?

    enum CodingKeys: String, CodingKey {
        case track
        case trackCount = "track-count"
    }
}

private struct MBTrackNum: Decodable {
    let number: String?
}

private struct MBTag: Decodable {
    let count: Int?
    let name: String?
}
