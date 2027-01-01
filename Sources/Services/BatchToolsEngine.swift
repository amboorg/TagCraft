import Darwin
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
        case .allText: return String(localized: "All text fields")
        case .title: return String(localized: "Title")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .albumArtist: return String(localized: "Album Artist")
        case .genre: return String(localized: "Genre")
        case .comment: return String(localized: "Comment")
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
        case .none: return String(localized: "None")
        case .titleCase: return String(localized: "Title Case")
        case .sentenceCase: return String(localized: "Sentence case")
        case .uppercase: return String(localized: "UPPERCASE")
        case .lowercase: return String(localized: "lowercase")
        case .trimCollapse: return String(localized: "Trim & collapse spaces")
        case .swapArtistTitle: return String(localized: "Swap Artist ↔ Title")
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

public enum BatchRegexError: LocalizedError, Equatable, Sendable {
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .timedOut:
            return String(localized: "Regular expression timed out (pattern is too complex)", comment: "Error shown when a user regex takes too long to match")
        }
    }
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
                if i > 0 && chars[i - 1].isNumber {
                    // "2nd", "80s", and "2Pac" keep the letter case immediately after a digit
                    out.append(ch)
                } else if startOfWord {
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

    /// Expands `$0`, `$1`, `${1}`, and `\$` with the exact same rules as `expand_template` in Rust.
    /// The longest number naming an existing capture group counts, so with one group `$100` is
    /// group 1 followed by `"00"`. A `$` that does not name a group stays as typed.
    public static func expandTemplate(
        _ template: String,
        match: NSTextCheckingResult,
        in source: NSString
    ) -> String {
        let scalars = Array(template.unicodeScalars)
        let groupCount = match.numberOfRanges

        func digit(at index: Int) -> Int? {
            guard index < scalars.count else { return nil }
            let v = scalars[index].value
            guard v >= 0x30 && v <= 0x39 else { return nil }
            return Int(v - 0x30)
        }

        var out = String()
        out.reserveCapacity(template.count)
        var i = 0
        while i < scalars.count {
            if scalars[i] == "\\" && i + 1 < scalars.count {
                out.unicodeScalars.append(scalars[i + 1])
                i += 2
                continue
            }
            if scalars[i] == "$" {
                let braced = (i + 1 < scalars.count && scalars[i + 1] == "{")
                var end = i + 1 + (braced ? 1 : 0)
                var group: Int? = nil
                while let d = digit(at: end) {
                    let next = (group ?? 0) * 10 + d
                    if next >= groupCount {
                        break
                    }
                    group = next
                    end += 1
                }
                let closed = !braced || (end < scalars.count && scalars[end] == "}")
                if let g = group, closed {
                    let r = match.range(at: g)
                    if r.location != NSNotFound {
                        out.append(source.substring(with: r))
                    }
                    i = end + (braced ? 1 : 0)
                    continue
                }
            }
            out.unicodeScalars.append(scalars[i])
            i += 1
        }
        return out
    }

    /// Runs Find & Replace + optional Transform on a single metadata struct, returning only changed fields.
    public static func evaluate(
        metadata: AudioMetadata,
        options: BatchFindReplaceOptions,
        deadline: Date? = nil
    ) -> Result<(metadata: AudioMetadata, diffs: [BatchFieldDiff], matches: Int), Error> {
        let compiledRegex: NSRegularExpression?
        switch compileFindRegex(options: options) {
        case .success(let re):
            compiledRegex = re
        case .failure(let err):
            return .failure(err)
        }

        var next = metadata
        var matchMap: [TagField: Int] = [:]
        var totalMatches = 0

        // 1. Find & Replace
        if let regex = compiledRegex {
            for field in options.scope.fields {
                if Task.isCancelled || (deadline != nil && Date() >= deadline!) {
                    return .failure(BatchRegexError.timedOut)
                }
                let current = next.value(for: field)
                let ns = current as NSString
                let range = NSRange(location: 0, length: ns.length)
                var count = 0
                var cursor = 0
                var built = String()
                var timedOut = false
                regex.enumerateMatches(in: current, options: [.reportProgress], range: range) { result, _, stop in
                    if Task.isCancelled || (deadline != nil && Date() >= deadline!) {
                        timedOut = true
                        stop.pointee = true
                        return
                    }
                    guard let match = result else { return }
                    if match.range.location > cursor {
                        built.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
                    }
                    if options.useRegex {
                        built.append(expandTemplate(options.replace, match: match, in: ns))
                    } else {
                        built.append(options.replace)
                    }
                    cursor = match.range.location + match.range.length
                    count += 1
                }
                if timedOut {
                    return .failure(BatchRegexError.timedOut)
                }
                if count > 0 {
                    if cursor < ns.length {
                        built.append(ns.substring(with: NSRange(location: cursor, length: ns.length - cursor)))
                    }
                    next.setValue(built, for: field)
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

    public static func canStagePreview(
        currentOptions: BatchFindReplaceOptions,
        previewOptions: BatchFindReplaceOptions?,
        preview: BatchFindReplacePreview,
        isComputing: Bool
    ) -> Bool {
        !isComputing
            && previewOptions == currentOptions
            && preview.regexError == nil
            && !preview.affectedTracks.isEmpty
    }

    public static func preview(
        tracks: [AudioTrack],
        options: BatchFindReplaceOptions,
        timeLimit: TimeInterval = 0.5
    ) -> BatchFindReplacePreview {
        if case .failure(let err) = compileFindRegex(options: options) {
            return BatchFindReplacePreview(
                regexError: err.localizedDescription,
                totalMatches: 0,
                affectedTracks: []
            )
        }

        let deadline = timeLimit > 0 ? Date().addingTimeInterval(timeLimit) : nil
        var affected: [BatchTrackDiff] = []
        var totalMatches = 0

        for track in tracks {
            if Task.isCancelled || (deadline != nil && Date() >= deadline!) {
                return BatchFindReplacePreview(
                    regexError: BatchRegexError.timedOut.localizedDescription,
                    totalMatches: 0,
                    affectedTracks: []
                )
            }
            switch evaluate(metadata: track.draft, options: options, deadline: deadline) {
            case .failure(let err):
                return BatchFindReplacePreview(
                    regexError: err.localizedDescription,
                    totalMatches: 0,
                    affectedTracks: []
                )
            case .success(let res):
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
        case .move: return String(localized: "Move")
        case .copy: return String(localized: "Copy")
        }
    }
}

public enum CollisionPolicy: String, CaseIterable, Identifiable, Sendable {
    case suffix = "suffix"
    case skip = "skip"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .suffix: return String(localized: "Add suffix (2)")
        case .skip: return String(localized: "Skip colliding")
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

        return escapeReservedName(cleaned)
    }

    /// Windows reserves these device names with any extension: `CON.live` is as unusable as `CON`.
    public static func escapeReservedName(_ name: String) -> String {
        let dotIndex = name.firstIndex(of: ".") ?? name.endIndex
        let stem = name[..<dotIndex]
        let trimmedStem = stem.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        if windowsReservedNames.contains(trimmedStem.uppercased()) {
            return "\(stem)_\(name[dotIndex...])"
        }
        return name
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
        var path = url.standardizedFileURL.path.lowercased()
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        var stA = stat()
        var stB = stat()
        guard stat(a.path, &stA) == 0, stat(b.path, &stB) == 0 else { return false }
        return stA.st_dev == stB.st_dev && stA.st_ino == stB.st_ino
    }

    public static func isCaseRename(from src: URL, to dest: URL) -> Bool {
        let srcStd = src.standardizedFileURL
        let destStd = dest.standardizedFileURL
        guard srcStd.path != destStd.path else { return false }
        guard srcStd.path.lowercased() == destStd.path.lowercased() else { return false }
        return isSameFile(srcStd, destStd)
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
            let caseRename = destURL.lastPathComponent != srcURL.lastPathComponent
                && isCaseRename(from: srcURL, to: destURL)
            if initialKey == srcKey && !caseRename {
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

            let collidesWithDisk = fileManager.fileExists(atPath: destURL.path) && !caseRename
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
                    var keepsName = false
                    while true {
                        let candidateName = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
                        let candidateURL = parentDir.appendingPathComponent(candidateName).standardizedFileURL
                        let candKey = normalizedKey(candidateURL)
                        keepsName = candKey == srcKey
                        if keepsName || (!claimedKeys.contains(candKey) && !fileManager.fileExists(atPath: candidateURL.path)) {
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
                            status: keepsName ? .unchanged : .collisionSuffix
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
        openedFolders: [URL] = [],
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

            let caseRename = isCaseRename(from: item.sourceURL, to: item.destinationURL)
            if caseRename && mode == .copy {
                // Copying a file onto itself on a case-insensitive filesystem would fail or destroy it
                skipped += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.sourceURL,
                        status: item.status,
                        ok: true,
                        movedOrCopied: false,
                        error: nil
                    )
                )
                continue
            }

            // Runtime safety guard: never overwrite an existing file on disk
            if fileManager.fileExists(atPath: item.destinationURL.path) && !caseRename {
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
                failed += 1
                outcomes.append(
                    OrganizeExecutionOutcome(
                        id: item.id,
                        sourceURL: item.sourceURL,
                        destinationURL: item.destinationURL,
                        status: item.status,
                        ok: false,
                        movedOrCopied: false,
                        error: "Destination file already exists"
                    )
                )
                continue
            }

            do {
                let destDir = item.destinationURL.deletingLastPathComponent()
                try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

                switch mode {
                case .move:
                    try moveFile(from: item.sourceURL, to: item.destinationURL, fileManager: fileManager)
                    sourceParents.insert(item.sourceURL.deletingLastPathComponent().standardizedFileURL)
                case .copy:
                    try copyFile(from: item.sourceURL, to: item.destinationURL, fileManager: fileManager)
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
                openedFolders: openedFolders,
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

    private static let systemJunkFiles: Set<String> = [".ds_store", "thumbs.db", "desktop.ini"]

    static func renameExclusive(from src: URL, to dest: URL, fileManager: FileManager) -> Int32 {
        let rc = src.path.withCString { srcPtr in
            dest.path.withCString { destPtr in
                renamex_np(srcPtr, destPtr, UInt32(RENAME_EXCL))
            }
        }
        if rc == 0 { return 0 }
        let err = errno
        if err == ENOTSUP {
            if fileManager.fileExists(atPath: dest.path) {
                return EEXIST
            }
            let fallbackRc = src.path.withCString { srcPtr in
                dest.path.withCString { destPtr in
                    Darwin.rename(srcPtr, destPtr)
                }
            }
            return fallbackRc == 0 ? 0 : errno
        }
        return err
    }

    /// Moves a file safely. Falls back to copy-then-remove only on EXDEV (cross-volume).
    /// On any failure the source remains intact and no partial/duplicate file is left at `dest`.
    public static func moveFile(
        from src: URL,
        to dest: URL,
        fileManager: FileManager = .default
    ) throws {
        if isCaseRename(from: src, to: dest) {
            let rc = src.path.withCString { srcPtr in
                dest.path.withCString { destPtr in
                    Darwin.rename(srcPtr, destPtr)
                }
            }
            if rc == 0 { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let err = renameExclusive(from: src, to: dest, fileManager: fileManager)
        if err == 0 { return }
        if err == EXDEV {
            try copyThenRemove(from: src, to: dest, fileManager: fileManager)
            return
        }
        throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
    }

    /// Copies through a temporary file, verifies size and flushes to disk, then removes source.
    /// If removing the source fails, removes the destination copy so no duplicate is left behind.
    public static func copyThenRemove(
        from src: URL,
        to dest: URL,
        fileManager: FileManager = .default
    ) throws {
        let srcWasImmutable = ((try? fileManager.attributesOfItem(atPath: src.path)[.immutable]) as? NSNumber)?.boolValue ?? false
        try copyFile(from: src, to: dest, fileManager: fileManager, preserveImmutable: false)
        do {
            try fileManager.removeItem(at: src)
        } catch {
            try? fileManager.removeItem(at: dest)
            throw error
        }
        if srcWasImmutable {
            try? fileManager.setAttributes([.immutable: true], ofItemAtPath: dest.path)
        }
    }

    /// Copies via a temporary sibling file so an interrupted copy never appears at `dest`.
    public static func copyFile(
        from src: URL,
        to dest: URL,
        fileManager: FileManager = .default,
        preserveImmutable: Bool = true
    ) throws {
        let folder = dest.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".tagcraft-\(UUID().uuidString).tmp")
        do {
            let srcAttrs = try fileManager.attributesOfItem(atPath: src.path)
            let wasImmutable = (srcAttrs[.immutable] as? NSNumber)?.boolValue ?? false
            guard let expectedSize = (srcAttrs[.size] as? NSNumber)?.uint64Value else {
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(EIO),
                    userInfo: [NSLocalizedDescriptionKey: "Failed to read source file size"]
                )
            }
            try fileManager.copyItem(at: src, to: temp)
            let tempAttrs = try fileManager.attributesOfItem(atPath: temp.path)
            let tempIsImmutable = (tempAttrs[.immutable] as? NSNumber)?.boolValue ?? false
            if wasImmutable || tempIsImmutable {
                try fileManager.setAttributes([.immutable: false], ofItemAtPath: temp.path)
            }
            let copiedSize = (tempAttrs[.size] as? NSNumber)?.uint64Value
            guard copiedSize == expectedSize else {
                throw NSError(
                    domain: NSPOSIXErrorDomain,
                    code: Int(EIO),
                    userInfo: [NSLocalizedDescriptionKey: "The copy is incomplete"]
                )
            }
            try AtomicFileWriter.syncToDisk(temp)
            let err = renameExclusive(from: temp, to: dest, fileManager: fileManager)
            if err != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
            if preserveImmutable && wasImmutable {
                try? fileManager.setAttributes([.immutable: true], ofItemAtPath: dest.path)
            }
        } catch {
            try? fileManager.setAttributes([.immutable: false], ofItemAtPath: temp.path)
            try? fileManager.removeItem(at: temp)
            throw error
        }
    }

    /// Removes a folder only if it is empty or contains solely system junk files
    /// (`.DS_Store`, `Thumbs.db`, `desktop.ini`). Uses non-recursive `rmdir`.
    public static func removeEmptyFolder(
        at url: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: url.path) else {
            return false
        }
        var junkNames: [String] = []
        for name in entries {
            if systemJunkFiles.contains(name.lowercased()) {
                junkNames.append(name)
            } else {
                return false
            }
        }
        for name in junkNames {
            do {
                try fileManager.removeItem(at: url.appendingPathComponent(name))
            } catch {
                return false
            }
        }
        return url.path.withCString { Darwin.rmdir($0) == 0 }
    }

    /// Removes source folders without user files. Inside an opened folder, empty parent folders
    /// are pruned up to (but never including) the opened folder itself; outside opened folders,
    /// only the immediate folder of a moved file is removed. The destination root is always kept.
    public static func pruneEmptyDirectories(
        startingFrom directories: Set<URL>,
        stopAt protectedRoot: URL,
        openedFolders: [URL] = [],
        fileManager: FileManager = .default
    ) -> Int {
        var protectedKeys = Set(openedFolders.map { normalizedKey($0) })
        protectedKeys.insert(normalizedKey(protectedRoot))
        let openedKeys = openedFolders.map { normalizedKey($0) }

        let sorted = directories.sorted {
            $0.standardizedFileURL.pathComponents.count > $1.standardizedFileURL.pathComponents.count
        }
        var removedCount = 0

        for startDir in sorted {
            let startURL = startDir.standardizedFileURL
            let startKey = normalizedKey(startURL)
            let isInsideOpened = openedKeys.contains { rootKey in
                let prefix = rootKey.hasSuffix("/") ? rootKey : rootKey + "/"
                return startKey == rootKey || startKey.hasPrefix(prefix)
            }

            var current = startURL
            while current.pathComponents.count > 1 {
                let key = normalizedKey(current)
                if protectedKeys.contains(key) || !removeEmptyFolder(at: current, fileManager: fileManager) {
                    break
                }
                removedCount += 1
                if !isInsideOpened {
                    break
                }
                current = current.deletingLastPathComponent().standardizedFileURL
            }
        }

        return removedCount
    }
}

// MARK: - 3b. Rename Folders In-Place

public enum FolderRenameStatus: Equatable, Sendable {
    case ready
    case unchanged
    case collisionSuffix
    case collisionSkip
    /// A drive, the home folder or another folder that must keep its name
    case protected
    /// The template uses %album%, but no album holds the majority of the tracks
    case mixedAlbums
    case emptyName
    case missing

    public var willRename: Bool { self == .ready || self == .collisionSuffix }
}

public struct FolderRenameItem: Identifiable, Equatable, Sendable {
    public var id: String { sourceURL.path }
    public let sourceURL: URL
    public let destinationURL: URL
    /// Loaded tracks inside the folder, subfolders included
    public let trackCount: Int
    public let status: FolderRenameStatus

    public var oldName: String { sourceURL.lastPathComponent }
    public var newName: String { destinationURL.lastPathComponent }
    public var parentPath: String { sourceURL.deletingLastPathComponent().path }
}

public struct FolderRenameOutcome: Identifiable, Equatable, Sendable {
    public var id: String { item.id }
    public let item: FolderRenameItem
    public let ok: Bool
    public let renamed: Bool
    public let error: String?
}

public struct FolderRenameSummary: Equatable, Sendable {
    public let outcomes: [FolderRenameOutcome]
    public let renamedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    /// New location of every loaded track that moved with its folder
    public let trackURLs: [UUID: URL]
    public let openedFolders: [URL]
}

public enum FolderRenameEngine {
    public static let presets: [FilenamePatternPreset] = [
        FilenamePatternPreset(pattern: "%albumartist% - %album% (%year%)", description: "Album Artist - Album (Year)"),
        FilenamePatternPreset(pattern: "%year% - %album%", description: "Year - Album"),
        FilenamePatternPreset(pattern: "%albumartist% - %album%", description: "Album Artist - Album"),
        FilenamePatternPreset(pattern: "[%year%] %albumartist% - %album%", description: "[Year] Album Artist - Album")
    ]

    /// Longest folder name in UTF-8 bytes, leaving room for a " (2)" suffix within the 255 of the file system
    private static let maxNameBytes = 240
    private static let emptyToken = "\u{1}"
    private static let tokenRegex = try! NSRegularExpression(
        pattern: #"%(albumartist|artist|album|year|genre|disc)%"#, options: [.caseInsensitive])

    // MARK: Tags of a folder

    /// The distinct non-empty values, most frequent first; letter case does not make a difference
    private static func ranked(_ values: [String]) -> [(value: String, count: Int)] {
        var order: [String] = []
        var found: [String: (value: String, count: Int)] = [:]
        for value in values.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !value.isEmpty {
            let key = value.lowercased()
            if found[key] == nil { order.append(key) }
            found[key, default: (value, 0)].count += 1
        }
        // The first value wins a tie
        return order.enumerated()
            .sorted { (found[$0.element]!.count, $1.offset) > (found[$1.element]!.count, $0.offset) }
            .map { found[$0.element]! }
    }

    private static func majority(_ values: [(value: String, count: Int)]) -> String? {
        let total = values.reduce(0) { $0 + $1.count }
        guard let first = values.first, values.count == 1 || first.count * 2 > total else { return nil }
        return first.value
    }

    /// `nil` when the template needs an album and the folder holds several without a main one
    private static func tokenValues(for tracks: [AudioTrack], template: String) -> [String: String]? {
        let artists = ranked(tracks.map(\.draft.artist))
        let albumArtists = ranked(tracks.map(\.draft.albumArtist))
        let albums = ranked(tracks.map(\.draft.album))
        if albums.count > 1 && majority(albums) == nil && template.lowercased().contains("%album%") {
            return nil
        }

        let artist: String
        switch artists.count {
        case 0: artist = "Unknown Artist"
        case 1: artist = artists[0].value
        default: artist = "Various Artists"
        }

        let albumArtist: String
        if albumArtists.count == 1 && (artists.isEmpty || albumArtists[0].count * 2 > tracks.count) {
            albumArtist = albumArtists[0].value
        } else if artists.isEmpty && albumArtists.count > 1 {
            albumArtist = "Various Artists"
        } else {
            albumArtist = artist
        }

        let discs = ranked(tracks.map { track in
            let raw = track.draft.discNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            if let number = Int(raw), number > 0 { return "\(number)" }
            return raw
        })

        return [
            "%albumartist%": albumArtist,
            "%artist%": artist,
            "%album%": majority(albums) ?? albums.first?.value ?? "Unknown Album",
            "%year%": majority(ranked(tracks.map { ID3Codec.extractYear($0.draft.year) })) ?? "",
            "%genre%": majority(ranked(tracks.map(\.draft.genre))) ?? "",
            "%disc%": discs.count == 1 ? discs[0].value : ""
        ]
    }

    // MARK: Folder name

    /// One safe path component: separators in the template or in tags never create another folder
    private static func folderName(template: String, values: [String: String]) -> String {
        let ns = template as NSString
        var expanded = ""
        var cursor = 0
        for match in tokenRegex.matches(in: template, range: NSRange(location: 0, length: ns.length)) {
            expanded += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let raw = values[ns.substring(with: match.range).lowercased()] ?? ""
            let value = String(String.UnicodeScalarView(raw.unicodeScalars.map { $0.value < 0x20 ? " " : $0 }))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            expanded += value.isEmpty ? emptyToken : value
            cursor = match.range.location + match.range.length
        }
        expanded += ns.substring(from: cursor)

        // Brackets that only held empty tags go with them; brackets inside a tag stay
        expanded = expanded
            .replacingOccurrences(
                of: #"[\(\[\{]\s*(?:\x{1}[\s\-–—_,.]*)+[\)\]\}]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: emptyToken, with: "")

        var name = FileOrganizerEngine.sanitizePathComponent(expanded)
        if name.utf8.count > maxNameBytes {
            while name.utf8.count > maxNameBytes { name.removeLast() }
            name = FileOrganizerEngine.sanitizePathComponent(name)
        }
        return name
    }

    // MARK: Safety

    private static func key(_ path: String) -> String { path.lowercased() }

    private static func isSameEntry(_ a: String, _ b: String) -> Bool {
        a == b || (key(a) == key(b) && FileOrganizerEngine.isSameFile(
            URL(fileURLWithPath: a), URL(fileURLWithPath: b)))
    }

    /// Whether `path` lies somewhere below `folder`
    public static func isPath(_ path: URL, inside folder: URL) -> Bool {
        let parts = path.standardizedFileURL.pathComponents
        let folderParts = folder.standardizedFileURL.pathComponents
        guard parts.count > folderParts.count else { return false }
        return isSameEntry(
            NSString.path(withComponents: Array(parts.prefix(folderParts.count))),
            NSString.path(withComponents: folderParts))
    }

    public static func isProtectedFolder(
        _ folder: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Bool {
        let folder = folder.standardizedFileURL
        let parts = folder.pathComponents
        // "/", "/Users", "/Volumes" and every "/Volumes/<disk>"
        if parts.count <= 2 || (parts.count == 3 && parts[1] == "Volumes") { return true }

        var own = stat()
        var parent = stat()
        if lstat(folder.path, &own) == 0,
           lstat(folder.deletingLastPathComponent().path, &parent) == 0,
           own.st_dev != parent.st_dev {
            return true
        }

        let home = homeDirectory.standardizedFileURL
        var protected = [
            "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "OneDrive", "Pictures",
            "Public", "Videos"
        ]
            .map { home.appendingPathComponent($0) }
        var ancestor = home
        while ancestor.pathComponents.count > 1 {
            protected.append(ancestor)
            ancestor = ancestor.deletingLastPathComponent()
        }
        return protected.contains {
            key($0.path) == key(folder.path) || FileOrganizerEngine.isSameFile($0, folder)
        }
    }

    // MARK: Preview

    /// One item per folder that holds a track of `selectedIDs` (`nil`: of the whole list).
    /// The name comes from all loaded tracks lying directly in that folder.
    public static func preview(
        tracks: [AudioTrack],
        selectedIDs: Set<UUID>? = nil,
        template: String,
        collisionPolicy: CollisionPolicy,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> [FolderRenameItem] {
        // Standardizing reads the disk, so do it once per parent folder
        var parentCache: [String: URL] = [:]
        let parents: [URL] = tracks.map { track in
            let raw = track.url.deletingLastPathComponent()
            if let cached = parentCache[raw.path] { return cached }
            let standard = raw.standardizedFileURL
            parentCache[raw.path] = standard
            return standard
        }

        var folders: [URL] = []
        var folderIndex: [String: [Int]] = [:]
        func indexOfFolder(_ path: String) -> Int? {
            folderIndex[key(path)]?.first { isSameEntry(folders[$0].path, path) }
        }
        for (track, parent) in zip(tracks, parents) where selectedIDs?.contains(track.id) ?? true {
            if indexOfFolder(parent.path) == nil {
                folderIndex[key(parent.path), default: []].append(folders.count)
                folders.append(parent)
            }
        }

        // Every loaded track counts for its own folder and for the listed folders above it
        var direct = [[AudioTrack]](repeating: [], count: folders.count)
        var counts = [Int](repeating: 0, count: folders.count)
        var ancestorCache: [String: [(index: Int, isParent: Bool)]] = [:]
        for (track, parent) in zip(tracks, parents) {
            let hits: [(index: Int, isParent: Bool)]
            if let cached = ancestorCache[parent.path] {
                hits = cached
            } else {
                var found: [(index: Int, isParent: Bool)] = []
                var path = parent.path
                while true {
                    if let index = indexOfFolder(path) { found.append((index, path == parent.path)) }
                    let up = (path as NSString).deletingLastPathComponent
                    if up == path || up.isEmpty { break }
                    path = up
                }
                ancestorCache[parent.path] = found
                hits = found
            }
            for hit in hits {
                counts[hit.index] += 1
                if hit.isParent { direct[hit.index].append(track) }
            }
        }

        var claimed = Set<String>()
        var items: [FolderRenameItem] = []
        items.reserveCapacity(folders.count)

        for (folderNumber, folder) in folders.enumerated() {
            let count = counts[folderNumber]
            func item(_ status: FolderRenameStatus, _ destination: URL? = nil) {
                items.append(FolderRenameItem(
                    sourceURL: folder, destinationURL: destination ?? folder, trackCount: count, status: status))
            }

            var isDirectory: ObjCBool = false
            if isProtectedFolder(folder, homeDirectory: homeDirectory) {
                item(.protected)
                continue
            }
            guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                item(.missing)
                continue
            }
            guard let values = tokenValues(for: direct[folderNumber], template: template) else {
                item(.mixedAlbums)
                continue
            }
            let name = folderName(template: template, values: values)
            if name.isEmpty {
                item(.emptyName)
                continue
            }

            let oldName = folder.lastPathComponent
            let parent = folder.deletingLastPathComponent()
            func url(_ component: String) -> URL {
                parent.appendingPathComponent(component, isDirectory: false)
            }
            func isFree(_ component: String) -> Bool {
                let candidate = url(component)
                if claimed.contains(key(candidate.path)) { return false }
                if isSameEntry(candidate.path, folder.path) { return true }
                // Also finds dangling links, which `fileExists` does not see
                return (try? fileManager.attributesOfItem(atPath: candidate.path)) == nil
            }

            // Swift compares composed and decomposed letters as equal: such a folder keeps its name
            if name == oldName {
                claimed.insert(key(folder.path))
                item(.unchanged)
            } else if isFree(name) {
                claimed.insert(key(url(name).path))
                item(.ready, url(name))
            } else if collisionPolicy == .skip {
                item(.collisionSkip, url(name))
            } else {
                var suffix = 2
                while "\(name) (\(suffix))" != oldName && !isFree("\(name) (\(suffix))") { suffix += 1 }
                let resolved = "\(name) (\(suffix))"
                claimed.insert(key(url(resolved).path))
                if resolved == oldName {
                    item(.unchanged)
                } else {
                    item(.collisionSuffix, url(resolved))
                }
            }
        }
        return items
    }

    // MARK: Execute

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private static func renameFolder(from src: URL, to dest: URL, fileManager: FileManager) throws {
        guard FileOrganizerEngine.isCaseRename(from: src, to: dest) else {
            let err = FileOrganizerEngine.renameExclusive(from: src, to: dest, fileManager: fileManager)
            if err != 0 { throw posixError(err) }
            return
        }
        // Only the letter case differs: go through another name in the same parent
        let temp = src.deletingLastPathComponent()
            .appendingPathComponent("tagcraft-rename-\(UUID().uuidString.prefix(8))", isDirectory: false)
        let first = FileOrganizerEngine.renameExclusive(from: src, to: temp, fileManager: fileManager)
        if first != 0 { throw posixError(first) }
        let second = FileOrganizerEngine.renameExclusive(from: temp, to: dest, fileManager: fileManager)
        if second != 0 {
            _ = FileOrganizerEngine.renameExclusive(from: temp, to: src, fileManager: fileManager)
            throw posixError(second)
        }
    }

    public static func execute(
        tracks: [AudioTrack],
        selectedIDs: Set<UUID>? = nil,
        template: String,
        collisionPolicy: CollisionPolicy,
        openedFolders: [URL] = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default
    ) -> FolderRenameSummary {
        let plan = preview(
            tracks: tracks, selectedIDs: selectedIDs, template: template,
            collisionPolicy: collisionPolicy, homeDirectory: homeDirectory, fileManager: fileManager)

        // Which renames carry which path; decided while the old folders still exist
        let paths = tracks.map(\.url) + openedFolders
        let partsList = paths.map { $0.standardizedFileURL.pathComponents }
        var carriedBy = [[Int]](repeating: [], count: paths.count)
        var known: [String: Bool] = [:]
        for (planIndex, item) in plan.enumerated() where item.status.willRename {
            let depth = item.sourceURL.pathComponents.count
            for (index, parts) in partsList.enumerated() where parts.count >= depth {
                // A track is inside a folder; an opened folder may be that folder itself
                if index < tracks.count && parts.count == depth { continue }
                let prefix = NSString.path(withComponents: Array(parts.prefix(depth)))
                let cacheKey = "\(planIndex)\u{0}\(prefix)"
                let matches = known[cacheKey] ?? isSameEntry(prefix, item.sourceURL.path)
                known[cacheKey] = matches
                if matches { carriedBy[index].append(planIndex) }
            }
        }

        // Deepest folders first, so renaming a parent never breaks the path of a child
        let order = plan.indices.sorted {
            let a = plan[$0].sourceURL.pathComponents.count
            let b = plan[$1].sourceURL.pathComponents.count
            return a != b ? a > b : $0 < $1
        }

        var outcomes: [FolderRenameOutcome] = []
        var succeeded = Set<Int>()
        var skipped = 0
        var failed = 0
        for index in order {
            let item = plan[index]
            guard item.status.willRename else {
                skipped += 1
                outcomes.append(FolderRenameOutcome(item: item, ok: true, renamed: false, error: nil))
                continue
            }
            do {
                try renameFolder(from: item.sourceURL, to: item.destinationURL, fileManager: fileManager)
                succeeded.insert(index)
                outcomes.append(FolderRenameOutcome(item: item, ok: true, renamed: true, error: nil))
            } catch {
                failed += 1
                outcomes.append(FolderRenameOutcome(
                    item: item, ok: false, renamed: false, error: error.localizedDescription))
            }
        }

        var relocated: [URL?] = Array(repeating: nil, count: paths.count)
        for index in paths.indices {
            let applied = carriedBy[index].filter(succeeded.contains)
            guard !applied.isEmpty else { continue }
            var parts = partsList[index]
            for planIndex in applied {
                parts[plan[planIndex].sourceURL.pathComponents.count - 1] = plan[planIndex].newName
            }
            relocated[index] = URL(fileURLWithPath: NSString.path(withComponents: parts))
        }

        var trackURLs: [UUID: URL] = [:]
        for (index, track) in tracks.enumerated() {
            if let url = relocated[index] { trackURLs[track.id] = url }
        }
        let newOpened = openedFolders.enumerated().map { relocated[tracks.count + $0.offset] ?? $0.element }

        return FolderRenameSummary(
            outcomes: outcomes,
            renamedCount: succeeded.count,
            skippedCount: skipped,
            failedCount: failed,
            trackURLs: trackURLs,
            openedFolders: newOpened)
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
        case .csv: return String(localized: "CSV (RFC 4180)")
        case .m3u8: return String(localized: "M3U8 Playlist (UTF-8)")
        case .txt: return String(localized: "TXT Tracklist")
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

    /// File content of an export. Excel needs a UTF-8 BOM to recognise CSV files.
    public static func exportFileContent(tracks: [AudioTrack], format: TracklistExportFormat) -> String {
        let content = export(tracks: tracks, format: format)
        return format == .csv ? "\u{FEFF}" + content : content
    }

    /// M3U8 and TXT hold one entry per line, so line breaks inside tags must not start a new entry.
    public static func singleLine(_ text: String) -> String {
        text.unicodeScalars
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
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
            lines.append("#EXTINF:\(secs),\(singleLine(label))")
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
                lines.append("\(num). \(singleLine(title))")
            } else {
                lines.append("\(num). \(singleLine(artist)) - \(singleLine(title))")
            }
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    public static func escapeCSVField(_ field: String) -> String {
        let needsQuoting = field.unicodeScalars.contains { scalar in
            scalar == "," || scalar == "\"" || scalar == "\n" || scalar == "\r"
        }
        if needsQuoting {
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
