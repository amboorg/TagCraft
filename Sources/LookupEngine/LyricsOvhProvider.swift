import Foundation

/// https://lyricsovh.docs.apiary.io — text without timestamps, looked up by artist and title only.
/// It is the last resort, so whatever goes wrong here counts as "nothing found".
public struct LyricsOvhProvider: LyricsProvider {
    public let name = "Lyrics.ovh"
    public let providesSynced = false
    public let hasSearch = false

    static let timeout: TimeInterval = 7
    private static let notFoundLifetime: TimeInterval = 24 * 3600
    private static let gate = RequestGate(limit: 60, window: 60)

    private let transport: LrcLibProvider.Transport
    private let cache: LookupCache

    public init(transport: @escaping LrcLibProvider.Transport = LyricsOvhProvider.send, cache: LookupCache = .shared) {
        self.transport = transport
        self.cache = cache
    }

    public func search(for query: LyricsQuery) async throws -> [LyricsCandidate] { [] }

    public func exactMatch(for query: LyricsQuery) async throws -> LyricsCandidate? {
        guard let url = Self.url(artist: query.primaryArtist, title: query.title) else { return nil }
        let key = LookupCache.makeKey(provider: name, kind: "v1", parts: [query.primaryArtist, query.title])
        if let data = await cache.get(key: key),
           let cached = try? JSONDecoder().decode(CachedAnswer.self, from: data),
           cached.lyrics != nil || Date().timeIntervalSince1970 - cached.fetchedAt < Self.notFoundLifetime {
            return candidate(cached.lyrics, for: query)
        }

        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.setValue(AppUserAgent.lrclib, forHTTPHeaderField: "User-Agent")
        let lyrics: String?
        do {
            try await Self.gate.waitTurn()
            let response = try await transport(request)
            switch response.status {
            case 200:
                lyrics = Self.cleaned(try JSONDecoder().decode(Answer.self, from: response.body).lyrics)
            case 404:
                lyrics = nil
            default:
                if response.status == 429 {
                    await Self.gate.block(for: LrcLibProvider.retryDelay(response.retryAfter) ?? 30)
                }
                return nil
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        let answer = CachedAnswer(fetchedAt: Date().timeIntervalSince1970, lyrics: lyrics)
        if let data = try? JSONEncoder().encode(answer) { await cache.set(key: key, payload: data) }
        return candidate(lyrics, for: query)
    }

    private func candidate(_ lyrics: String?, for query: LyricsQuery) -> LyricsCandidate? {
        lyrics.map {
            LyricsCandidate(id: name, source: name, title: query.title, artist: query.primaryArtist, plain: $0)
        }
    }

    /// Both names are single path segments, so "/", "?" and "#" in them are escaped too
    static func url(artist: String, title: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func segment(_ text: String) -> String? {
            // "." and ".." would change the path
            guard !text.isEmpty, text != ".", text != ".." else { return nil }
            return text.addingPercentEncoding(withAllowedCharacters: allowed)
        }
        guard let artist = segment(artist), let title = segment(title) else { return nil }
        return URL(string: "https://api.lyrics.ovh/v1/\(artist)/\(title)")
    }

    /// Some answers start with "Paroles de la chanson … par …" and leave several blank lines
    static func cleaned(_ text: String) -> String? {
        LRC.normalized(text).flatMap {
            LRC.normalized(
                $0.replacingOccurrences(of: #"^Paroles de la chanson [^\n]*\n"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            )
        }
    }

    private struct Answer: Decodable {
        let lyrics: String
    }

    private struct CachedAnswer: Codable {
        let fetchedAt: TimeInterval
        let lyrics: String?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        config.urlCache = nil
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
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}
