import Foundation

public struct LyricsHTTPResponse: Sendable {
    public let status: Int
    public let retryAfter: String?
    public let body: Data

    public init(status: Int, retryAfter: String? = nil, body: Data = Data()) {
        self.status = status
        self.retryAfter = retryAfter
        self.body = body
    }
}

/// Keeps requests below the limit of a service and pauses all of them after "429 Too Many Requests"
public actor RequestGate {
    /// LRCLIB allows about 90 requests per minute
    public static let lrclib = RequestGate(limit: 85, window: 60)
    /// Karalyr allows 600 requests per 5 minutes
    public static let karalyr = RequestGate(limit: 100, window: 60)
    /// A mirror or a server of the user's own sets its limit with "429 Too Many Requests"
    public static let customLyrics = RequestGate(limit: 300, window: 60)
    /// Longer pauses are reported as an error instead of keeping the user waiting
    static let longestPause: TimeInterval = 60

    private let limit: Int
    private let window: TimeInterval
    private var recent: [Date] = []
    private var blockedUntil = Date.distantPast

    public init(limit: Int, window: TimeInterval) {
        self.limit = max(1, limit)
        self.window = window
    }

    func waitTurn() async throws {
        while true {
            try Task.checkCancellation()
            let now = Date()
            let pause = blockedUntil.timeIntervalSince(now)
            if pause > Self.longestPause { throw LyricsError.rateLimited }
            recent.removeAll { now.timeIntervalSince($0) >= window }
            let isFull = recent.count >= limit
            let wait = max(pause, isFull ? recent[0].addingTimeInterval(window).timeIntervalSince(now) : 0)
            if wait <= 0 {
                recent.append(now)
                return
            }
            try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 1_000_000)
        }
    }

    func block(for seconds: TimeInterval) {
        blockedUntil = max(blockedUntil, Date().addingTimeInterval(seconds))
    }
}

/// https://lrclib.net/docs; Karalyr and mirrors speak the same language under another address
public struct LrcLibProvider: LyricsProvider {
    public typealias Transport = @Sendable (URLRequest) async throws -> LyricsHTTPResponse

    public static let defaultBaseURL = "https://lrclib.net"

    public let name: String
    /// Without a trailing slash
    let baseURL: String
    private let headers: [String: String]

    private static let maxAttempts = 3
    /// Lyrics are added all the time, so "not found" is remembered for a shorter time than lyrics
    private static let notFoundLifetime: TimeInterval = 24 * 3600

    private let transport: Transport
    private let cache: LookupCache
    private let gate: RequestGate
    private let bypassCache: Bool

    public init(
        transport: @escaping Transport = LrcLibProvider.send,
        cache: LookupCache = .shared,
        gate: RequestGate = .lrclib,
        bypassCache: Bool = false,
        name: String = "LRCLIB",
        baseURL: String = LrcLibProvider.defaultBaseURL,
        headers: [String: String] = [:]
    ) {
        self.name = name
        self.baseURL = baseURL
        self.headers = headers
        self.transport = transport
        self.cache = cache
        self.gate = gate
        self.bypassCache = bypassCache
    }

    // MARK: - LyricsProvider

    public func exactMatch(for query: LyricsQuery) async throws -> LyricsCandidate? {
        var items = [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist)
        ]
        if !query.album.isEmpty { items.append(URLQueryItem(name: "album_name", value: query.album)) }
        if let duration = query.duration { items.append(URLQueryItem(name: "duration", value: "\(duration)")) }
        return try await records("get", items) { try [JSONDecoder().decode(Record.self, from: $0)] }
            .first?.candidate(source: name)
    }

    public func search(for query: LyricsQuery) async throws -> [LyricsCandidate] {
        var items = [URLQueryItem(name: "track_name", value: query.title)]
        if !query.artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: query.primaryArtist)) }
        return try await records("search", items) { try JSONDecoder().decode([Record].self, from: $0) }
            .map { $0.candidate(source: name) }
    }

    // MARK: - Requests

    /// Only the fields that are used: a full answer is several times bigger
    struct Record: Codable {
        let id: Int
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let plainLyrics: String?
        let syncedLyrics: String?

        func candidate(source: String) -> LyricsCandidate {
            LyricsCandidate(
                id: "\(source)-\(id)", source: source, title: trackName ?? "", artist: artistName ?? "",
                album: albumName ?? "", duration: duration, isInstrumental: instrumental ?? false,
                synced: syncedLyrics, plain: plainLyrics
            )
        }
    }

    private struct CachedAnswer: Codable {
        let fetchedAt: TimeInterval
        let records: [Record]
    }

    private func records(
        _ endpoint: String,
        _ items: [URLQueryItem],
        decode: (Data) throws -> [Record]
    ) async throws -> [Record] {
        var parts = items.map { "\($0.name)=\($0.value ?? "")" }
        // Two mirrors of the user's own must not share answers
        if name == LyricsSources.customName { parts.append("base=\(baseURL)") }
        let key = LookupCache.makeKey(provider: name, kind: endpoint, parts: parts)
        if !bypassCache, let data = await cache.get(key: key),
           let cached = try? JSONDecoder().decode(CachedAnswer.self, from: data),
           !cached.records.isEmpty || Date().timeIntervalSince1970 - cached.fetchedAt < Self.notFoundLifetime {
            return cached.records
        }

        let response = try await request(endpoint, items)
        let found: [Record]
        switch response.status {
        case 200...299:
            do { found = try decode(response.body) } catch { throw LyricsError.service("invalid answer") }
        case 404:
            found = []
        default:
            throw LyricsError.service("HTTP \(response.status)")
        }
        let answer = CachedAnswer(fetchedAt: Date().timeIntervalSince1970, records: found)
        if let data = try? JSONEncoder().encode(answer) { await cache.set(key: key, payload: data) }
        return found
    }

    private func request(_ endpoint: String, _ items: [URLQueryItem]) async throws -> LyricsHTTPResponse {
        var components = URLComponents(string: "\(baseURL)/api/\(endpoint)")
        components?.queryItems = items
        // URLComponents leaves "+" as it is, but servers read it as a space
        let encoded = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = encoded
        guard let url = components?.url else { throw LyricsError.service("invalid request") }
        var request = URLRequest(url: url)
        request.setValue(AppUserAgent.lrclib, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }

        for attempt in 1... {
            try await gate.waitTurn()
            let response = try await transport(request)
            let isLast = attempt == Self.maxAttempts
            switch response.status {
            case 429:
                let fallback = 5 * Double(attempt)
                await gate.block(for: Self.retryDelay(response.retryAfter) ?? fallback)
                if isLast { throw LyricsError.rateLimited }
            case 500...599 where !isLast:
                try await Task.sleep(nanoseconds: UInt64(attempt) * 600_000_000)
            default:
                return response
            }
        }
        throw LyricsError.rateLimited
    }

    /// `Retry-After` holds seconds or a date
    static func retryDelay(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = TimeInterval(text) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text).map { max(0, $0.timeIntervalSince(now)) }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        config.urlCache = nil // `LookupCache` does that
        return URLSession(configuration: config)
    }()

    @Sendable
    public static func send(_ request: URLRequest) async throws -> LyricsHTTPResponse {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw LyricsError.service("invalid answer") }
            return LyricsHTTPResponse(
                status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: data
            )
        } catch let error as URLError where error.code == .timedOut {
            throw LyricsError.timedOut
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw LyricsError.service(error.localizedDescription)
        }
    }
}
