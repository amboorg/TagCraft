import Foundation

public enum MetadataSource: String, CaseIterable, Identifiable, Sendable {
    case itunes = "iTunes"
    case deezer = "Deezer"
    case musicBrainz = "MusicBrainz"
    case discogs = "Discogs"
    case acoustID = "AcoustID"
    /// Only by a link the user gives
    case bandcamp = "Bandcamp"

    public var id: String { rawValue }

    public var badgeColorName: String {
        switch self {
        case .itunes: return "pink"
        case .deezer: return "purple"
        case .musicBrainz: return "orange"
        case .discogs: return "blue"
        case .acoustID: return "green"
        case .bandcamp: return "teal"
        }
    }
}

public struct SearchCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: MetadataSource
    public let metadata: AudioMetadata
    public let artworkURL: URL?
    public let thumbnailURL: URL?
    public let duration: TimeInterval?
    public let score: Double // 0.0 ... 1.0
    public let releaseID: String?
    public let isCompilation: Bool

    public init(
        id: String = UUID().uuidString,
        source: MetadataSource,
        metadata: AudioMetadata,
        artworkURL: URL? = nil,
        thumbnailURL: URL? = nil,
        duration: TimeInterval? = nil,
        score: Double = 0,
        releaseID: String? = nil,
        isCompilation: Bool = false
    ) {
        self.id = id
        self.source = source
        self.metadata = metadata
        self.artworkURL = artworkURL
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.score = score
        self.releaseID = releaseID
        self.isCompilation = isCompilation
    }

    public var confidencePercent: Int {
        Int((min(max(score, 0), 1) * 100).rounded())
    }
}

public struct CoverArtOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: MetadataSource
    public let title: String
    public let subtitle: String
    public let thumbnailURL: URL
    public let fullResURL: URL

    public init(
        id: String = UUID().uuidString,
        source: MetadataSource,
        title: String,
        subtitle: String,
        thumbnailURL: URL,
        fullResURL: URL
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.fullResURL = fullResURL
    }
}

public struct AlbumReleaseTrack: Equatable, Sendable {
    public let trackNumber: Int
    public let discNumber: Int
    public let title: String
    public let artist: String
    public let duration: TimeInterval?

    public init(
        trackNumber: Int,
        discNumber: Int = 1,
        title: String,
        artist: String = "",
        duration: TimeInterval? = nil
    ) {
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.title = title
        self.artist = artist
        self.duration = duration
    }
}

public struct AlbumRelease: Equatable, Sendable {
    public let id: String
    public let source: MetadataSource
    public let title: String
    public let artist: String
    public let year: String
    public let genre: String
    public let label: String
    public let catalogNumber: String
    public let artworkURL: URL?
    public let thumbnailURL: URL?
    public let tracks: [AlbumReleaseTrack]
    public let isCompilation: Bool

    public init(
        id: String,
        source: MetadataSource,
        title: String,
        artist: String,
        year: String = "",
        genre: String = "",
        label: String = "",
        catalogNumber: String = "",
        artworkURL: URL? = nil,
        thumbnailURL: URL? = nil,
        tracks: [AlbumReleaseTrack],
        isCompilation: Bool = false
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.year = year
        self.genre = genre
        self.label = label
        self.catalogNumber = catalogNumber
        self.artworkURL = artworkURL
        self.thumbnailURL = thumbnailURL
        self.tracks = tracks
        self.isCompilation = isCompilation
    }
}
