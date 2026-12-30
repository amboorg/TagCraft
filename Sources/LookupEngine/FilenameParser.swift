import Foundation

public struct ParsedTrackQuery: Sendable {
    public var artist: String
    public var title: String
    public var albumHint: String
    public var folderAlbumHint: String
    public var yearHint: String
    public var trackNumberHint: String
    public var discNumberHint: String

    public init(
        artist: String,
        title: String,
        albumHint: String = "",
        folderAlbumHint: String = "",
        yearHint: String = "",
        trackNumberHint: String = "",
        discNumberHint: String = ""
    ) {
        self.artist = artist
        self.title = title
        self.albumHint = albumHint
        self.folderAlbumHint = folderAlbumHint
        self.yearHint = yearHint
        self.trackNumberHint = trackNumberHint
        self.discNumberHint = discNumberHint
    }

    public var searchQuery: String {
        let parts = [artist, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    public var searchQueryWithAlbum: String {
        let parts = [artist, title, albumHint]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }

    public var containsCyrillic: Bool {
        let combined = artist + " " + title + " " + albumHint + " " + folderAlbumHint
        return combined.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
    }
}

public enum FilenameParser {
    private static let junkPatterns: [String] = [
        #"\[\s*\d{2,4}\s*k(?:bps)?\s*\]"#,
        #"\(\s*\d{2,4}\s*k(?:bps)?\s*\)"#,
        #"\b(?:64|96|128|160|192|224|256|320)\s*kbps\b"#,
        #"\[\s*(?:flac|mp3|wav|alac|aac|ogg|opus|hq|hd|lossless|web|web-dl|cd|cd-rip|vinyl|24\s*bit|16\s*bit|v0|v2|cbr|vbr)[^\]]*\]"#,
        #"\(\s*(?:flac|mp3|wav|alac|aac|ogg|opus|lossless|web|web-dl|cd|cd-rip|vinyl|24\s*bit|16\s*bit|v0|v2|cbr|vbr)(?:\s+[^\)]*)?\s*\)"#,
        #"\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version|original\s*mix\s*hd)\s*\)"#,
        #"\[\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd)\s*\]"#,
        #"(?:https?://)?(?:www\.)?[a-z0-9\-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b"#,
        #"\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b"#,
        #"\(\s*\)"#,
        #"\[\s*\]"#
    ]

    private static let genericFolderNames: Set<String> = [
        "music", "downloads", "desktop", "documents", "songs", "tracks", "audio",
        "mp3", "flac", "new folder", "untitled", "untitled folder", "singles",
        "favorites", "favourites", "playlist", "playlists", "unsorted", "misc",
        "other", "media", "library", "itunes", "albums", "artists", "collections",
        "mix", "mixes", "downloaded", "unknown album",
        "новая папка", "музыка", "загрузки", "рабочий стол", "избранное", "плейлист",
        "треки", "песни", "альбомы", "сборник", "разное", "разные", "various", "unknown", "inbox", "tmp", "temp"
    ]

    private static let discSubfolderNumRegex = try? NSRegularExpression(
        pattern: #"^(?:cd|disc|disk)\s*[\-_]?\s*0*(\d{1,2})(?:\s*[\(\[\-–—:].*)?$"#,
        options: [.caseInsensitive]
    )

    private static let discSubfolderSideRegex = try? NSRegularExpression(
        pattern: #"^side\s*([a-d])(?:\s*[\(\[\-–—:].*)?$"#,
        options: [.caseInsensitive]
    )

    /// Parses a disc/side folder or heading name ("CD1", "CD02", "Disc 2", "Disk 1", "Side A", "Side B") into a 1-based disc index.
    public static func parseDiscNumberFromText(_ input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let regex = discSubfolderNumRegex,
           let m = regex.firstMatch(in: trimmed, options: [], range: range),
           m.numberOfRanges > 1,
           let n = Int(ns.substring(with: m.range(at: 1))),
           n >= 1 && n <= 99 {
            return n
        }
        if let regex = discSubfolderSideRegex,
           let m = regex.firstMatch(in: trimmed, options: [], range: range),
           m.numberOfRanges > 1 {
            switch ns.substring(with: m.range(at: 1)).lowercased() {
            case "a": return 1
            case "b": return 2
            case "c": return 3
            case "d": return 4
            default: break
            }
        }
        return nil
    }

    /// Returns the album root directory for grouping tracks into a single Release-First / Consensus unit.
    /// Steps up out of disc subfolders (`Album/CD1`, `Album/Disc 2`, `Album/Side B`) when the parent is non-generic.
    public static func albumGroupDirectory(for url: URL) -> URL {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        if parseDiscNumberFromText(parent.lastPathComponent) != nil {
            let albumRoot = parent.deletingLastPathComponent()
            let cleanRoot = cleanFolderComponent(albumRoot.lastPathComponent)
            if !cleanRoot.isEmpty && !genericFolderNames.contains(cleanRoot.lowercased()) {
                return albumRoot
            }
        }
        return parent
    }

    private static let folderReleaseJunkPatterns: [String] = [
        #"\b(?:web|web-dl|vinyl|vinyl\s*rip|cd-rip|lossless|flac|mp3|alac|wav|24\s*bit|16\s*bit)\b"#
    ]

    private static let fallbackNoisePatterns: [String] = [
        #"\(\s*(?:original\s*mix|extended\s*mix|club\s*mix|radio\s*edit|album\s*version|single\s*version|remaster(?:ed)?(?:\s*\d{4})?|\d{4}\s*remaster(?:ed)?|deluxe(?:\s*edition)?|bonus\s*track|explicit|clean|dirty|main\s*mix|dub\s*mix)\s*\)"#,
        #"\[\s*(?:original\s*mix|extended\s*mix|club\s*mix|radio\s*edit|remaster(?:ed)?(?:\s*\d{4})?|\d{4}\s*remaster(?:ed)?|flac|mp3|web|vinyl|lossless|320\s*kbps?)[^\]]*\]"#,
        #"\(\s*(?:feat|ft|featuring|prod|with)\.?\s+[^\)]*\)"#,
        #"\[\s*(?:feat|ft|featuring|prod|with)\.?\s+[^\]]*\]"#,
        #"\b(?:feat|ft|featuring|prod)\.?\s+.*$"#,
        #"\b(?:64|96|128|160|192|224|256|320)\s*kbps\b"#
    ]

    /// Replaces underscores with spaces unless the string contains spaces and inline single underscores
    /// (e.g. "005. R_I - The Wave" preserves "R_I" while "03_-_Four_Tet_-_Title" becomes spaced).
    public static func cleanString(_ input: String, preserveInlineUnderscores: Bool = false) -> String {
        var text: String
        if preserveInlineUnderscores {
            text = input
                .replacingOccurrences(of: #" _ "#, with: " - ")
                .replacingOccurrences(of: #"_-_"#, with: " - ")
                .replacingOccurrences(of: #"_{2,}"#, with: " ", options: .regularExpression)
        } else {
            text = input.replacingOccurrences(of: "_", with: " ")
        }
        for pattern in junkPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }
        // Collapse whitespace and trim stray separators
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_.")))
        return text
    }

    /// Returns true if the text contains at least one single underscore between two non-whitespace, non-underscore characters (e.g. "R_I", "AC_DC", "A_B").
    public static func hasInlineUnderscore(_ input: String) -> Bool {
        let chars = Array(input)
        guard chars.count >= 3 else { return false }
        for i in 1..<(chars.count - 1) {
            if chars[i] == "_" && !chars[i - 1].isWhitespace && chars[i - 1] != "_" && !chars[i + 1].isWhitespace && chars[i + 1] != "_" {
                return true
            }
        }
        return false
    }

    /// Replaces inline single underscores (between non-whitespace/non-underscore chars) with the given replacement string.
    public static func replacingInlineUnderscores(_ input: String, with replacement: String) -> String {
        let chars = Array(input)
        guard chars.count >= 3 else { return input }
        var out = String()
        out.reserveCapacity(input.count + 4)
        for i in 0..<chars.count {
            if chars[i] == "_" && i > 0 && i < chars.count - 1
                && !chars[i - 1].isWhitespace && chars[i - 1] != "_"
                && !chars[i + 1].isWhitespace && chars[i + 1] != "_" {
                out.append(replacement)
            } else {
                out.append(chars[i])
            }
        }
        return out
    }

    /// Cleans folder names more aggressively (stripping standalone WEB / Vinyl / FLAC / lossless tags)
    public static func cleanFolderComponent(_ input: String) -> String {
        var text = cleanString(input)
        for pattern in folderReleaseJunkPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_.")))
        return text
    }

    /// Strips leading track numbers (including 3-digit like "005. ", "01 - ", "1_"), feat./ft., (Original Mix)/(Extended Mix)/(Remastered ...), and format junk for fallback search
    public static func cleanForFallbackSearch(_ input: String, preserveInlineUnderscores: Bool = false) -> String {
        var text = cleanString(input, preserveInlineUnderscores: preserveInlineUnderscores)
        // Strip leading track numbers like "005. ", "01 - ", "1_ ", "01 "
        if let regex = try? NSRegularExpression(pattern: #"^(?:(?:\d{1,2}-)?(\d{1,3}))(?:\s*[\.\-\)_]\s*|\s+)(.+)$"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, options: [], range: range),
               let r1 = Range(match.range(at: 1), in: text),
               let r2 = Range(match.range(at: 2), in: text),
               let n = Int(text[r1]), n >= 1 && n <= 999 {
                let rem = String(text[r2]).trimmingCharacters(in: .whitespaces)
                if !rem.isEmpty { text = rem }
            }
        }
        for pattern in fallbackNoisePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—_.")))
    }

    /// Builds ordered multi-stage fallback search queries:
    /// Stage 1: Full query (artist + title + album when available)
    /// Stage 2: Cleaned query (stripped track numbers, feat./ft., (Original Mix), (Remastered), format junk)
    /// Stage 2b (if inline `_` in artist/title): replace `_` with `&` (e.g. `R_I` -> `R&I`) and space (`R I`)
    /// Stage 3: Artist + cleaned title only (no album)
    /// Final Stage: Title-only query (used when previous stages returned 0 results) for duration + fuzzy-artist matching
    public static func fallbackQueries(for query: ParsedTrackQuery) -> [ParsedTrackQuery] {
        var stages: [ParsedTrackQuery] = []
        var seenTerms = Set<String>()

        func appendIfNew(_ q: ParsedTrackQuery, term: String) {
            let key = term.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, seenTerms.insert(key).inserted else { return }
            stages.append(q)
        }

        let artistHasInline = hasInlineUnderscore(query.artist)
        let titleHasInline = hasInlineUnderscore(query.title)
        let hasInline = artistHasInline || titleHasInline

        // Stage 1: Full query (artist + title + albumHint if present)
        let stage1Term = !query.albumHint.isEmpty ? query.searchQueryWithAlbum : query.searchQuery
        appendIfNew(query, term: stage1Term)

        // Stage 2: Cleaned artist + cleaned title (keeping cleaned albumHint if present)
        let cleanedArtist = cleanForFallbackSearch(query.artist, preserveInlineUnderscores: artistHasInline)
        let cleanedTitleRaw = cleanForFallbackSearch(query.title, preserveInlineUnderscores: titleHasInline)
        let cleanedTitle = cleanedTitleRaw.isEmpty ? query.title : cleanedTitleRaw
        let cleanedAlbum = cleanForFallbackSearch(query.albumHint)
        let stage2 = ParsedTrackQuery(
            artist: cleanedArtist,
            title: cleanedTitle,
            albumHint: cleanedAlbum,
            folderAlbumHint: query.folderAlbumHint,
            yearHint: query.yearHint,
            trackNumberHint: query.trackNumberHint,
            discNumberHint: query.discNumberHint
        )
        let stage2Term = !stage2.albumHint.isEmpty ? stage2.searchQueryWithAlbum : stage2.searchQuery
        appendIfNew(stage2, term: stage2Term)

        // If artist or title has an inline underscore (downloader sanitizing of & or /), try '&' then ' '
        if hasInline {
            let ampArtist = replacingInlineUnderscores(cleanedArtist, with: "&")
            let ampTitle = replacingInlineUnderscores(cleanedTitle, with: "&")
            let ampQuery = ParsedTrackQuery(
                artist: ampArtist,
                title: ampTitle,
                albumHint: "",
                folderAlbumHint: query.folderAlbumHint,
                yearHint: query.yearHint,
                trackNumberHint: query.trackNumberHint,
                discNumberHint: query.discNumberHint
            )
            appendIfNew(ampQuery, term: ampQuery.searchQuery)

            let spaceArtist = replacingInlineUnderscores(cleanedArtist, with: " ")
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            let spaceTitle = replacingInlineUnderscores(cleanedTitle, with: " ")
                .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            let spaceQuery = ParsedTrackQuery(
                artist: spaceArtist,
                title: spaceTitle,
                albumHint: "",
                folderAlbumHint: query.folderAlbumHint,
                yearHint: query.yearHint,
                trackNumberHint: query.trackNumberHint,
                discNumberHint: query.discNumberHint
            )
            appendIfNew(spaceQuery, term: spaceQuery.searchQuery)
        }

        // Stage 3: Artist + cleaned title only (without album in query)
        let stage3 = ParsedTrackQuery(
            artist: cleanedArtist,
            title: cleanedTitle,
            albumHint: "",
            folderAlbumHint: query.folderAlbumHint,
            yearHint: query.yearHint,
            trackNumberHint: query.trackNumberHint,
            discNumberHint: query.discNumberHint
        )
        appendIfNew(stage3, term: stage3.searchQuery)

        // Final Stage: Title-only query (only run by caller when previous stages return 0 results)
        let finalTitle = hasInline
            ? replacingInlineUnderscores(cleanedTitle, with: " ").replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            : cleanedTitle
        if !query.artist.isEmpty && !finalTitle.isEmpty {
            let titleOnly = ParsedTrackQuery(
                artist: "",
                title: finalTitle,
                albumHint: "",
                folderAlbumHint: query.folderAlbumHint,
                yearHint: query.yearHint,
                trackNumberHint: query.trackNumberHint,
                discNumberHint: query.discNumberHint
            )
            appendIfNew(titleOnly, term: titleOnly.searchQuery)
        }

        return stages
    }

    /// Builds the best search query from existing tags + filename + parent folder context
    public static func extractQuery(for track: AudioTrack) -> ParsedTrackQuery {
        let tagArtist = cleanString(track.draft.artist)
        let tagTitle = cleanString(track.draft.title)
        let rawTagAlbum = cleanString(track.draft.album)
        let tagAlbum = genericFolderNames.contains(rawTagAlbum.lowercased()) ? "" : rawTagAlbum
        let tagYear = ID3Codec.extractYear(track.draft.year)

        let fromFile = parseFilenameWithDisc(track.fileBaseName)
        let fromFolder = parseParentFolders(url: track.url)

        var artist = !tagArtist.isEmpty ? tagArtist : fromFile.artist
        var title = !tagTitle.isEmpty ? tagTitle : fromFile.title
        let album = !tagAlbum.isEmpty ? tagAlbum : fromFolder.album
        let year = !tagYear.isEmpty ? tagYear : fromFolder.year

        // If title still contains "Artist - Title" and artist is empty, split it!
        if artist.isEmpty, let split = splitArtistTitle(title) {
            artist = split.artist
            title = split.title
        }

        // If artist is still empty, check parent/grandparent folder
        if artist.isEmpty && !fromFolder.artist.isEmpty {
            artist = fromFolder.artist
        }

        // Fallback to cleaned basename if title is still empty
        if title.isEmpty {
            title = cleanString(track.fileBaseName)
        }

        let tagDiscRaw = track.draft.discNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let tagDisc = tagDiscRaw.split(separator: "/").first.flatMap { Int($0) }.map { "\($0)" } ?? ""
        let folderDisc = parseDiscNumberFromText(track.url.deletingLastPathComponent().lastPathComponent).map { "\($0)" } ?? ""
        let discHint = !tagDisc.isEmpty ? tagDisc : (!fromFile.discNumber.isEmpty ? fromFile.discNumber : folderDisc)

        return ParsedTrackQuery(
            artist: artist,
            title: title,
            albumHint: album,
            folderAlbumHint: fromFolder.album,
            yearHint: year,
            trackNumberHint: !track.draft.trackNumber.isEmpty ? track.draft.trackNumber : fromFile.trackNumber,
            discNumberHint: discHint
        )
    }

    public static func parseFilename(_ rawName: String) -> (trackNumber: String, artist: String, title: String) {
        let parsed = parseFilenameWithDisc(rawName)
        return (parsed.trackNumber, parsed.artist, parsed.title)
    }

    public static func parseFilenameWithDisc(_ rawName: String) -> (discNumber: String, trackNumber: String, artist: String, title: String) {
        var name = cleanString(rawName, preserveInlineUnderscores: rawName.contains(" "))
        var discNum = ""
        var trackNum = ""

        // Match explicit disc prefix like "Disc 1 - 01 - Title", "CD2 - 03 Title", "D1-04 Title"
        if let explicitDiscRe = try? NSRegularExpression(
            pattern: #"^(?:disc|disk|cd|d)\s*0*(\d{1,2})\s*[\.\-\s_]+\s*0*(\d{1,3})(?:\s*[\.\-\)_]\s*|\s+)(.+)$"#,
            options: [.caseInsensitive]
        ) {
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            if let match = explicitDiscRe.firstMatch(in: name, options: [], range: range),
               let rD = Range(match.range(at: 1), in: name),
               let rT = Range(match.range(at: 2), in: name),
               let rRem = Range(match.range(at: 3), in: name),
               let d = Int(name[rD]), d >= 1 && d <= 99,
               let t = Int(name[rT]), t >= 1 && t <= 999 {
                let remainder = String(name[rRem]).trimmingCharacters(in: .whitespaces)
                if !remainder.isEmpty {
                    discNum = "\(d)"
                    trackNum = "\(t)"
                    name = remainder
                }
            }
        }

        // Match leading track number like "005. ", "01 - ", "1_ ", "1-04 ", "03 "
        if trackNum.isEmpty,
           let regex = try? NSRegularExpression(pattern: #"^(?:(?:0*(\d{1,2})-)?0*(\d{1,3}))(?:\s*[\.\-\)_]\s*|\s+)(.+)$"#) {
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            if let match = regex.firstMatch(in: name, options: [], range: range),
               let r2 = Range(match.range(at: 2), in: name),
               let r3 = Range(match.range(at: 3), in: name) {
                let numCandidate = String(name[r2])
                let remainder = String(name[r3]).trimmingCharacters(in: .whitespaces)
                // Avoid stripping years like "1984 - Title" or "2020" (4 digits don't match \d{1,3})
                if let n = Int(numCandidate), n >= 1 && n <= 999 && !remainder.isEmpty {
                    if let r1 = Range(match.range(at: 1), in: name),
                       let d = Int(name[r1]), d >= 1 && d <= 99 {
                        discNum = "\(d)"
                    }
                    trackNum = "\(n)"
                    name = remainder
                }
            }
        }

        if let split = splitArtistTitle(name) {
            return (discNum, trackNum, split.artist, split.title)
        }

        return (discNum, trackNum, "", name)
    }

    public static func splitArtistTitle(_ text: String) -> (artist: String, title: String)? {
        let separators = [" - ", " – ", " — ", " _ "]
        for sep in separators {
            if let range = text.range(of: sep) {
                let left = text[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let right = text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    // If left is just a number, keep searching
                    if Int(left) == nil {
                        return (left, right)
                    }
                }
            }
        }
        return nil
    }

    public static func extractFolderAlbumHint(forDirectory directoryURL: URL) -> String {
        parseParentFolders(url: directoryURL.appendingPathComponent("track.audio")).album
    }

    public static func parseParentFolders(url: URL) -> (artist: String, album: String, year: String) {
        var dirURL = url.deletingLastPathComponent()
        var parent = dirURL.lastPathComponent

        // Step up out of disc subfolders like "CD1", "CD02", "Disc 2", "Disk 1", "Side A/B"
        if parseDiscNumberFromText(parent) != nil {
            dirURL = dirURL.deletingLastPathComponent()
            parent = dirURL.lastPathComponent
        }

        let grandParent = dirURL.deletingLastPathComponent().lastPathComponent

        let cleanParent = cleanFolderComponent(parent)
        let cleanGrand = cleanFolderComponent(grandParent)

        guard !cleanParent.isEmpty, !genericFolderNames.contains(cleanParent.lowercased()) else {
            return ("", "", "")
        }

        var year = ""
        var folderText = cleanParent
        // Extract (2020), [2020], leading "2020 - ", or trailing " - 2020"
        if let regex = try? NSRegularExpression(pattern: #"(?:\(|\[|^)\s*((?:19|20)\d{2})\s*(?:\)|\]|\s*[\-\.]\s*)|\s*[\-\.]\s*((?:19|20)\d{2})\s*$"#) {
            let range = NSRange(folderText.startIndex..<folderText.endIndex, in: folderText)
            if let match = regex.firstMatch(in: folderText, options: [], range: range) {
                if let yrRange = Range(match.range(at: 1), in: folderText) {
                    year = String(folderText[yrRange])
                } else if let yrRange = Range(match.range(at: 2), in: folderText) {
                    year = String(folderText[yrRange])
                }
                folderText = regex.stringByReplacingMatches(in: folderText, options: [], range: range, withTemplate: " ")
                    .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—.")))
            }
        }

        guard !folderText.isEmpty, !genericFolderNames.contains(folderText.lowercased()) else {
            return ("", "", year)
        }

        if let split = splitArtistTitle(folderText) {
            var albumPart = split.title
            // Handle "Artist - 2020 - Album"
            if let regex = try? NSRegularExpression(pattern: #"^((?:19|20)\d{2})\s*[\-\.]\s*(.+)$"#) {
                let range = NSRange(albumPart.startIndex..<albumPart.endIndex, in: albumPart)
                if let match = regex.firstMatch(in: albumPart, options: [], range: range),
                   let yrRange = Range(match.range(at: 1), in: albumPart),
                   let remRange = Range(match.range(at: 2), in: albumPart) {
                    if year.isEmpty { year = String(albumPart[yrRange]) }
                    albumPart = String(albumPart[remRange]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—.")))
                }
            }
            let validAlbum = genericFolderNames.contains(albumPart.lowercased()) ? "" : albumPart
            return (split.artist, validAlbum, year)
        }

        let artistFromGrand = (!cleanGrand.isEmpty && !genericFolderNames.contains(cleanGrand.lowercased())) ? cleanGrand : ""
        return (artistFromGrand, folderText, year)
    }

    // MARK: - Pattern-based Filename → Tags

    public enum FilenamePattern: String, CaseIterable, Identifiable {
        case auto = "Auto (smart parse)"
        case artistTitle = "{artist} - {title}"
        case trackArtistTitle = "{track} - {artist} - {title}"
        case trackDotArtistTitle = "{track}. {artist} - {title}"
        case trackTitle = "{track} - {title}"
        case titleArtist = "{title} - {artist}"

        public var id: String { rawValue }

        public var localizedTitle: String {
            switch self {
            case .auto:
                return String(localized: "Auto (smart parse)", comment: "Automatic filename-to-tags parsing mode")
            default:
                return rawValue
            }
        }
    }

    public static func applyPattern(_ pattern: FilenamePattern, to track: AudioTrack, overwrite: Bool) -> AudioMetadata {
        let base = cleanString(track.fileBaseName)
        var parsed = AudioMetadata()

        switch pattern {
        case .auto:
            let p = parseFilename(track.fileBaseName)
            parsed.trackNumber = p.trackNumber
            parsed.artist = p.artist
            parsed.title = p.title
        case .artistTitle:
            if let s = splitArtistTitle(base) {
                parsed.artist = s.artist
                parsed.title = s.title
            } else {
                parsed.title = base
            }
        case .trackArtistTitle:
            let parts = base.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 3 {
                parsed.trackNumber = stripZeros(parts[0])
                parsed.artist = parts[1]
                parsed.title = parts.dropFirst(2).joined(separator: " - ")
            } else {
                let p = parseFilename(base)
                parsed.trackNumber = p.trackNumber
                parsed.artist = p.artist
                parsed.title = p.title
            }
        case .trackDotArtistTitle:
            let p = parseFilename(base)
            parsed.trackNumber = p.trackNumber
            parsed.artist = p.artist
            parsed.title = p.title
        case .trackTitle:
            let p = parseFilename(base)
            parsed.trackNumber = p.trackNumber
            parsed.title = p.artist.isEmpty ? p.title : "\(p.artist) - \(p.title)"
        case .titleArtist:
            if let s = splitArtistTitle(base) {
                parsed.title = s.artist
                parsed.artist = s.title
            } else {
                parsed.title = base
            }
        }

        return track.draft.merged(with: parsed, overwriteExisting: overwrite, includeArtwork: false)
    }

    // MARK: - Tags → Filename Generator

    public enum RenameTemplate: String, CaseIterable, Identifiable {
        case trackArtistTitle = "{track} - {artist} - {title}"
        case artistTitle = "{artist} - {title}"
        case trackTitle = "{track}. {title}"
        case artistAlbumTrackTitle = "{artist} - {album} - {track} - {title}"

        public var id: String { rawValue }
    }

    public static func proposedFileName(for track: AudioTrack, template: String) -> String {
        let meta = track.draft
        let paddedTrack: String = {
            if let n = Int(meta.trackNumber), n > 0 {
                return String(format: "%02d", n)
            }
            return ""
        }()

        var result = template
        result = result.replacingOccurrences(of: "{track}", with: paddedTrack)
        result = result.replacingOccurrences(of: "{artist}", with: meta.artist.isEmpty ? "Unknown Artist" : meta.artist)
        result = result.replacingOccurrences(of: "{title}", with: meta.title.isEmpty ? track.fileBaseName : meta.title)
        result = result.replacingOccurrences(of: "{album}", with: meta.album)
        result = result.replacingOccurrences(of: "{year}", with: meta.year)

        // Clean empty leading/trailing separators if track or album was empty
        result = result.replacingOccurrences(of: #"^\s*[\.\-\s]+"#, with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\s*-\s*-\s*"#, with: " - ", options: .regularExpression)
        result = result.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        result = sanitizeFilenameComponent(result)

        if result.isEmpty {
            result = sanitizeFilenameComponent(track.fileBaseName)
        }
        result = FileOrganizerEngine.escapeReservedName(result)

        let ext = track.url.pathExtension
        return ext.isEmpty ? result : "\(result).\(ext)"
    }

    public static func sanitizeFilenameComponent(_ name: String) -> String {
        let illegal: Set<UnicodeScalar> = ["/", ":", "\\", "?", "%", "*", "|", "\"", "<", ">"]
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(name.unicodeScalars.count)
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || illegal.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func cleanMetadata(_ meta: AudioMetadata) -> AudioMetadata {
        var cleaned = meta
        cleaned.title = cleanString(meta.title)
        cleaned.artist = cleanString(meta.artist)
        cleaned.album = cleanString(meta.album)
        cleaned.albumArtist = cleanString(meta.albumArtist)
        cleaned.label = cleanString(meta.label)
        cleaned.catalogNumber = meta.catalogNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.genre = meta.genre.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned.year = ID3Codec.extractYear(meta.year)
        // Strip URLs from comment
        let cleanedComment = cleanString(meta.comment)
        cleaned.comment = cleanedComment
        return cleaned
    }

    private static func stripZeros(_ s: String) -> String {
        if let n = Int(s), n > 0 { return "\(n)" }
        return s
    }
}
