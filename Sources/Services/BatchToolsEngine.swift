import Foundation

// MARK: - 1. Tags from Filename / Path

public enum FilenamePlaceholder: String, CaseIterable, Sendable {
    case track = "%track%"
    case disc = "%disc%"
    case artist = "%artist%"
    case albumArtist = "%albumartist%"
    case album = "%album%"
    case title = "%title%"
    case year = "%year%"
    case genre = "%genre%"
    case ignore = "%ignore%"

    public var tagField: TagField? {
        switch self {
        case .track: return .trackNumber
        case .disc: return .discNumber
        case .artist: return .artist
        case .albumArtist: return .albumArtist
        case .album: return .album
        case .title: return .title
        case .year: return .year
        case .genre: return .genre
        case .ignore: return nil
        }
    }

    public var isNumeric: Bool {
        self == .track || self == .disc
    }
}

public struct FilenamePatternPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let pattern: String
    public let description: String

    public init(pattern: String, description: String) {
        self.id = pattern
        self.pattern = pattern
        self.description = description
    }
}

public struct FilenameFieldChange: Equatable, Sendable {
    public let field: TagField
    public let parsedValue: String
    public let currentValue: String
    public let willApply: Bool
}

public struct FilenameParsePreviewItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fileName: String
    public let relativeDisplayPath: String
    public let matched: Bool
    public let parsedFields: [TagField: String]
    public let changes: [FilenameFieldChange]
    public let resultingMetadata: AudioMetadata

    public var hasApplicableChanges: Bool {
        changes.contains(where: \.willApply)
    }
}

public enum FilenameTagPatternParser {
    public static let presets: [FilenamePatternPreset] = [
        FilenamePatternPreset(pattern: "%track% - %artist% - %title%", description: "Track - Artist - Title"),
        FilenamePatternPreset(pattern: "%track% - %title%", description: "Track - Title"),
        FilenamePatternPreset(pattern: "%artist% - %title%", description: "Artist - Title"),
        FilenamePatternPreset(pattern: "%album%/%track% - %title%", description: "Album / Track - Title"),
        FilenamePatternPreset(pattern: "%artist%/%year% - %album%/%track% - %title%", description: "Artist / Year - Album / Track - Title"),
        FilenamePatternPreset(pattern: "%artist%/%album%/%disc%-%track% - %title%", description: "Artist / Album / Disc-Track - Title")
    ]

    public static let allPlaceholderTokens: [String] = [
        "%track%", "%disc%", "%artist%", "%albumartist%", "%album%", "%title%", "%year%", "%genre%", "%ignore%"
    ]

    private struct CompiledSegment {
        let regex: NSRegularExpression
        let placeholders: [FilenamePlaceholder]
    }

    private struct CompiledPattern {
        let segments: [CompiledSegment]
        let hasCapturablePlaceholder: Bool
    }

    private static let placeholderTokenRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: #"%(track|disc|artist|albumartist|album|title|year|genre|ignore)%"#,
            options: [.caseInsensitive]
        )
    }()

    private static func compile(pattern: String) -> CompiledPattern? {
        let normalized = pattern
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let rawSegments = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        guard !rawSegments.isEmpty else { return nil }

        var compiledSegments: [CompiledSegment] = []
        var hasCapturable = false

        for seg in rawSegments {
            guard let compiled = compileSegment(seg) else { return nil }
            if compiled.placeholders.contains(where: { $0 != .ignore }) {
                hasCapturable = true
            }
            compiledSegments.append(compiled)
        }

        guard hasCapturable else { return nil }
        return CompiledPattern(segments: compiledSegments, hasCapturablePlaceholder: hasCapturable)
    }

    private static func compileSegment(_ segment: String) -> CompiledSegment? {
        let ns = segment as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = placeholderTokenRegex.matches(in: segment, options: [], range: fullRange)

        var regexStr = "^"
        var placeholders: [FilenamePlaceholder] = []
        var cursor = 0

        for (index, match) in matches.enumerated() {
            if match.range.location > cursor {
                let literal = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                regexStr += NSRegularExpression.escapedPattern(for: literal)
            }

            let rawToken = ns.substring(with: match.range).lowercased()
            let placeholder = FilenamePlaceholder(rawValue: rawToken) ?? .ignore
            let isAtEnd = (index == matches.count - 1) && (match.range.location + match.range.length == ns.length)

            switch placeholder {
            case .track:
                regexStr += #"(\d{1,3})"#
            case .disc:
                regexStr += #"(\d{1,2})"#
            case .year:
                regexStr += #"((?:19|20)\d{2}|\d{4})"#
            case .artist, .albumArtist, .album, .title, .genre, .ignore:
                regexStr += isAtEnd ? "(.+)" : "(.+?)"
            }

            placeholders.append(placeholder)
            cursor = match.range.location + match.range.length
        }

        if cursor < ns.length {
            let tail = ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            regexStr += NSRegularExpression.escapedPattern(for: tail)
        }
        regexStr += "$"

        let options: NSRegularExpression.Options = placeholders.isEmpty ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: regexStr, options: options) else {
            return nil
        }
        return CompiledSegment(regex: regex, placeholders: placeholders)
    }

    /// Splits a file path (POSIX or Windows-style) into directory segments + filename stem (extension removed).
    public static func pathComponentsWithoutExtension(from rawPath: String) -> [String] {
        let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
        var parts = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }
        // Drop Windows drive letter like "C:"
        if let first = parts.first, first.count == 2, first.last == ":" {
            parts.removeFirst()
        }
        guard let last = parts.popLast() else { return [] }
        let stem: String
        if let dotIdx = last.lastIndex(of: "."), dotIdx != last.startIndex {
            stem = String(last[..<dotIdx])
        } else {
            stem = last
        }
        parts.append(stem)
        return parts
    }

    /// Parses fields from a raw file path string using a `%placeholder%` template.
    public static func parse(path: String, pattern: String) -> (matched: Bool, fields: [TagField: String]) {
        guard let compiled = compile(pattern: pattern) else {
            return (false, [:])
        }
        let components = pathComponentsWithoutExtension(from: path)
        let needed = compiled.segments.count
        guard components.count >= needed else {
            return (false, [:])
        }

        let aligned = Array(components.suffix(needed))
        var extracted: [TagField: String] = [:]

        for (segIndex, compiledSeg) in compiled.segments.enumerated() {
            let valueStr = aligned[segIndex]
            let ns = valueStr as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = compiledSeg.regex.firstMatch(in: valueStr, options: [], range: range) else {
                return (false, [:])
            }

            for (pIndex, placeholder) in compiledSeg.placeholders.enumerated() {
                guard let tagField = placeholder.tagField else { continue }
                let groupIdx = pIndex + 1
                guard groupIdx < match.numberOfRanges else { continue }
                let grpRange = match.range(at: groupIdx)
                guard grpRange.location != NSNotFound else { continue }
                var captured = ns.substring(with: grpRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if placeholder.isNumeric, let n = Int(captured), n > 0 {
                    captured = "\(n)"
                }
                if !captured.isEmpty {
                    extracted[tagField] = captured
                }
            }
        }

        return (true, extracted)
    }

    public static func preview(
        tracks: [AudioTrack],
        pattern: String,
        overwriteExisting: Bool
    ) -> [FilenameParsePreviewItem] {
        let segCount = max(
            1,
            pattern
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/", omittingEmptySubsequences: true)
                .count
        )
        let fieldOrder: [TagField] = [
            .discNumber, .trackNumber, .artist, .albumArtist, .album, .title, .year, .genre
        ]

        return tracks.map { track in
            let path = track.url.path
            let result = parse(path: path, pattern: pattern)
            let parts = pathComponentsWithoutExtension(from: path)
            let displayPath = parts.suffix(segCount).joined(separator: "/")

            var nextMeta = track.draft
            var changes: [FilenameFieldChange] = []

            if result.matched {
                for field in fieldOrder {
                    guard let parsed = result.fields[field], !parsed.isEmpty else { continue }
                    let current = track.draft.value(for: field)
                    let currentTrimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    let shouldWrite = (overwriteExisting || currentTrimmed.isEmpty) && parsed != current
                    if shouldWrite {
                        nextMeta.setValue(parsed, for: field)
                    }
                    changes.append(
                        FilenameFieldChange(
                            field: field,
                            parsedValue: parsed,
                            currentValue: current,
                            willApply: shouldWrite
                        )
                    )
                }
            }

            return FilenameParsePreviewItem(
                id: track.id,
                fileName: track.fileName,
                relativeDisplayPath: displayPath.isEmpty ? track.fileName : displayPath,
                matched: result.matched,
                parsedFields: result.fields,
                changes: changes,
                resultingMetadata: nextMeta
            )
        }
    }
}

// MARK: - 2. Batch Find & Replace + Transform

public enum BatchTextFieldScope: String, CaseIterable, Identifiable, Sendable {
    case allText = "allText"
    case title = "title"
    case artist = "artist"
    case album = "album"
    case albumArtist = "albumArtist"
    case genre = "genre"
    case comment = "comment"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .allText: return "All text fields"
        case .title: return "Title"
        case .artist: return "Artist"
        case .album: return "Album"
        case .albumArtist: return "Album Artist"
        case .genre: return "Genre"
        case .comment: return "Comment"
        }
    }

    public var fields: [TagField] {
        switch self {
        case .allText: return [.title, .artist, .album, .albumArtist, .genre, .comment]
        case .title: return [.title]
        case .artist: return [.artist]
        case .album: return [.album]
        case .albumArtist: return [.albumArtist]
        case .genre: return [.genre]
        case .comment: return [.comment]
        }
    }
}

public enum BatchTextTransform: String, CaseIterable, Identifiable, Sendable {
    case none = "none"
    case titleCase = "titleCase"
    case sentenceCase = "sentenceCase"
    case uppercase = "uppercase"
    case lowercase = "lowercase"
    case trimCollapse = "trimCollapse"
    case swapArtistTitle = "swapArtistTitle"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .none: return "None"
        case .titleCase: return "Title Case"
        case .sentenceCase: return "Sentence case"
        case .uppercase: return "UPPERCASE"
        case .lowercase: return "lowercase"
        case .trimCollapse: return "Trim & collapse spaces"
        case .swapArtistTitle: return "Swap Artist ↔ Title"
        }
    }
}

public struct BatchFindReplaceOptions: Equatable, Sendable {
    public var scope: BatchTextFieldScope = .allText
    public var find: String = ""
    public var replace: String = ""
    public var caseSensitive: Bool = false
    public var useRegex: Bool = false
    public var wholeWord: Bool = false
    public var transform: BatchTextTransform = .none

    public init(
        scope: BatchTextFieldScope = .allText,
        find: String = "",
        replace: String = "",
        caseSensitive: Bool = false,
        useRegex: Bool = false,
        wholeWord: Bool = false,
        transform: BatchTextTransform = .none
    ) {
        self.scope = scope
        self.find = find
        self.replace = replace
        self.caseSensitive = caseSensitive
        self.useRegex = useRegex
        self.wholeWord = wholeWord
        self.transform = transform
    }
}

public struct BatchFieldDiff: Equatable, Sendable {
    public let field: TagField
    public let before: String
    public let after: String
    public let matchCount: Int
}

public struct BatchTrackDiff: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fileName: String
    public let fieldDiffs: [BatchFieldDiff]
    public let resultingMetadata: AudioMetadata
}

public struct BatchFindReplacePreview: Equatable, Sendable {
    public let regexError: String?
    public let totalMatches: Int
    public let affectedTracks: [BatchTrackDiff]
}

public enum BatchFindReplaceEngine {
    /// Applies a single string transform (all transforms except `.swapArtistTitle` and `.none`).
    public static func applyTransform(_ transform: BatchTextTransform, to input: String) -> String {
        switch transform {
        case .none, .swapArtistTitle:
            return input
        case .uppercase:
            return input.uppercased()
        case .lowercase:
            return input.lowercased()
        case .trimCollapse:
            let collapsed = input.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        case .titleCase:
            return toTitleCase(input)
        case .sentenceCase:
            return toSentenceCase(input)
        }
    }

    public static func toTitleCase(_ input: String) -> String {
        let chars = Array(input)
        guard !chars.isEmpty else { return input }
        var out = String()
        out.reserveCapacity(input.count)
        var startOfWord = true

        for i in 0..<chars.count {
            let ch = chars[i]
            if ch.isLetter {
                if startOfWord {
                    out.append(ch.uppercased())
                } else {
                    out.append(ch.lowercased())
                }
                startOfWord = false
            } else if (ch == "'" || ch == "\u{2019}") && i > 0 && i + 1 < chars.count
                        && chars[i - 1].isLetter && chars[i + 1].isLetter {
                // Keep apostrophe inside contractions like "Don't" without uppercasing the 't'
                out.append(ch)
            } else {
                out.append(ch)
                startOfWord = true
            }
        }
        return out
    }

    public static func toSentenceCase(_ input: String) -> String {
        let lowered = input.lowercased()
        var out = String()
        out.reserveCapacity(lowered.count)
        var capitalizeNext = true
        var sawSentencePunct = false

        for ch in lowered {
            if ch.isLetter {
                if capitalizeNext {
                    out.append(ch.uppercased())
                    capitalizeNext = false
                } else {
                    out.append(ch)
                }
                sawSentencePunct = false
            } else {
                out.append(ch)
                if ch == "." || ch == "!" || ch == "?" {
                    sawSentencePunct = true
                } else if sawSentencePunct && ch.isWhitespace {
                    capitalizeNext = true
                    sawSentencePunct = false
                } else if !ch.isWhitespace {
                    sawSentencePunct = false
                }
            }
        }
        return out
    }

    private static func compileFindRegex(options: BatchFindReplaceOptions) -> Result<NSRegularExpression?, Error> {
        guard !options.find.isEmpty else {
            return .success(nil)
        }

        var pattern: String
        if options.useRegex {
            pattern = options.find
            if options.wholeWord {
                pattern = #"\b(?:"# + pattern + #")\b"#
            }
        } else {
            let escaped = NSRegularExpression.escapedPattern(for: options.find)
            if options.wholeWord {
                let startsWord = options.find.first.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
                let endsWord = options.find.last.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false
                pattern = (startsWord ? #"\b"# : "") + escaped + (endsWord ? #"\b"# : "")
            } else {
                pattern = escaped
            }
        }

        let regexOpts: NSRegularExpression.Options = options.caseSensitive ? [] : [.caseInsensitive]
        do {
            let regex = try NSRegularExpression(pattern: pattern, options: regexOpts)
            return .success(regex)
        } catch {
            return .failure(error)
        }
    }

    /// Runs Find & Replace + optional Transform on a single metadata struct, returning only changed fields.
    public static func evaluate(
        metadata: AudioMetadata,
        options: BatchFindReplaceOptions
    ) -> Result<(metadata: AudioMetadata, diffs: [BatchFieldDiff], matches: Int), Error> {
        let compiledRegex: NSRegularExpression?
        switch compileFindRegex(options: options) {
        case .success(let re):
            compiledRegex = re
        case .failure(let err):
            return .failure(err)
        }

        let template = options.useRegex
            ? options.replace
            : NSRegularExpression.escapedTemplate(for: options.replace)

        var next = metadata
        var matchMap: [TagField: Int] = [:]
        var totalMatches = 0

        // 1. Find & Replace
        if let regex = compiledRegex {
            for field in options.scope.fields {
                let current = next.value(for: field)
                let ns = current as NSString
                let range = NSRange(location: 0, length: ns.length)
                let count = regex.numberOfMatches(in: current, options: [], range: range)
                if count > 0 {
                    let replaced = regex.stringByReplacingMatches(
                        in: current,
                        options: [],
                        range: range,
                        withTemplate: template
                    )
                    next.setValue(replaced, for: field)
                    matchMap[field, default: 0] += count
                    totalMatches += count
                }
            }
        }

        // 2. Quick Transform
        if options.transform == .swapArtistTitle {
            let oldArtist = next.artist
            let oldTitle = next.title
            next.artist = oldTitle
            next.title = oldArtist
        } else if options.transform != .none {
            for field in options.scope.fields {
                let current = next.value(for: field)
                let transformed = applyTransform(options.transform, to: current)
                next.setValue(transformed, for: field)
            }
        }

        // 3. Collect diffs only for fields that actually changed (preserving untouched fields bit-for-bit)
        let inspectedFields: [TagField]
        if options.transform == .swapArtistTitle {
            var set = options.scope.fields
            for f in [TagField.artist, TagField.title] where !set.contains(f) {
                set.append(f)
            }
            inspectedFields = set
        } else {
            inspectedFields = options.scope.fields
        }

        var diffs: [BatchFieldDiff] = []
        for field in inspectedFields {
            let before = metadata.value(for: field)
            let after = next.value(for: field)
            if before != after {
                let matches = matchMap[field] ?? 1
                diffs.append(BatchFieldDiff(field: field, before: before, after: after, matchCount: matches))
            }
        }

        if compiledRegex == nil {
            totalMatches = diffs.count
        }

        return .success((next, diffs, totalMatches))
    }

    public static func preview(tracks: [AudioTrack], options: BatchFindReplaceOptions) -> BatchFindReplacePreview {
        if case .failure(let err) = compileFindRegex(options: options) {
            return BatchFindReplacePreview(
                regexError: err.localizedDescription,
                totalMatches: 0,
                affectedTracks: []
            )
        }

        var affected: [BatchTrackDiff] = []
        var totalMatches = 0

        for track in tracks {
            guard case .success(let res) = evaluate(metadata: track.draft, options: options) else {
                continue
            }
            totalMatches += res.matches
            if !res.diffs.isEmpty {
                affected.append(
                    BatchTrackDiff(
                        id: track.id,
                        fileName: track.fileName,
                        fieldDiffs: res.diffs,
                        resultingMetadata: res.metadata
                    )
                )
            }
        }

        return BatchFindReplacePreview(
            regexError: nil,
            totalMatches: totalMatches,
            affectedTracks: affected
        )
    }
}

// MARK: - 3. Organize Files into Folders

public enum OrganizeMode: String, CaseIterable, Identifiable, Sendable {
    case move = "move"
    case copy = "copy"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .move: return "Move"
        case .copy: return "Copy"
        }
    }
}

public enum CollisionPolicy: String, CaseIterable, Identifiable, Sendable {
    case suffix = "suffix"
    case skip = "skip"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .suffix: return "Add suffix (2)"
        case .skip: return "Skip colliding"
        }
    }
}

public enum OrganizeItemStatus: Equatable, Sendable {
    case ready
    case unchanged
    case collisionSuffix
    case collisionSkip
    case invalid(String)
}

public struct OrganizePreviewItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceURL: URL
    public let destinationURL: URL
    public let relativeDestination: String
    public let status: OrganizeItemStatus
}

public struct OrganizeExecutionOutcome: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceURL: URL
    public let destinationURL: URL
    public let status: OrganizeItemStatus
    public let ok: Bool
    public let movedOrCopied: Bool
    public let error: String?
}

public struct OrganizeExecutionSummary: Equatable, Sendable {
    public let outcomes: [OrganizeExecutionOutcome]
    public let succeededCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let removedEmptyFolders: Int
}

public enum FileOrganizerEngine {
    public static let presets: [FilenamePatternPreset] = [
        FilenamePatternPreset(
            pattern: "%albumartist%/%year% - %album%/%track% - %title%",
            description: "Album Artist / Year - Album / Track - Title"
        ),
        FilenamePatternPreset(
            pattern: "%albumartist%/%year% - %album%/%disc%-%track% - %title%",
            description: "Album Artist / Year - Album / Disc-Track - Title"
        ),
        FilenamePatternPreset(
            pattern: "%artist%/%album%/%track% - %title%",
            description: "Artist / Album / Track - Title"
        ),
        FilenamePatternPreset(
            pattern: "%genre%/%artist%/%album%/%track% - %title%",
            description: "Genre / Artist / Album / Track - Title"
        ),
        FilenamePatternPreset(
            pattern: "%albumartist%/%album%/%track% - %artist% - %title%",
            description: "Album Artist / Album / Track - Artist - Title"
        )
    ]

    public static let allPlaceholderTokens: [String] = [
        "%albumartist%", "%artist%", "%album%", "%year%", "%genre%", "%disc%", "%track%", "%title%"
    ]

    private static let windowsReservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    ]

    /// Cross-platform (macOS + Windows) sanitization for a single path component (folder or file stem).
    public static func sanitizePathComponent(_ raw: String) -> String {
        // Strip path traversal attempts and forbidden characters /\:*?"<>| and control chars
        var cleaned = raw.replacingOccurrences(of: "..", with: " ")
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(cleaned.unicodeScalars.count)
        let forbidden: Set<UnicodeScalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        for scalar in cleaned.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || forbidden.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        cleaned = String(scalars)

        // Clean orphaned separators from empty optional tokens like "- Album" or " - - "
        cleaned = cleaned.replacingOccurrences(of: #"\s*-\s*-\s*"#, with: " - ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"^\s*[\-–—]+\s*"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s*[\-–—]+\s*$"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)

        // Trim leading/trailing whitespace and trailing dots (forbidden on Windows)
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix(".") || cleaned.hasSuffix(" ") {
            cleaned.removeLast()
        }
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return ""
        }

        if windowsReservedNames.contains(cleaned.uppercased()) {
            cleaned += "_"
        }

        return cleaned
    }

    private static func tokenValue(_ token: String, for track: AudioTrack) -> String {
        let meta = track.draft
        let artist = meta.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let albumArtist = meta.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = meta.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = meta.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let year = ID3Codec.extractYear(meta.year).trimmingCharacters(in: .whitespacesAndNewlines)
        let genre = meta.genre.trimmingCharacters(in: .whitespacesAndNewlines)
        let discRaw = meta.discNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        let trackRaw = meta.trackNumber.trimmingCharacters(in: .whitespacesAndNewlines)

        switch token.lowercased() {
        case "%albumartist%":
            if !albumArtist.isEmpty { return albumArtist }
            if !artist.isEmpty { return artist }
            return "Unknown Artist"
        case "%artist%":
            return artist.isEmpty ? "Unknown Artist" : artist
        case "%album%":
            return album.isEmpty ? "Unknown Album" : album
        case "%title%":
            return title.isEmpty ? track.fileBaseName : title
        case "%year%":
            return year
        case "%genre%":
            return genre
        case "%disc%":
            if let d = Int(discRaw), d > 0 { return "\(d)" }
            return discRaw
        case "%track%":
            if let t = Int(trackRaw), t > 0 { return String(format: "%02d", t) }
            return trackRaw
        default:
            return ""
        }
    }

    /// Expands a folder+filename template into safe relative path components `[dir1, ..., fileNameWithExt]`.
    public static func proposedRelativeComponents(for track: AudioTrack, template: String) -> [String] {
        let normalized = template
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSegments = normalized
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { String($0) }

        let placeholderRegex = try! NSRegularExpression(
            pattern: #"%(albumartist|artist|album|year|genre|disc|track|title)%"#,
            options: [.caseInsensitive]
        )

        var resolved: [String] = []
        for (idx, seg) in rawSegments.enumerated() {
            let isFileSegment = idx == rawSegments.count - 1
            // Reject literal ".." or "." segments outright
            let trimmedSeg = seg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedSeg == "." || trimmedSeg == ".." {
                continue
            }

            let ns = seg as NSString
            let matches = placeholderRegex.matches(in: seg, options: [], range: NSRange(location: 0, length: ns.length))
            var expanded = ""
            var cursor = 0
            for m in matches {
                if m.range.location > cursor {
                    expanded += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                }
                let tok = ns.substring(with: m.range)
                // Sanitize injected tag values too so a tag containing "/" or ".." cannot inject subdirectories!
                let val = tokenValue(tok, for: track)
                    .replacingOccurrences(of: "/", with: " ")
                    .replacingOccurrences(of: "\\", with: " ")
                    .replacingOccurrences(of: "..", with: " ")
                expanded += val
                cursor = m.range.location + m.range.length
            }
            if cursor < ns.length {
                expanded += ns.substring(with: NSRange(location: cursor, length: ns.length - cursor))
            }

            let cleanSeg = sanitizePathComponent(expanded)
            if !cleanSeg.isEmpty {
                resolved.append(cleanSeg)
            } else if isFileSegment {
                let fallback = sanitizePathComponent(track.fileBaseName)
                resolved.append(fallback.isEmpty ? "Untitled" : fallback)
            }
        }

        if resolved.isEmpty {
            let fallback = sanitizePathComponent(track.fileBaseName)
            resolved = [fallback.isEmpty ? "Untitled" : fallback]
        }

        let ext = track.url.pathExtension
        if !ext.isEmpty {
            let lastIdx = resolved.count - 1
            resolved[lastIdx] = "\(resolved[lastIdx]).\(ext)"
        }
        return resolved
    }

    /// Checks whether `candidate` stays strictly inside `root` after standardization.
    public static func isPathInsideRoot(_ candidate: URL, root: URL) -> Bool {
        let rootParts = root.standardizedFileURL.pathComponents
        let candParts = candidate.standardizedFileURL.pathComponents
        guard candParts.count > rootParts.count else { return false }
        return Array(candParts.prefix(rootParts.count)) == rootParts
    }

    private static func normalizedKey(_ url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }

    public static func preview(
        tracks: [AudioTrack],
        destinationRoot: URL,
        template: String,
        collisionPolicy: CollisionPolicy,
        fileManager: FileManager = .default
    ) -> [OrganizePreviewItem] {
        let cleanRoot = destinationRoot.standardizedFileURL
        var claimedKeys = Set<String>()
        var items: [OrganizePreviewItem] = []
        items.reserveCapacity(tracks.count)

        for track in tracks {
            let srcURL = track.url.standardizedFileURL
            let srcKey = normalizedKey(srcURL)
            let relComponents = proposedRelativeComponents(for: track, template: template)

            var destURL = cleanRoot
            for comp in relComponents {
                destURL.appendPathComponent(comp, isDirectory: false)
            }
            destURL = destURL.standardizedFileURL

            guard isPathInsideRoot(destURL, root: cleanRoot) else {
                items.append(
                    OrganizePreviewItem(
                        id: track.id,
                        sourceURL: srcURL,
                        destinationURL: srcURL,
                        relativeDestination: relComponents.joined(separator: "/"),
                        status: .invalid("Destination escapes root folder")
                    )
                )
                continue
            }

            let initialKey = normalizedKey(destURL)
            if initialKey == srcKey {
                claimedKeys.insert(initialKey)
                items.append(
                    OrganizePreviewItem(
                        id: track.id,
                        sourceURL: srcURL,
                        destinationURL: destURL,
                        relativeDestination: relComponents.joined(separator: "/"),
                        status: .unchanged
                    )
                )
                continue
            }

            let collidesWithDisk = fileManager.fileExists(atPath: destURL.path)
            let collidesWithBatch = claimedKeys.contains(initialKey)

            if collidesWithDisk || collidesWithBatch {
                switch collisionPolicy {
                case .skip:
                    items.append(
                        OrganizePreviewItem(
                            id: track.id,
                            sourceURL: srcURL,
                            destinationURL: destURL,
                            relativeDestination: relComponents.joined(separator: "/"),
                            status: .collisionSkip
                        )
                    )
                case .suffix:
                    let parentDir = destURL.deletingLastPathComponent()
                    let stem = destURL.deletingPathExtension().lastPathComponent
                    let ext = destURL.pathExtension
                    var suffix = 2
                    var resolvedURL = destURL
                    while true {
                        let candidateName = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                        let candidateURL = parentDir.appendingPathComponent(candidateName).standardizedFileURL
                        let candKey = normalizedKey(candidateURL)
                        if candKey == srcKey || (!claimedKeys.contains(candKey) && !fileManager.fileExists(atPath: candidateURL.path)) {
                            resolvedURL = candidateURL
                            claimedKeys.insert(candKey)
                            break
                        }
                        suffix += 1
                    }
                    var updatedRel = relComponents
                    updatedRel[updatedRel.count - 1] = resolvedURL.lastPathComponent
                    items.append(
                        OrganizePreviewItem(
                            id: track.id,
                            sourceURL: srcURL,
                            destinationURL: resolvedURL,
                            relativeDestination: updatedRel.joined(separator: "/"),
                            status: .collisionSuffix
                        )
                    )
                }
            } else {
                claimedKeys.insert(initialKey)
                items.append(
                    OrganizePreviewItem(
                        id: track.id,
                        sourceURL: srcURL,
                        destinationURL: destURL,
                        relativeDestination: relComponents.joined(separator: "/"),
                        status: .ready
                    )
                )
            }
        }

        return items
    }

    public static func execute(
        tracks: [AudioTrack],
        destinationRoot: URL,
        template: String,
        mode: OrganizeMode,
        collisionPolicy: CollisionPolicy,
        removeEmptySourceFolders: Bool,
        fileManager: FileManager = .default
    ) -> OrganizeExecutionSummary {
        let plan = preview(
            tracks: tracks,
            destinationRoot: destinationRoot,
            template: template,
            collisionPolicy: collisionPolicy,
            fileManager: fileManager
        )

        var outcomes: [OrganizeExecutionOutcome] = []
        var succeeded = 0
        var skipped = 0
        var failed = 0
        var sourceParents: Set<URL> = []

        for item in plan {
            switch item.status {
            case .unchanged, .collisionSkip:
                skipped += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.destinationURL,
                        status: item.status,
                        ok: true,
                        movedOrCopied: false,
                        error: nil
                    )
                )
                continue
            case .invalid(let msg):
                failed += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.destinationURL,
                        status: item.status,
                        ok: false,
                        movedOrCopied: false,
                        error: msg
                    )
                )
                continue
            case .ready, .collisionSuffix:
                break
            }

            // Runtime safety guard: never overwrite an existing file on disk
            if fileManager.fileExists(atPath: item.destinationURL.path) {
                if collisionPolicy == .skip {
                    skipped += 1
                    outcomes.append(
                        OrganizeExecutionOutcome(
                            id: item.id,
                            sourceURL: item.sourceURL,
                            destinationURL: item.destinationURL,
                            status: .collisionSkip,
                            ok: true,
                            movedOrCopied: false,
                            error: nil
                        )
                    )
                    continue
                }
            }

            do {
                let destDir = item.destinationURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

                switch mode {
                case .move:
                    do {
                        try fileManager.moveItem(at: item.sourceURL, to: item.destinationURL)
                    } catch {
                        // Cross-volume fallback: copy then remove source
                        try fileManager.copyItem(at: item.sourceURL, to: item.destinationURL)
                        try fileManager.removeItem(at: item.sourceURL)
                    }
                    sourceParents.insert(item.sourceURL.deletingLastPathComponent().standardizedFileURL)
                case .copy:
                    try fileManager.copyItem(at: item.sourceURL, to: item.destinationURL)
                }

                succeeded += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.destinationURL,
                        status: item.status,
                        ok: true,
                        movedOrCopied: true,
                        error: nil
                    )
                )
            } catch {
                failed += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.destinationURL,
                        status: item.status,
                        ok: false,
                        movedOrCopied: false,
                        error: error.localizedDescription
                    )
                )
            }
        }

        var removedFolders = 0
        if mode == .move && removeEmptySourceFolders && !sourceParents.isEmpty {
            removedFolders = pruneEmptyDirectories(
                startingFrom: sourceParents,
                stopAt: destinationRoot.standardizedFileURL,
                fileManager: fileManager
            )
        }

        return OrganizeExecutionSummary(
            outcomes: outcomes,
            succeededCount: succeeded,
            skippedCount: skipped,
            failedCount: failed,
            removedEmptyFolders: removedFolders
        )
    }

    /// Deletes source folders ONLY when truly empty (0 entries), walking up deepest-first.
    public static func pruneEmptyDirectories(
        startingFrom directories: Set<URL>,
        stopAt protectedRoot: URL,
        fileManager: FileManager = .default
    ) -> Int {
        let protectedKey = normalizedKey(protectedRoot)
        let sorted = directories.sorted { $0.pathComponents.count > $1.pathComponents.count }
        var removedCount = 0
        var visited = Set<String>()

        for startDir in sorted {
            var current = startDir.standardizedFileURL
            while current.pathComponents.count > 1 {
                let key = normalizedKey(current)
                if key == protectedKey || visited.contains(key) {
                    break
                }
                visited.insert(key)

                guard let contents = try? fileManager.contentsOfDirectory(atPath: current.path),
                      contents.isEmpty else {
                    break
                }

                do {
                    try fileManager.removeItem(at: current)
                    removedCount += 1
                    current = current.deletingLastPathComponent().standardizedFileURL
                } catch {
                    break
                }
            }
        }

        return removedCount
    }
}

// MARK: - 4. Export Tracklist

public enum TracklistExportFormat: String, CaseIterable, Identifiable, Sendable {
    case csv = "csv"
    case m3u8 = "m3u8"
    case txt = "txt"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .csv: return "CSV (RFC 4180)"
        case .m3u8: return "M3U8 Playlist (UTF-8)"
        case .txt: return "TXT Tracklist"
        }
    }

    public var fileExtension: String { rawValue }

    public var defaultFileName: String {
        "tracklist.\(fileExtension)"
    }
}

public enum TracklistExporter {
    public static func export(tracks: [AudioTrack], format: TracklistExportFormat) -> String {
        switch format {
        case .csv:
            return exportCSV(tracks: tracks)
        case .m3u8:
            return exportM3U8(tracks: tracks)
        case .txt:
            return exportTXT(tracks: tracks)
        }
    }

    /// RFC 4180 CSV with CRLF line endings and full track metadata columns.
    public static func exportCSV(tracks: [AudioTrack]) -> String {
        let headers = [
            "Track", "Disc", "Artist", "Album Artist", "Title", "Album",
            "Year", "Genre", "Duration", "Format", "Bitrate/Sample Rate", "Filename"
        ]
        var lines: [String] = [headers.map(escapeCSVField).joined(separator: ",")]

        for track in tracks {
            let meta = track.draft
            let trackCol = meta.trackDisplay
            let discCol: String = {
                if !meta.discNumber.isEmpty && !meta.discTotal.isEmpty {
                    return "\(meta.discNumber)/\(meta.discTotal)"
                }
                return meta.discNumber
            }()
            let durationCol = track.properties.duration > 0 ? track.properties.formattedDuration : ""
            let techCol = formatBitrateSampleRate(
                bitrateKbps: track.properties.bitrateKbps,
                sampleRateHz: track.properties.sampleRateHz
            )

            let row = [
                trackCol,
                discCol,
                meta.artist,
                meta.albumArtist,
                meta.title,
                meta.album,
                meta.year,
                meta.genre,
                durationCol,
                track.format.rawValue,
                techCol,
                track.fileName
            ]
            lines.append(row.map(escapeCSVField).joined(separator: ","))
        }

        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// UTF-8 M3U8 playlist with `#EXTINF:<seconds>,<Artist> - <Title>`.
    public static func exportM3U8(tracks: [AudioTrack]) -> String {
        var lines: [String] = ["#EXTM3U"]
        for track in tracks {
            let secs = track.properties.duration > 0 ? Int(track.properties.duration.rounded()) : -1
            let artist = track.draft.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.displayTitle
            let label = artist.isEmpty ? title : "\(artist) - \(title)"
            lines.append("#EXTINF:\(secs),\(label)")
            lines.append(track.url.path)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Plain text tracklist (`01. Artist - Title`).
    public static func exportTXT(tracks: [AudioTrack]) -> String {
        var lines: [String] = []
        for (index, track) in tracks.enumerated() {
            let num: String
            if let n = Int(track.draft.trackNumber.trimmingCharacters(in: .whitespacesAndNewlines)), n > 0 {
                num = String(format: "%02d", n)
            } else {
                num = String(format: "%02d", index + 1)
            }
            let artist = track.draft.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = track.displayTitle
            if artist.isEmpty {
                lines.append("\(num). \(title)")
            } else {
                lines.append("\(num). \(artist) - \(title)")
            }
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func escapeCSVField(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            let doubled = field.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(doubled)\""
        }
        return field
    }

    public static func formatBitrateSampleRate(bitrateKbps: Int, sampleRateHz: Int) -> String {
        var parts: [String] = []
        if bitrateKbps > 0 {
            parts.append("\(bitrateKbps) kbps")
        }
        if sampleRateHz > 0 {
            let khz = Double(sampleRateHz) / 1000.0
            if khz.truncatingRemainder(dividingBy: 1) == 0 {
                parts.append("\(Int(khz)) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", khz))
            }
        }
        return parts.joined(separator: " / ")
    }
}
