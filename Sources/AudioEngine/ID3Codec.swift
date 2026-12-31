import Foundation

public enum ID3Codec {
    public static let id3v1Genres: [String] = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
        "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock",
        "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
        "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
        "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
        "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
        "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic",
        "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40",
        "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave",
        "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk",
        "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock", "Folk",
        "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival",
        "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock",
        "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
        "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony",
        "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam", "Club", "Tango", "Samba",
        "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle", "Duet", "Punk Rock",
        "Drum Solo", "A capella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass", "Club-House",
        "Hardcore", "Terror", "Indie", "BritPop", "Negerpunk", "Polsk Punk", "Beat",
        "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian",
        "Christian Rock", "Merengue", "Salsa", "Thrash Metal", "Anime", "JPop", "Synthpop"
    ]

    // MARK: - Raw Tag Model

    /// One frame exactly as it is stored on disk. Untouched frames are written back byte for byte.
    private struct RawFrame {
        var id: String
        /// Four ID bytes as stored (three-letter v2.2 IDs are upgraded while parsing)
        var idBytes: [UInt8]
        var flags: (UInt8, UInt8)
        var body: Data
    }

    private struct RawTag {
        /// Version the tag is written back with (v2.2 tags are upgraded to v2.3)
        var major: UInt8
        var frames: [RawFrame]
        /// Set when part of the tag could not be understood. Reading may continue, writing must not.
        var problem: String?
    }

    // MARK: - Reading

    public static func read(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var meta = parseID3v2(from: data) ?? AudioMetadata()
        if meta.title.isEmpty && meta.artist.isEmpty && meta.album.isEmpty {
            if let v1 = parseID3v1(from: data) {
                let v2Comment = meta.comment
                meta = meta.merged(with: v1, overwriteExisting: false, includeArtwork: false)
                meta.comment = v2Comment.isEmpty ? v1.comment : v2Comment
            }
        }
        return meta
    }

    public static func parseID3v2(from data: Data) -> AudioMetadata? {
        guard let tag = parseRawTag(from: data) else { return nil }
        var meta = AudioMetadata()
        var titles: [String] = []
        var artists: [String] = []
        var albums: [String] = []
        var albumArtists: [String] = []
        var genres: [String] = []
        var composers: [String] = []
        var isrcs: [String] = []
        var labels: [String] = []

        for frame in tag.frames {
            guard let body = decodedBody(of: frame, major: tag.major) else { continue }
            switch frame.id {
            case "TIT2": titles.append(contentsOf: textValues(body))
            case "TPE1": artists.append(contentsOf: textValues(body))
            case "TALB": albums.append(contentsOf: textValues(body))
            case "TPE2": albumArtists.append(contentsOf: textValues(body))
            case "TDRC", "TYER":
                if meta.year.isEmpty || frame.id == "TDRC" {
                    meta.year = extractYear(decodeTextFrame(body))
                }
            case "TCON":
                genres.append(contentsOf: textValues(body).map(decodeGenre))
            case "TRCK": (meta.trackNumber, meta.trackTotal) = splitSlashPair(decodeTextFrame(body))
            case "TPOS": (meta.discNumber, meta.discTotal) = splitSlashPair(decodeTextFrame(body))
            case "TBPM": meta.bpm = decodeTextFrame(body)
            case "TCOM": composers.append(contentsOf: textValues(body))
            case "TSRC": isrcs.append(contentsOf: textValues(body))
            case "TPUB": labels.append(contentsOf: textValues(body))
            case "TXXX":
                if let (desc, val) = decodeTXXXFrame(body) {
                    let upper = desc.uppercased()
                    if upper == "CATALOGNUMBER" || upper == "CATALOG NUMBER" {
                        meta.catalogNumber = val
                    }
                }
            default: break
            }
        }

        if !titles.isEmpty { meta.title = joinMultiValue(titles) }
        if !artists.isEmpty { meta.artist = joinMultiValue(artists) }
        if !albums.isEmpty { meta.album = joinMultiValue(albums) }
        if !albumArtists.isEmpty { meta.albumArtist = joinMultiValue(albumArtists) }
        if !genres.isEmpty { meta.genre = joinMultiValue(genres) }
        if !composers.isEmpty { meta.composer = joinMultiValue(composers) }
        if !isrcs.isEmpty { meta.isrc = joinMultiValue(isrcs) }
        if !labels.isEmpty { meta.label = joinMultiValue(labels) }

        if let idx = displayedCommentIndex(in: tag), let body = decodedBody(of: tag.frames[idx], major: tag.major) {
            meta.comment = decodeCommentFrame(body)
        }
        if let idx = displayedLyricsIndex(in: tag), let body = decodedBody(of: tag.frames[idx], major: tag.major) {
            meta.lyrics = decodeCommentFrame(body) // USLT has the layout of COMM
        }
        if let idx = displayedPictureIndex(in: tag), let body = decodedBody(of: tag.frames[idx], major: tag.major) {
            meta.artwork = decodeAPICFrame(body)?.1
        }
        return meta
    }

    /// Splits a tag into raw frames. Returns nil when `data` does not start with an ID3v2 header.
    private static func parseRawTag(from data: Data) -> RawTag? {
        guard data.count >= 10 else { return nil }
        let header = [UInt8](data.prefix(10))
        guard header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { return nil } // "ID3"
        let major = header[3]
        guard (2...4).contains(major) else {
            return RawTag(major: 3, frames: [], problem: "Unknown ID3v2 version 2.\(major)")
        }

        var tag = RawTag(major: major == 4 ? 4 : 3, frames: [], problem: nil)
        let flags = header[5]
        let tagSize = decodeSyncsafe(header[6], header[7], header[8], header[9])
        if 10 + tagSize > data.count { tag.problem = "ID3 tag is larger than the file" }
        var payload = [UInt8](data.subdata(in: 10..<min(10 + tagSize, data.count)))

        let globalUnsync = (flags & 0x80) != 0
        if globalUnsync && major < 4 { payload = [UInt8](removeUnsync(Data(payload))) }
        if major == 2 && (flags & 0x40) != 0 {
            tag.problem = "Compressed ID3v2.2 tag"
            return tag
        }

        var cursor = 0
        if major > 2 && (flags & 0x40) != 0 && payload.count >= 4 {
            let extSize = major == 3
                ? 4 + decodeBigEndian32(payload[0], payload[1], payload[2], payload[3])
                : decodeSyncsafe(payload[0], payload[1], payload[2], payload[3])
            if extSize > payload.count { tag.problem = "Broken ID3 extended header" }
            cursor = min(payload.count, extSize)
        }

        let idLength = major == 2 ? 3 : 4
        let headerLength = major == 2 ? 6 : 10

        while cursor < payload.count {
            if payload[cursor] == 0 {
                if payload[cursor...].contains(where: { $0 != 0 }) {
                    tag.problem = tag.problem ?? "Unexpected data inside ID3 padding"
                }
                break
            }
            guard cursor + headerLength <= payload.count,
                  isFrameID(payload[cursor..<(cursor + idLength)])
            else {
                tag.problem = tag.problem ?? "Broken ID3 frame header"
                break
            }

            var idBytes = Array(payload[cursor..<(cursor + idLength)])
            var size: Int
            var frameFlags: (UInt8, UInt8) = (0, 0)
            if major == 2 {
                size = (Int(payload[cursor + 3]) << 16) | (Int(payload[cursor + 4]) << 8) | Int(payload[cursor + 5])
            } else {
                let b = Array(payload[(cursor + 4)..<(cursor + 8)])
                size = decodeBigEndian32(b[0], b[1], b[2], b[3])
                if major == 4 && !b.contains(where: { $0 > 0x7F }) {
                    // Old iTunes versions stored plain sizes in v2.4 tags; use whichever lands on a frame boundary
                    let syncsafe = decodeSyncsafe(b[0], b[1], b[2], b[3])
                    let start = cursor + headerLength
                    if isFrameBoundary(start + syncsafe, in: payload) || !isFrameBoundary(start + size, in: payload) {
                        size = syncsafe
                    }
                }
                frameFlags = (payload[cursor + 8], payload[cursor + 9])
            }
            cursor += headerLength
            guard cursor + size <= payload.count else {
                tag.problem = tag.problem ?? "ID3 frame is larger than the tag"
                break
            }
            var body = Data(payload[cursor..<(cursor + size)])
            cursor += size

            if major == 2 {
                let oldID = String(decoding: idBytes, as: UTF8.self)
                guard let upgraded = v22FrameIDs[oldID] else {
                    tag.problem = tag.problem ?? "Unknown ID3v2.2 frame \(oldID)"
                    continue
                }
                if oldID == "PIC" { body = upgradePICBody(body) }
                idBytes = Array(upgraded.utf8)
            } else if major == 4 && globalUnsync {
                // Unsynchronisation is recorded per frame, so the rewritten header can drop the global flag
                frameFlags.1 |= 0x02
            }
            tag.frames.append(RawFrame(
                id: String(decoding: idBytes, as: UTF8.self), idBytes: idBytes, flags: frameFlags, body: body
            ))
        }
        return tag
    }

    private static func isFrameID(_ bytes: ArraySlice<UInt8>) -> Bool {
        // iTunes pads three-letter IDs with a space or NUL in v2.3 tags
        for (i, b) in bytes.enumerated() {
            let alphanumeric = (0x41...0x5A).contains(b) || (0x30...0x39).contains(b)
            if !alphanumeric && !(i == 3 && (b == 0x20 || b == 0x00)) { return false }
        }
        return true
    }

    private static func isFrameBoundary(_ offset: Int, in payload: [UInt8]) -> Bool {
        if offset == payload.count { return true }
        guard offset < payload.count else { return false }
        if payload[offset] == 0 { return true }
        return offset + 10 <= payload.count && isFrameID(payload[offset..<(offset + 4)])
    }

    /// Frame content without per-frame transformations; nil when it is compressed or encrypted
    private static func decodedBody(of frame: RawFrame, major: UInt8) -> Data? {
        let f = frame.flags.1
        var body = frame.body
        if major == 4 {
            guard (f & 0x0C) == 0 else { return nil }
            let extra = ((f & 0x40) != 0 ? 1 : 0) + ((f & 0x01) != 0 ? 4 : 0)
            guard body.count >= extra else { return nil }
            body = body.subdata(in: extra..<body.count)
            if (f & 0x02) != 0 { body = removeUnsync(body) }
        } else {
            guard (f & 0xC0) == 0 else { return nil }
            if (f & 0x20) != 0 {
                guard !body.isEmpty else { return nil }
                body = body.subdata(in: 1..<body.count)
            }
        }
        return body
    }

    /// The comment shown in the UI: one without a description first, never iTunes technical data
    private static func displayedCommentIndex(in tag: RawTag) -> Int? {
        var fallback: Int?
        for (i, frame) in tag.frames.enumerated() where frame.id == "COMM" {
            guard let body = decodedBody(of: frame, major: tag.major), body.count > 4 else { continue }
            let description = commentDescription(body)
            if description.isEmpty { return i }
            if fallback == nil && !description.hasPrefix("iTun") { fallback = i }
        }
        return fallback
    }

    /// The lyrics shown in the UI: a frame without a description first, otherwise the first one with text
    private static func displayedLyricsIndex(in tag: RawTag) -> Int? {
        var fallback: Int?
        for (i, frame) in tag.frames.enumerated() where frame.id == "USLT" {
            guard let body = decodedBody(of: frame, major: tag.major), !decodeCommentFrame(body).isEmpty else { continue }
            if commentDescription(body).isEmpty { return i }
            fallback = fallback ?? i
        }
        return fallback
    }

    /// The picture shown in the UI: front cover first, then "other", then anything else
    private static func displayedPictureIndex(in tag: RawTag) -> Int? {
        var best: (index: Int, priority: Int)?
        for (i, frame) in tag.frames.enumerated() where frame.id == "APIC" {
            guard let body = decodedBody(of: frame, major: tag.major),
                  let (type, _) = decodeAPICFrame(body) else { continue }
            let priority = type == 3 ? 10 : (type == 0 ? 5 : 1)
            if priority > (best?.priority ?? -1) { best = (i, priority) }
        }
        return best?.index
    }

    // MARK: - Writing

    /// Applies only `changedFields` to an existing tag; every other frame is kept as it is.
    /// Without an existing tag a new v2.3 tag with all fields is created.
    public static func updatedTag(
        existing: Data?,
        metadata: AudioMetadata,
        changedFields: Set<TagField>
    ) throws -> Data {
        var tag = RawTag(major: 3, frames: [], problem: nil)
        var fields = Set(TagField.allCases)
        if let existing {
            guard let parsed = parseRawTag(from: existing) else {
                throw AudioTagError.corruptedFile("Broken ID3 tag, file left unchanged")
            }
            if let problem = parsed.problem {
                throw AudioTagError.corruptedFile("\(problem), file left unchanged")
            }
            tag = parsed
            fields = changedFields
        }
        let isV24 = tag.major == 4

        func replace(_ ids: Set<String>, with id: String, body: Data?) {
            let position = tag.frames.firstIndex { ids.contains($0.id) } ?? tag.frames.count
            tag.frames.removeAll { ids.contains($0.id) }
            guard let body else { return }
            let frame = RawFrame(id: id, idBytes: Array(id.utf8), flags: (0, 0), body: body)
            tag.frames.insert(frame, at: min(position, tag.frames.count))
        }

        func allTextValues(for ids: Set<String>) -> [String] {
            tag.frames
                .filter { ids.contains($0.id) }
                .compactMap { decodedBody(of: $0, major: tag.major) }
                .flatMap { textValues($0) }
        }

        func setText(_ id: String, _ value: String, replacing ids: Set<String>? = nil) {
            let ids = ids ?? [id]
            let oldCount = allTextValues(for: ids).count
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return replace(ids, with: id, body: nil) }
            // A field that held several values (across one or repeated frames) is shown joined; store it as several values again
            let values = oldCount > 1 ? splitMultiValue(trimmed) : [trimmed]
            guard !values.isEmpty else { return replace(ids, with: id, body: nil) }
            replace(ids, with: id, body: encodeTextPayload(values.joined(separator: "\0"), isV24: isV24))
        }

        if fields.contains(.title) { setText("TIT2", metadata.title) }
        if fields.contains(.artist) { setText("TPE1", metadata.artist) }
        if fields.contains(.album) { setText("TALB", metadata.album) }
        if fields.contains(.albumArtist) { setText("TPE2", metadata.albumArtist) }
        if fields.contains(.genre) { setText("TCON", metadata.genre) }
        if fields.contains(.bpm) { setText("TBPM", metadata.bpm) }
        if fields.contains(.composer) { setText("TCOM", metadata.composer) }
        if fields.contains(.isrc) { setText("TSRC", metadata.isrc) }
        if fields.contains(.label) { setText("TPUB", metadata.label) }
        if fields.contains(.catalogNumber) {
            let trimmed = metadata.catalogNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            let tagMajor = tag.major
            var insertPos: Int?
            for (i, frame) in tag.frames.enumerated() where frame.id == "TXXX" {
                if let body = decodedBody(of: frame, major: tagMajor),
                   let (desc, _) = decodeTXXXFrame(body) {
                    let upper = desc.uppercased()
                    if upper == "CATALOGNUMBER" || upper == "CATALOG NUMBER" {
                        insertPos = i
                        break
                    }
                }
            }
            tag.frames.removeAll { frame in
                guard frame.id == "TXXX",
                      let body = decodedBody(of: frame, major: tagMajor),
                      let (desc, _) = decodeTXXXFrame(body) else { return false }
                let upper = desc.uppercased()
                return upper == "CATALOGNUMBER" || upper == "CATALOG NUMBER"
            }
            if !trimmed.isEmpty {
                let body = encodeTXXXPayload(description: "CATALOGNUMBER", value: trimmed, isV24: isV24)
                let frame = RawFrame(id: "TXXX", idBytes: Array("TXXX".utf8), flags: (0, 0), body: body)
                tag.frames.insert(frame, at: insertPos ?? tag.frames.count)
            }
        }
        if fields.contains(.year) {
            setText(isV24 ? "TDRC" : "TYER", extractYear(metadata.year), replacing: ["TDRC", "TYER", "TDAT", "TIME"])
        }
        if !fields.isDisjoint(with: [.trackNumber, .trackTotal]) {
            setText("TRCK", joinSlashPair(metadata.trackNumber, metadata.trackTotal))
        }
        if !fields.isDisjoint(with: [.discNumber, .discTotal]) {
            setText("TPOS", joinSlashPair(metadata.discNumber, metadata.discTotal))
        }

        if fields.contains(.comment) {
            let trimmed = metadata.comment.trimmingCharacters(in: .whitespacesAndNewlines)
            let index = displayedCommentIndex(in: tag)
            var language = Data("eng".utf8)
            if let index, let body = decodedBody(of: tag.frames[index], major: tag.major) {
                language = body.subdata(in: 1..<4)
            }
            if let index { tag.frames.remove(at: index) }
            if !trimmed.isEmpty {
                let body = encodeCommentPayload(
                    trimmed, language: language, encoding: textEncoding(for: trimmed, isV24: isV24)
                )
                let frame = RawFrame(id: "COMM", idBytes: Array("COMM".utf8), flags: (0, 0), body: body)
                tag.frames.insert(frame, at: index ?? tag.frames.count)
            }
        }

        if fields.contains(.lyrics) {
            let trimmed = metadata.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                tag.frames.removeAll { $0.id == "USLT" }
            } else {
                // Lyrics in other languages stay; only the displayed ones are replaced
                let index = displayedLyricsIndex(in: tag)
                var language = Data("eng".utf8)
                if let index, let body = decodedBody(of: tag.frames[index], major: tag.major) {
                    language = body.subdata(in: 1..<4)
                }
                let body = encodeCommentPayload(trimmed, language: language, encoding: isV24 ? 0x03 : 0x01)
                let frame = RawFrame(id: "USLT", idBytes: Array("USLT".utf8), flags: (0, 0), body: body)
                if let index { tag.frames[index] = frame } else { tag.frames.append(frame) }
            }
        }

        if fields.contains(.artwork) {
            if let art = metadata.artwork?.normalizedForEmbedding() {
                let frame = RawFrame(id: "APIC", idBytes: Array("APIC".utf8), flags: (0, 0), body: encodeAPICPayload(art))
                if let index = displayedPictureIndex(in: tag) {
                    tag.frames[index] = frame
                } else {
                    tag.frames.append(frame)
                }
            } else {
                tag.frames.removeAll { $0.id == "APIC" }
            }
        }

        var body = Data()
        for frame in tag.frames {
            guard !isV24 || frame.body.count < 1 << 28 else {
                throw AudioTagError.writeFailed("ID3 frame \(frame.id) is too large")
            }
            body.append(contentsOf: frame.idBytes)
            body.append(contentsOf: isV24 ? encodeSyncsafe(frame.body.count) : encodeBigEndian32(frame.body.count))
            body.append(contentsOf: [frame.flags.0, frame.flags.1])
            body.append(frame.body)
        }
        body.append(Data(repeating: 0, count: 1024)) // padding
        guard body.count < 1 << 28 else {
            throw AudioTagError.writeFailed("ID3 tag exceeds the 256 MB format limit")
        }

        var output = Data(capacity: 10 + body.count)
        output.append(contentsOf: [0x49, 0x44, 0x33, tag.major, 0x00, 0x00]) // "ID3", no header flags
        output.append(contentsOf: encodeSyncsafe(body.count))
        output.append(body)
        return output
    }

    public static func writeMP3(metadata: AudioMetadata, changedFields: Set<TagField>, to url: URL) throws {
        let originalData = try Data(contentsOf: url, options: .mappedIfSafe)
        var audioStart = 0
        var existingTag: Data?

        if originalData.count >= 10,
           originalData[0] == 0x49, originalData[1] == 0x44, originalData[2] == 0x33 {
            let tagSize = decodeSyncsafe(originalData[6], originalData[7], originalData[8], originalData[9])
            let hasFooter = originalData[3] == 4 && (originalData[5] & 0x10) != 0
            audioStart = 10 + tagSize + (hasFooter ? 10 : 0)
            guard audioStart < originalData.count else {
                throw AudioTagError.corruptedFile("ID3 tag claims to be larger than the file, file left unchanged")
            }
            existingTag = originalData.subdata(in: 0..<(10 + tagSize))
        }
        guard containsMPEGAudio(originalData, from: audioStart) else {
            throw AudioTagError.corruptedFile("No MPEG audio found after the ID3 tag, file left unchanged")
        }

        var effectiveMetadata = metadata
        var effectiveChangedFields = changedFields
        let v2Meta = existingTag.flatMap { parseID3v2(from: $0) }
        let v1WasVisible = v2Meta == nil || (v2Meta!.title.isEmpty && v2Meta!.artist.isEmpty && v2Meta!.album.isEmpty)
        if v1WasVisible, let v1 = parseID3v1(from: originalData) {
            let id3v1Fields: [TagField] = [.title, .artist, .album, .year, .genre, .comment, .trackNumber]
            for field in id3v1Fields {
                let v2Value = v2Meta?.value(for: field) ?? ""
                let v1Value = v1.value(for: field)
                if v2Value.isEmpty && !v1Value.isEmpty {
                    effectiveChangedFields.insert(field)
                    if !changedFields.contains(field) && effectiveMetadata.value(for: field).isEmpty {
                        effectiveMetadata.setValue(v1Value, for: field)
                    }
                }
            }
        }

        let newTag = try updatedTag(existing: existingTag, metadata: effectiveMetadata, changedFields: effectiveChangedFields)
        var output = Data(capacity: newTag.count + originalData.count - audioStart)
        output.append(newTag)
        output.append(originalData.subdata(in: audioStart..<originalData.count))
        try AtomicFileWriter.write(output, to: url)
    }

    /// Looks for two consecutive MPEG frame headers near `start`
    private static func containsMPEGAudio(_ data: Data, from start: Int) -> Bool {
        let window = [UInt8](data.subdata(in: start..<min(data.count, start + (1 << 20))))
        guard window.count >= 4 else { return false }
        for i in 0..<(window.count - 3) {
            guard let length = mpegFrameLength(window, at: i) else { continue }
            let next = i + length
            // A single frame at the very end of the file has no successor to check
            if next + 4 > window.count || mpegFrameLength(window, at: next) != nil { return true }
        }
        return false
    }

    private static func mpegFrameLength(_ b: [UInt8], at i: Int) -> Int? {
        guard b[i] == 0xFF, (b[i + 1] & 0xE0) == 0xE0 else { return nil }
        let version = (b[i + 1] >> 3) & 0x03 // 0 = MPEG 2.5, 2 = MPEG 2, 3 = MPEG 1
        let layer = (b[i + 1] >> 1) & 0x03 // 1 = III, 2 = II, 3 = I
        let bitrateIndex = Int(b[i + 2] >> 4)
        let rateIndex = Int((b[i + 2] >> 2) & 0x03)
        guard version != 1, layer != 0, bitrateIndex != 0, bitrateIndex != 15, rateIndex != 3 else { return nil }

        let table: [Int]
        switch (version == 3, layer) {
        case (true, 3): table = [32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448]
        case (true, 2): table = [32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384]
        case (true, _): table = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        case (false, 3): table = [32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256]
        default: table = [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        }
        let bitrate = table[bitrateIndex - 1] * 1000
        let sampleRate = [44100, 48000, 32000][rateIndex] / (version == 3 ? 1 : (version == 2 ? 2 : 4))
        let padding = Int((b[i + 2] >> 1) & 0x01)
        if layer == 3 { return (12 * bitrate / sampleRate + padding) * 4 }
        let coefficient = (layer == 1 && version != 3) ? 72 : 144
        return coefficient * bitrate / sampleRate + padding
    }

    // MARK: - Helpers

    private static let multiValueSeparator = "; "

    /// Joins several values of one field for display
    public static func joinMultiValue(_ values: [String]) -> String {
        values.joined(separator: multiValueSeparator)
    }

    /// Reverses `joinMultiValue` when a field that held several values is edited
    public static func splitMultiValue(_ text: String) -> [String] {
        text.components(separatedBy: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func textValues(_ body: Data) -> [String] {
        guard body.count >= 2 else { return [] }
        return decodeString(body.subdata(in: 1..<body.count), encodingByte: body[0])
            .components(separatedBy: "\0")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines)) }
            .filter { !$0.isEmpty }
    }

    private static func encodeText(_ text: String, encoding: UInt8) -> Data {
        guard encoding == 0x01 else { return Data(text.utf8) }
        return Data([0xFF, 0xFE]) + (text.data(using: .utf16LittleEndian) ?? Data())
    }

    /// ASCII stays ISO-8859-1; anything else is UTF-8 in v2.4 and UTF-16 with BOM in v2.3
    private static func textEncoding(for text: String, isV24: Bool) -> UInt8 {
        text.utf8.allSatisfy { $0 < 0x80 } ? 0x00 : (isV24 ? 0x03 : 0x01)
    }

    private static func encodeTextPayload(_ text: String, isV24: Bool) -> Data {
        let encoding = textEncoding(for: text, isV24: isV24)
        return Data([encoding]) + encodeText(text, encoding: encoding)
    }

    private static func encodeCommentPayload(_ comment: String, language: Data, encoding: UInt8) -> Data {
        var payload = Data([encoding])
        payload.append(language)
        payload.append(contentsOf: encoding == 0x01 ? [0xFF, 0xFE, 0x00, 0x00] : [0x00]) // empty description
        payload.append(encodeText(comment, encoding: encoding))
        return payload
    }

    private static func commentDescription(_ body: Data) -> String {
        let isUTF16 = body[0] == 1 || body[0] == 2
        let rest = body.subdata(in: 4..<body.count)
        guard let end = findNullTerminator(in: rest, isUTF16: isUTF16) else { return "" }
        return decodeString(rest.subdata(in: 0..<end), encodingByte: body[0])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ID3v2.2 picture (three-letter format) to the v2.3 APIC layout (MIME type)
    private static func upgradePICBody(_ body: Data) -> Data {
        guard body.count > 5 else { return body }
        let format = String(decoding: body.subdata(in: 1..<4), as: UTF8.self).uppercased()
        let mime = format == "PNG" ? "image/png" : (format == "JPG" ? "image/jpeg" : "image/\(format.lowercased())")
        var result = Data([body[0]])
        result.append(Data(mime.utf8))
        result.append(0x00)
        result.append(body.subdata(in: 4..<body.count)) // picture type, description, image
        return result
    }

    private static let v22FrameIDs: [String: String] = [
        "BUF": "RBUF", "CNT": "PCNT", "COM": "COMM", "CRA": "AENC", "ETC": "ETCO", "GEO": "GEOB",
        "IPL": "IPLS", "MCI": "MCDI", "MLL": "MLLT", "PIC": "APIC", "POP": "POPM", "REV": "RVRB",
        "SLT": "SYLT", "STC": "SYTC", "TAL": "TALB", "TBP": "TBPM", "TCM": "TCOM", "TCO": "TCON",
        "TCP": "TCMP", "TCR": "TCOP", "TDA": "TDAT", "TDY": "TDLY", "TEN": "TENC", "TFT": "TFLT",
        "TIM": "TIME", "TKE": "TKEY", "TLA": "TLAN", "TLE": "TLEN", "TMT": "TMED", "TOA": "TOPE",
        "TOF": "TOFN", "TOL": "TOLY", "TOR": "TORY", "TOT": "TOAL", "TP1": "TPE1", "TP2": "TPE2",
        "TP3": "TPE3", "TP4": "TPE4", "TPA": "TPOS", "TPB": "TPUB", "TRC": "TSRC", "TRD": "TRDA",
        "TRK": "TRCK", "TS2": "TSO2", "TSA": "TSOA", "TSC": "TSOC", "TSI": "TSIZ", "TSP": "TSOP",
        "TSS": "TSSE", "TST": "TSOT", "TT1": "TIT1", "TT2": "TIT2", "TT3": "TIT3", "TXT": "TEXT",
        "TXX": "TXXX", "TYE": "TYER", "UFI": "UFID", "ULT": "USLT", "WAF": "WOAF", "WAR": "WOAR",
        "WAS": "WOAS", "WCM": "WCOM", "WCP": "WCOP", "WPB": "WPUB", "WXX": "WXXX"
    ]

    private static func encodeAPICPayload(_ artwork: ArtworkData) -> Data {
        var payload = Data(capacity: artwork.data.count + 32)
        payload.append(0x00) // ISO-8859-1 description
        payload.append(Data(artwork.mimeType.utf8))
        payload.append(0x00)
        payload.append(0x03) // Front Cover
        payload.append(0x00) // empty description
        payload.append(artwork.data)
        return payload
    }

    private static func decodeTextFrame(_ body: Data) -> String {
        joinMultiValue(textValues(body))
    }

    private static func decodeTXXXFrame(_ body: Data) -> (description: String, value: String)? {
        guard body.count >= 2 else { return nil }
        let encoding = body[0]
        let isUTF16 = encoding == 1 || encoding == 2
        let rest = body.subdata(in: 1..<body.count)
        guard let splitIdx = findNullTerminator(in: rest, isUTF16: isUTF16) else { return nil }
        let termLen = isUTF16 ? 2 : 1
        let desc = decodeString(rest.subdata(in: 0..<splitIdx), encodingByte: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        let valStart = min(rest.count, splitIdx + termLen)
        let val = decodeString(rest.subdata(in: valStart..<rest.count), encodingByte: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        return (desc, val)
    }

    private static func encodeTXXXPayload(description: String, value: String, isV24: Bool) -> Data {
        let encoding = textEncoding(for: description + value, isV24: isV24)
        var payload = Data([encoding])
        payload.append(encodeText(description, encoding: encoding))
        payload.append(contentsOf: (encoding == 0x01 || encoding == 0x02) ? [0x00, 0x00] : [0x00])
        payload.append(encodeText(value, encoding: encoding))
        return payload
    }

    private static func decodeCommentFrame(_ body: Data) -> String {
        guard body.count > 4 else { return "" }
        let encoding = body[0]
        // bytes 1..3 = language
        let rest = body.subdata(in: 4..<body.count)
        let splitIdx = findNullTerminator(in: rest, isUTF16: encoding == 1 || encoding == 2)
        let textData: Data
        if let splitIdx {
            let termLen = (encoding == 1 || encoding == 2) ? 2 : 1
            let start = min(rest.count, splitIdx + termLen)
            textData = rest.subdata(in: start..<rest.count)
        } else {
            textData = rest
        }
        return decodeString(textData, encodingByte: encoding)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func decodeAPICFrame(_ body: Data) -> (UInt8, ArtworkData)? {
        guard body.count > 10 else { return nil }
        let encoding = body[0]
        guard let mimeEnd = body[1...].firstIndex(of: 0x00) else { return nil }
        let mimeData = body.subdata(in: 1..<mimeEnd)
        let mime = String(data: mimeData, encoding: .ascii) ?? "image/jpeg"
        let picTypeIndex = mimeEnd + 1
        guard picTypeIndex + 1 < body.count else { return nil }
        let picType = body[picTypeIndex]
        let descStart = picTypeIndex + 1
        let remaining = body.subdata(in: descStart..<body.count)
        let isUTF16 = (encoding == 1 || encoding == 2)
        guard let descEnd = findNullTerminator(in: remaining, isUTF16: isUTF16) else { return nil }
        let termLen = isUTF16 ? 2 : 1
        let imageStart = descEnd + termLen
        guard imageStart < remaining.count else { return nil }
        let imageData = remaining.subdata(in: imageStart..<remaining.count)
        guard imageData.count > 32 else { return nil }
        let normalizedMime = mime.contains("/") ? mime : ArtworkData.detectMimeType(imageData)
        return (picType, ArtworkData(data: imageData, mimeType: normalizedMime))
    }

    private static func decodeString(_ data: Data, encodingByte: UInt8) -> String {
        guard !data.isEmpty else { return "" }
        let cleaned = stripTrailingNulls(data, isUTF16: encodingByte == 1 || encodingByte == 2)
        switch encodingByte {
        case 0:
            // Try UTF-8 first if valid multibyte, else ISO-8859-1
            if let s = String(data: cleaned, encoding: .utf8), !s.contains("\u{FFFD}") {
                return s
            }
            return String(data: cleaned, encoding: .isoLatin1) ?? ""
        case 1:
            if cleaned.count >= 2 {
                if cleaned[0] == 0xFF && cleaned[1] == 0xFE {
                    return String(data: cleaned.subdata(in: 2..<cleaned.count), encoding: .utf16LittleEndian) ?? ""
                }
                if cleaned[0] == 0xFE && cleaned[1] == 0xFF {
                    return String(data: cleaned.subdata(in: 2..<cleaned.count), encoding: .utf16BigEndian) ?? ""
                }
            }
            return String(data: cleaned, encoding: .utf16) ?? String(data: cleaned, encoding: .utf16LittleEndian) ?? ""
        case 2:
            return String(data: cleaned, encoding: .utf16BigEndian) ?? ""
        case 3:
            return String(data: cleaned, encoding: .utf8) ?? ""
        default:
            return String(data: cleaned, encoding: .utf8) ?? String(data: cleaned, encoding: .isoLatin1) ?? ""
        }
    }

    private static func findNullTerminator(in data: Data, isUTF16: Bool) -> Int? {
        if !isUTF16 {
            return data.firstIndex(of: 0x00)
        }
        var i = 0
        while i + 1 < data.count {
            if data[i] == 0x00 && data[i + 1] == 0x00 {
                return i
            }
            i += 2
        }
        return nil
    }

    private static func stripTrailingNulls(_ data: Data, isUTF16: Bool) -> Data {
        var end = data.count
        if isUTF16 {
            while end >= 2 && data[end - 1] == 0 && data[end - 2] == 0 {
                end -= 2
            }
        } else {
            while end >= 1 && data[end - 1] == 0 {
                end -= 1
            }
        }
        return data.subdata(in: 0..<end)
    }

    /// ID3v1 does not say how its text is encoded. Old Russian programs wrote Windows-1251.
    private enum V1Encoding {
        /// Whole words of letters above ASCII, which no Latin-1 language has
        case cyrillic
        /// Such letters only between ASCII ones, e.g. "Björk"
        case latin
        case unknown
    }

    private static func detectV1Encoding(_ data: Data) -> V1Encoding {
        func isHigh(_ b: UInt8) -> Bool {
            b >= 0xC0 || [0xA8, 0xAA, 0xAF, 0xB2, 0xB3, 0xB8, 0xBA, 0xBF].contains(b)
        }
        func isASCIILetter(_ b: UInt8) -> Bool {
            (0x41...0x5A).contains(b) || (0x61...0x7A).contains(b)
        }
        var result = V1Encoding.unknown
        for word in data.split(whereSeparator: { !isHigh($0) && !isASCIILetter($0) }) {
            let high = word.filter(isHigh).count
            let longest = word.split(whereSeparator: { !isHigh($0) }).map(\.count).max() ?? 0
            if longest >= 3 || (high >= 2 && high == word.count) { return .cyrillic }
            if high > 0 && high < word.count { result = .latin }
        }
        return result
    }

    /// `others` is the rest of the block and decides about text that is too short to tell
    private static func decodeV1Text(_ data: Data, others: V1Encoding) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        // Only the last character is incomplete: UTF-8 cut off at the end of the field
        for cut in 1...3 where data.count > cut {
            let lead = data[data.index(data.endIndex, offsetBy: -cut)]
            guard lead >= 0xC2 else {
                if lead >= 0x80 && lead < 0xC0 { continue }
                break
            }
            let length = lead >= 0xF0 ? 4 : (lead >= 0xE0 ? 3 : 2)
            if cut < length, let text = String(data: data.dropLast(cut), encoding: .utf8),
               text.contains(where: { !$0.isASCII }) {
                return text
            }
            break
        }
        let own = detectV1Encoding(data)
        if (own == .unknown ? others : own) == .cyrillic,
           let text = String(data: data, encoding: .windowsCP1251) {
            return text
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func parseID3v1(from data: Data) -> AudioMetadata? {
        guard data.count >= 128 else { return nil }
        let tail = data.subdata(in: (data.count - 128)..<data.count)
        guard tail[0] == 0x54, tail[1] == 0x41, tail[2] == 0x47 else { return nil } // "TAG"

        let block = detectV1Encoding(tail.subdata(in: 3..<125))
        func field(_ range: Range<Int>) -> String {
            let s = decodeV1Text(tail.subdata(in: range), others: block)
            return s.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        }

        var meta = AudioMetadata()
        meta.title = field(3..<33)
        meta.artist = field(33..<63)
        meta.album = field(63..<93)
        meta.year = extractYear(field(93..<97))
        if tail[125] == 0 && tail[126] > 0 {
            meta.comment = field(97..<125)
            meta.trackNumber = "\(tail[126])"
        } else {
            meta.comment = field(97..<127)
        }
        let genreIdx = Int(tail[127])
        if genreIdx < id3v1Genres.count {
            meta.genre = id3v1Genres[genreIdx]
        }
        return meta
    }

    private static func removeUnsync(_ data: Data) -> Data {
        var result = Data(capacity: data.count)
        var i = 0
        let bytes = [UInt8](data)
        while i < bytes.count {
            result.append(bytes[i])
            if bytes[i] == 0xFF && i + 1 < bytes.count && bytes[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return result
    }

    public static func decodeSyncsafe(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7F) << 21) | (Int(b1 & 0x7F) << 14) | (Int(b2 & 0x7F) << 7) | Int(b3 & 0x7F)
    }

    public static func encodeSyncsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ]
    }

    public static func decodeBigEndian32(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0) << 24) | (Int(b1) << 16) | (Int(b2) << 8) | Int(b3)
    }

    public static func encodeBigEndian32(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
    }

    public static func decodeGenre(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("("), let closeIdx = trimmed.firstIndex(of: ")") {
            let numStr = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx])
            let remainder = String(trimmed[trimmed.index(after: closeIdx)...]).trimmingCharacters(in: .whitespaces)
            if !remainder.isEmpty { return remainder }
            if let num = Int(numStr), num >= 0 && num < id3v1Genres.count {
                return id3v1Genres[num]
            }
        }
        if let num = Int(trimmed), num >= 0 && num < id3v1Genres.count {
            return id3v1Genres[num]
        }
        return trimmed
    }

    public static func extractYear(_ raw: String) -> String {
        let digits = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.count >= 4 {
            let prefix = String(digits.prefix(4))
            if Int(prefix) != nil { return prefix }
        }
        return digits
    }

    public static func splitSlashPair(_ raw: String) -> (String, String) {
        let parts = raw.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        if parts.count == 2 {
            return (stripLeadingZeros(parts[0]), stripLeadingZeros(parts[1]))
        }
        return (stripLeadingZeros(parts.first ?? ""), "")
    }

    public static func joinSlashPair(_ first: String, _ second: String) -> String {
        let a = first.trimmingCharacters(in: .whitespaces)
        let b = second.trimmingCharacters(in: .whitespaces)
        if a.isEmpty && b.isEmpty { return "" }
        if a.isEmpty { return "0/\(b)" }
        return b.isEmpty ? a : "\(a)/\(b)"
    }

    private static func stripLeadingZeros(_ s: String) -> String {
        guard let n = Int(s) else { return s }
        return n > 0 ? "\(n)" : ""
    }
}
