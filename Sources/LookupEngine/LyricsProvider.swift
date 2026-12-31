import Foundation

// MARK: - Provider interface

public struct LyricsQuery: Equatable, Sendable {
    public let title: String
    /// Several artists are joined with "; " like everywhere in the app
    public let artist: String
    public let album: String
    /// Whole seconds; nil when unknown or outside of what lyrics services accept
    public let duration: Int?

    public init(title: String, artist: String, album: String = "", duration: TimeInterval = 0) {
        func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        self.title = trimmed(title)
        self.artist = trimmed(artist)
        self.album = trimmed(album)
        let seconds = duration.isFinite ? duration.rounded() : 0
        self.duration = (1...3600).contains(seconds) ? Int(seconds) : nil
    }

    /// Tags first, the file name when they are empty
    public init(track: AudioTrack) {
        let parsed = FilenameParser.extractQuery(for: track)
        self.init(
            title: parsed.title,
            artist: parsed.artist,
            album: track.draft.album,
            duration: track.properties.duration
        )
    }

    var primaryArtist: String { ID3Codec.splitMultiValue(artist).first ?? artist }
}

public struct LyricsCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: String
    public let title: String
    public let artist: String
    public let album: String
    public let duration: TimeInterval?
    public let isInstrumental: Bool
    public private(set) var synced: String?
    public let plain: String?

    public init(
        id: String, source: String, title: String, artist: String, album: String = "",
        duration: TimeInterval? = nil, isInstrumental: Bool = false, synced: String? = nil, plain: String? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.isInstrumental = isInstrumental
        let synced = synced.flatMap(LRC.normalized)
        // Word times of "enhanced LRC" belong to the synced text only
        let plain = plain.flatMap(LRC.normalized).map { LRC.hasWordTimestamps($0) ? LRC.plainText(from: $0) : $0 }
        // Some entries hold text without a single timestamp in the field for synced lyrics
        let hasTimestamps = synced.map(LRC.hasTimestamps) ?? false
        self.synced = hasTimestamps ? synced : nil
        self.plain = plain ?? synced.flatMap { LRC.normalized(LRC.plainText(from: $0)) }
    }

    /// For a recording of another length, where the timestamps would be wrong
    func withoutTimestamps() -> LyricsCandidate {
        var copy = self
        copy.synced = nil
        return copy
    }
}

/// A source of lyrics. `LyricsFinder` asks several of them one after another.
public protocol LyricsProvider: Sendable {
    var name: String { get }
    /// False for a service that only has text without timestamps
    var providesSynced: Bool { get }
    /// False for a service that can only be asked for one exact track
    var hasSearch: Bool { get }
    /// The entry for exactly this recording; nil when the service does not have it
    func exactMatch(for query: LyricsQuery) async throws -> LyricsCandidate?
    /// Everything similar, in the order of the service
    func search(for query: LyricsQuery) async throws -> [LyricsCandidate]
}

public extension LyricsProvider {
    var providesSynced: Bool { true }
    var hasSearch: Bool { true }
}

public enum LyricsError: LocalizedError, Equatable {
    case rateLimited
    case timedOut
    case service(String)

    public var errorDescription: String? {
        switch self {
        case .rateLimited:
            return String(localized: "Too many requests, try again later", comment: "Error when the lyrics service limits requests")
        case .timedOut:
            return String(localized: "The request timed out", comment: "Error when the lyrics service does not answer in time")
        case .service(let details):
            return String(localized: "Lyrics service error", comment: "Error of the lyrics service; technical details follow after a colon") + ": " + details
        }
    }
}

// MARK: - LRC text

public enum LRC {
    private static let timestamp = #"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]"#
    /// `<mm:ss.xx>` before single words
    private static let wordTimestamp = #"<\d{1,3}:\d{2}(?:[.:]\d{1,3})?>"#

    /// "\n" line ends and no blank lines around the text; nil when nothing is left
    public static func normalized(_ text: String) -> String? {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        return unified.isEmpty ? nil : unified
    }

    public static func hasTimestamps(_ text: String) -> Bool {
        text.range(of: timestamp, options: .regularExpression) != nil
    }

    public static func hasWordTimestamps(_ text: String) -> Bool {
        text.range(of: wordTimestamp, options: .regularExpression) != nil
    }

    /// Text without timestamps and without header lines such as `[ar:Artist]`
    public static func plainText(from text: String) -> String {
        text.components(separatedBy: "\n")
            .filter { $0.range(of: #"^\s*\[[A-Za-z#]+:.*\]\s*$"#, options: .regularExpression) == nil }
            .map { line in
                var text = line.replacingOccurrences(of: timestamp, with: "", options: .regularExpression)
                if hasWordTimestamps(text) {
                    // Spaces stood on both sides of a removed time
                    text = text.replacingOccurrences(of: wordTimestamp, with: "", options: .regularExpression)
                        .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
                }
                return text.trimmingCharacters(in: .whitespaces)
            }
            .joined(separator: "\n")
    }
}

// MARK: - Choosing lyrics

public enum LyricsPreference: String, CaseIterable, Identifiable, Sendable {
    case preferSynced
    case syncedOnly
    case plainOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .preferSynced: return String(localized: "Prefer synced (LRC), fallback to plain", comment: "Lyrics format option")
        case .syncedOnly: return String(localized: "Synced only", comment: "Lyrics format option")
        case .plainOnly: return String(localized: "Plain only", comment: "Lyrics format option")
        }
    }
}

public enum LyricsResult: Equatable, Sendable {
    case synced(String)
    case plain(String)
    case instrumental
    case notFound

    public init(_ candidate: LyricsCandidate, preference: LyricsPreference) {
        if candidate.isInstrumental {
            self = .instrumental
        } else if preference != .plainOnly, let synced = candidate.synced {
            self = .synced(synced)
        } else if preference != .syncedOnly, let plain = candidate.plain {
            self = .plain(plain)
        } else {
            self = .notFound
        }
    }

    public var text: String? {
        switch self {
        case .synced(let text), .plain(let text): return text
        case .instrumental, .notFound: return nil
        }
    }

    fileprivate var rank: Int {
        switch self {
        case .synced: return 3
        case .plain: return 2
        case .instrumental: return 1
        case .notFound: return 0
        }
    }
}

public struct LyricsMatch: Equatable, Sendable {
    public var result: LyricsResult = .notFound
    public var selectedID: String? = nil
    public var candidates: [LyricsCandidate] = []
}

public struct LyricsFinder: Sendable {
    public static let durationTolerance: TimeInterval = 3

    let providers: [any LyricsProvider]

    public init(providers: [any LyricsProvider]) {
        self.providers = providers
    }

    public func find(_ query: LyricsQuery, preference: LyricsPreference) async throws -> LyricsMatch {
        var match = LyricsMatch()
        guard !query.title.isEmpty else { return match }
        var failure: Error?
        for provider in providers where provider.providesSynced || preference != .syncedOnly {
            do {
                if !query.artist.isEmpty, let exact = try await provider.exactMatch(for: query) {
                    match.candidates.append(exact)
                    let result = LyricsResult(exact, preference: preference)
                    if result != .notFound {
                        return LyricsMatch(result: result, selectedID: exact.id, candidates: match.candidates)
                    }
                }
                guard provider.hasSearch else { continue }
                let known = Set(match.candidates.map(\.id))
                let found = try await provider.search(for: query)
                match.candidates += found.filter { !known.contains($0.id) }
                if let best = Self.best(in: found, for: query, preference: preference) {
                    match.result = LyricsResult(best, preference: preference)
                    match.selectedID = best.id
                    return match
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        return match
    }

    /// Everything every source has; one that fails only matters when nothing was found at all
    public func alternatives(
        for query: LyricsQuery,
        preference: LyricsPreference = .preferSynced
    ) async throws -> [LyricsCandidate] {
        var all: [LyricsCandidate] = []
        var failure: Error?
        for provider in providers where provider.providesSynced || preference != .syncedOnly {
            do {
                if provider.hasSearch {
                    all += try await provider.search(for: query)
                } else if let exact = try await provider.exactMatch(for: query) {
                    all.append(exact)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = failure ?? error
            }
        }
        if all.isEmpty, let failure { throw failure }
        return all
    }

    /// The same length (±3 s) counts most, then synced before plain lyrics, then the title. Without
    /// the same length the title and artist have to match, and only the text without times is used.
    public static func best(
        in candidates: [LyricsCandidate],
        for query: LyricsQuery,
        preference: LyricsPreference
    ) -> LyricsCandidate? {
        struct Score {
            let sameLength: Bool
            let rank: Int
            let sameTitle: Bool
            let difference: TimeInterval

            func isBetter(than other: Score) -> Bool {
                if sameLength != other.sameLength { return sameLength }
                if rank != other.rank { return rank > other.rank }
                if sameTitle != other.sameTitle { return sameTitle }
                return difference < other.difference
            }
        }

        var best: (candidate: LyricsCandidate, score: Score)?
        for candidate in candidates {
            var difference = TimeInterval.infinity
            if let wanted = query.duration, let duration = candidate.duration {
                difference = abs(duration - TimeInterval(wanted))
            }
            let sameLength = difference <= durationTolerance
            let sameTitle = isSame(candidate.title, query.title)
            guard sameLength || (sameTitle && isSameArtist(candidate.artist, query.artist)) else { continue }

            let usable = sameLength || query.duration == nil ? candidate : candidate.withoutTimestamps()
            let rank = LyricsResult(usable, preference: preference).rank
            guard rank > 0 else { continue }
            let score = Score(sameLength: sameLength, rank: rank, sameTitle: sameTitle, difference: difference)
            if best.map({ score.isBetter(than: $0.score) }) ?? true { best = (usable, score) }
        }
        return best?.candidate
    }

    private static func isSame(_ a: String, _ b: String) -> Bool {
        let (x, y) = (MetadataMatcher.normalize(a), MetadataMatcher.normalize(b))
        // Titles such as "???" have nothing left after normalisation
        return x.isEmpty || y.isEmpty ? a.lowercased() == b.lowercased() : x == y
    }

    private static func isSameArtist(_ a: String, _ b: String) -> Bool {
        if b.isEmpty || isSame(a, b) { return true }
        let (x, y) = (MetadataMatcher.normalize(a), MetadataMatcher.normalize(b))
        return !x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x))
    }
}
