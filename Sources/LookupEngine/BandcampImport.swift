import Foundation

/// A release read from the JSON-LD that Bandcamp puts into its pages. The HTML itself is not read.
public struct BandcampRelease: Equatable, Sendable {
    public struct Track: Equatable, Sendable {
        /// 0 when the page does not tell
        public let number: Int
        public let title: String
        /// Empty when it is the artist of the release
        public let artist: String
        public let duration: TimeInterval?
    }

    public let pageURL: URL
    public let album: String
    public let artist: String
    public let year: String
    public let genre: String
    public let imageURL: URL?
    public let tracks: [Track]

    /// Bandcamp ends image names with a size; "_0" is the file the artist uploaded
    public var originalImageURL: URL? {
        guard let imageURL, imageURL.host?.hasSuffix("bcbits.com") == true else { return nil }
        let text = imageURL.absoluteString
        let original = text.replacingOccurrences(
            of: #"_\d+\.(jpg|jpeg|png)$"#, with: "_0.$1", options: .regularExpression
        )
        return original == text ? nil : URL(string: original)
    }
}

public enum BandcampError: LocalizedError, Equatable {
    case invalidURL
    case noRelease
    case timedOut
    case service(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return String(localized: "Enter a link to a Bandcamp album or track", comment: "Error of Import from URL: not a web address")
        case .noRelease:
            return String(localized: "No album or track data found on this page", comment: "Error of Import from URL: the page has no release data")
        case .timedOut:
            return String(localized: "The request timed out", comment: "Error when the lyrics service does not answer in time")
        case .service(let details):
            return String(localized: "The page could not be loaded", comment: "Error of Import from URL; technical details follow after a colon") + ": " + details
        }
    }
}

public enum BandcampImport {
    private static let maxPageSize = 8 * 1024 * 1024

    /// An `http(s)` address; custom domains are allowed. "https://" is added when it is missing.
    public static func url(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") { text = "https://" + text }
        guard !text.contains(where: \.isWhitespace),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, host.contains(".") || host == "localhost"
        else { return nil }
        return url
    }

    // MARK: - Page

    public static func parse(html: String, pageURL: URL) throws -> BandcampRelease {
        for block in jsonLDBlocks(in: html) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(block.utf8)) else { continue }
            for object in objects(in: json) {
                if let release = release(from: object, pageURL: pageURL) { return release }
            }
        }
        throw BandcampError.noRelease
    }

    private static func jsonLDBlocks(in html: String) -> [String] {
        let pattern = #"<script[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [] }
        return regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
            Range($0.range(at: 1), in: html).map { String(html[$0]) }
        }
    }

    private static func objects(in json: Any) -> [[String: Any]] {
        if let list = json as? [Any] { return list.flatMap(objects) }
        guard let object = json as? [String: Any] else { return [] }
        return [object] + (object["@graph"].map(objects) ?? [])
    }

    private static func release(from object: [String: Any], pageURL: URL) -> BandcampRelease? {
        let types = strings(object["@type"])
        let isAlbum = types.contains("MusicAlbum")
        guard isAlbum || types.contains("MusicRecording") else { return nil }
        let name = text(object["name"])
        guard !name.isEmpty else { return nil }
        let artist = artistName(object["byArtist"])

        var tracks: [BandcampRelease.Track] = []
        if isAlbum {
            let list = (object["track"] as? [String: Any])?["itemListElement"] as? [[String: Any]] ?? []
            for (index, element) in list.enumerated() {
                let item = element["item"] as? [String: Any] ?? element
                let title = text(item["name"])
                guard !title.isEmpty else { continue }
                let own = artistName(item["byArtist"])
                tracks.append(BandcampRelease.Track(
                    number: (element["position"] as? NSNumber)?.intValue ?? index + 1,
                    title: title,
                    artist: own == artist ? "" : own,
                    duration: duration(item["duration"])
                ))
            }
            guard !tracks.isEmpty else { return nil }
        } else {
            tracks = [BandcampRelease.Track(number: 0, title: name, artist: "", duration: duration(object["duration"]))]
        }

        let keywords = (object["keywords"] as? String).map { $0.components(separatedBy: ",") }
            ?? strings(object["keywords"])
        let genre = keywords.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let published = text(object["datePublished"])
        let year = published.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression)
            .map { String(published[$0]) } ?? ""

        return BandcampRelease(
            pageURL: pageURL,
            album: isAlbum ? name : text((object["inAlbum"] as? [String: Any])?["name"]),
            artist: artist,
            year: year,
            genre: genre.prefix(1).uppercased() + genre.dropFirst(),
            imageURL: strings(object["image"]).first.flatMap(URL.init(string:))
                .flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil },
            tracks: tracks
        )
    }

    private static func text(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func strings(_ value: Any?) -> [String] {
        if let one = value as? String { return [one] }
        return (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func artistName(_ value: Any?) -> String {
        if let list = value as? [Any] {
            return list.map(artistName).filter { !$0.isEmpty }.joined(separator: "; ")
        }
        if let object = value as? [String: Any] { return text(object["name"]) }
        return text(value)
    }

    /// Bandcamp writes "P00H03M35S"; the standard form is "PT3M35S"
    static func duration(_ value: Any?) -> TimeInterval? {
        guard let text = value as? String, text.hasPrefix("P") else { return nil }
        func number(before unit: String) -> Double {
            text.range(of: #"\d+(\.\d+)?(?="# + unit + ")", options: .regularExpression)
                .flatMap { Double(text[$0]) } ?? 0
        }
        let seconds = number(before: "H") * 3600 + number(before: "M") * 60 + number(before: "S")
        return seconds > 0 ? seconds : nil
    }

    // MARK: - Loading

    public static func fetch(
        _ url: URL,
        transport: LrcLibProvider.Transport = BandcampImport.send
    ) async throws -> BandcampRelease {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(AppUserAgent.web, forHTTPHeaderField: "User-Agent")
        let response = try await transport(request)
        guard (200...299).contains(response.status) else { throw BandcampError.service("HTTP \(response.status)") }
        guard response.body.count <= maxPageSize else { throw BandcampError.noRelease }
        return try parse(html: String(decoding: response.body, as: UTF8.self), pageURL: url)
    }

    @Sendable
    public static func send(_ request: URLRequest) async throws -> LyricsHTTPResponse {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BandcampError.service("invalid answer") }
            return LyricsHTTPResponse(status: http.statusCode, body: data)
        } catch let error as URLError where error.code == .timedOut {
            throw BandcampError.timedOut
        } catch let error as URLError {
            throw BandcampError.service(error.localizedDescription)
        }
    }

    /// The uploaded file first, the size named on the page when that one is missing
    public static func artwork(of release: BandcampRelease) async -> ArtworkData? {
        for url in [release.originalImageURL, release.imageURL].compactMap({ $0 }) {
            if let art = await ArtworkImageCache.shared.fetchArtwork(from: url) { return art }
        }
        return nil
    }

    // MARK: - Matching and tags

    /// Which track of the release belongs to which file: by title, track number and duration
    public static func match(_ release: BandcampRelease, to tracks: [AudioTrack]) -> [UUID: Int] {
        // A single file and a single track: the link says they belong together
        if tracks.count == 1, release.tracks.count == 1 { return [tracks[0].id: 0] }

        var pairs: [(file: Int, track: Int, score: Double)] = []
        for (file, track) in tracks.enumerated() {
            let query = FilenameParser.extractQuery(for: track)
            for (index, other) in release.tracks.enumerated() {
                let score = ReleaseFirstMatcher.pairMatchScore(
                    localTitle: query.title,
                    localTrackNum: other.number > 0 ? Int(query.trackNumberHint) : nil,
                    localDiscNum: nil,
                    isMultiDiscContext: false,
                    localDuration: track.properties.duration,
                    releaseTrack: AlbumReleaseTrack(trackNumber: other.number, title: other.title, duration: other.duration),
                    trackCountMatches: release.tracks.count == tracks.count
                )
                if score >= 0.58 { pairs.append((file, index, score)) }
            }
        }
        var result: [UUID: Int] = [:]
        var used = Set<Int>()
        for pair in pairs.sorted(by: { $0.score > $1.score })
        where result[tracks[pair.file].id] == nil && !used.contains(pair.track) {
            result[tracks[pair.file].id] = pair.track
            used.insert(pair.track)
        }
        return result
    }

    /// Fields the page does not have stay empty, so they do not replace anything
    public static func metadata(of release: BandcampRelease, track index: Int) -> AudioMetadata {
        let track = release.tracks[index]
        var metadata = AudioMetadata()
        metadata.title = track.title
        metadata.artist = track.artist.isEmpty ? release.artist : track.artist
        metadata.album = release.album
        metadata.albumArtist = release.album.isEmpty ? "" : release.artist
        metadata.year = release.year
        metadata.genre = release.genre
        metadata.trackNumber = track.number > 0 ? "\(track.number)" : ""
        metadata.trackTotal = track.number > 0 && release.tracks.count > 1 ? "\(release.tracks.count)" : ""
        return metadata
    }
}
