import Foundation

public enum FLACCodec {
    public static func read(from url: URL) throws -> (AudioMetadata, AudioProperties?) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 4,
              data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43 // "fLaC"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid FLAC")
        }

        var meta = AudioMetadata()
        var props: AudioProperties?
        var bestArtPriority = -1
        var cursor = 4
        var isLast = false

        while !isLast && cursor + 4 <= data.count {
            let headerByte = data[cursor]
            isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockSize = (Int(data[cursor + 1]) << 16) | (Int(data[cursor + 2]) << 8) | Int(data[cursor + 3])
            cursor += 4
            guard cursor + blockSize <= data.count else { break }
            let blockData = data.subdata(in: cursor..<(cursor + blockSize))
            cursor += blockSize

            switch blockType {
            case 0: // STREAMINFO
                if blockData.count >= 18 {
                    let sr = (Int(blockData[10]) << 12) | (Int(blockData[11]) << 4) | (Int(blockData[12] & 0xF0) >> 4)
                    let channels = Int((blockData[12] >> 1) & 0x07) + 1
                    let totalSamples: UInt64 =
                        (UInt64(blockData[13] & 0x0F) << 32) |
                        (UInt64(blockData[14]) << 24) |
                        (UInt64(blockData[15]) << 16) |
                        (UInt64(blockData[16]) << 8) |
                        UInt64(blockData[17])
                    var p = AudioProperties()
                    p.sampleRateHz = sr
                    p.channels = channels
                    p.fileSizeBytes = Int64(data.count)
                    if sr > 0 && totalSamples > 0 {
                        p.duration = Double(totalSamples) / Double(sr)
                        p.bitrateKbps = Int((Double(data.count) * 8.0 / p.duration) / 1000.0)
                    }
                    props = p
                }
            case 4: // VORBIS_COMMENT
                if let block = VorbisCommentBlock(blockData) {
                    applyVorbisComments(block, to: &meta)
                }
            case 6: // PICTURE
                if let (picType, art) = parseFLACPicture(blockData) {
                    let priority = picturePriority(picType)
                    if priority > bestArtPriority {
                        bestArtPriority = priority
                        meta.artwork = art
                    }
                }
            default:
                break
            }
        }

        return (meta, props)
    }

    /// Applies only `changedFields`; all other blocks and comments are kept byte for byte
    public static func write(metadata: AudioMetadata, changedFields: Set<TagField>, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 4,
              data[0] == 0x66, data[1] == 0x4C, data[2] == 0x61, data[3] == 0x43
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid FLAC")
        }

        var blocks: [(type: UInt8, data: Data)] = []
        var cursor = 4
        var isLast = false

        while !isLast {
            guard cursor + 4 <= data.count else {
                throw AudioTagError.corruptedFile("Corrupted FLAC metadata, file left unchanged")
            }
            let headerByte = data[cursor]
            isLast = (headerByte & 0x80) != 0
            let blockSize = (Int(data[cursor + 1]) << 16) | (Int(data[cursor + 2]) << 8) | Int(data[cursor + 3])
            cursor += 4
            guard cursor + blockSize <= data.count else {
                throw AudioTagError.corruptedFile("Corrupted FLAC metadata block, file left unchanged")
            }
            let blockType = headerByte & 0x7F
            if blockType != 1 { // padding is rebuilt below
                blocks.append((blockType, data.subdata(in: cursor..<(cursor + blockSize))))
            }
            cursor += blockSize
        }

        // Audio must start with a frame sync code right after the metadata
        guard blocks.first?.type == 0, cursor + 2 <= data.count,
              data[cursor] == 0xFF, (data[cursor + 1] & 0xFC) == 0xF8
        else {
            throw AudioTagError.corruptedFile("No FLAC audio found after the metadata, file left unchanged")
        }

        // Comments: keep VORBIS_COMMENT untouched when only artwork changed (unless it holds an embedded picture)
        let textChanged = !changedFields.subtracting([.artwork]).isEmpty
        let commentIndex = blocks.firstIndex { $0.type == 4 }
        if textChanged {
            var comments = VorbisCommentBlock()
            if let commentIndex {
                guard let parsed = VorbisCommentBlock(blocks[commentIndex].data) else {
                    throw AudioTagError.corruptedFile("Corrupted FLAC comment block, file left unchanged")
                }
                comments = parsed
            }
            comments.update(metadata: metadata, changedFields: changedFields)
            if changedFields.contains(.artwork) {
                comments.removeAll(["METADATA_BLOCK_PICTURE"]) // FLAC keeps pictures in their own blocks
            }
            if let commentIndex {
                blocks[commentIndex].data = comments.encoded()
            } else {
                blocks.insert((4, comments.encoded()), at: 1)
            }
        } else if changedFields.contains(.artwork), let commentIndex {
            guard var comments = VorbisCommentBlock(blocks[commentIndex].data) else {
                throw AudioTagError.corruptedFile("Corrupted FLAC comment block, file left unchanged")
            }
            if comments.containsKey("METADATA_BLOCK_PICTURE") {
                comments.removeAll(["METADATA_BLOCK_PICTURE"])
                blocks[commentIndex].data = comments.encoded()
            }
        }

        // Cover art: replace the picture shown in the UI, keep the others
        if changedFields.contains(.artwork) {
            if let art = metadata.artwork?.normalizedForEmbedding() {
                let newBlock: (type: UInt8, data: Data) = (6, buildFLACPictureBlock(art))
                var best: (index: Int, priority: Int)?
                for (i, block) in blocks.enumerated() where block.type == 6 {
                    guard let (type, _) = parseFLACPicture(block.data) else { continue }
                    if picturePriority(type) > (best?.priority ?? -1) { best = (i, picturePriority(type)) }
                }
                if let best { blocks[best.index] = newBlock } else { blocks.append(newBlock) }
            } else {
                blocks.removeAll { $0.type == 6 }
            }
        }
        blocks.append((1, Data(repeating: 0, count: 1024)))

        var output = Data(capacity: data.count + 65536)
        output.append(contentsOf: [0x66, 0x4C, 0x61, 0x43]) // "fLaC"
        for (index, block) in blocks.enumerated() {
            let size = block.data.count
            guard size < 1 << 24 else {
                throw AudioTagError.writeFailed("FLAC metadata block exceeds the 16 MB format limit")
            }
            output.append((index == blocks.count - 1 ? 0x80 : 0x00) | block.type)
            output.append(contentsOf: [UInt8((size >> 16) & 0xFF), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)])
            output.append(block.data)
        }
        output.append(data.subdata(in: cursor..<data.count))
        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Vorbis Comment Shared Helpers

    /// Lower-priority pictures are only shown when there is no front cover
    static func picturePriority(_ type: UInt32) -> Int {
        type == 3 ? 10 : (type == 0 ? 5 : 1)
    }

    /// Vorbis comments with every entry kept as raw bytes, so untouched entries survive unchanged
    struct VorbisCommentBlock {
        private(set) var vendor = Data("TagCraft 1.0".utf8)
        private(set) var entries: [Data] = []
        /// Bytes after the last entry (Vorbis framing bit, Opus extension data)
        private(set) var trailer = Data()

        init() {}

        /// Returns nil when the block is damaged
        init?(_ data: Data) {
            var offset = 0
            func readChunk() -> Data? {
                guard offset + 4 <= data.count else { return nil }
                let length = FLACCodec.readLE32(data, at: offset)
                guard offset + 4 + length <= data.count else { return nil }
                defer { offset += 4 + length }
                return data.subdata(in: (offset + 4)..<(offset + 4 + length))
            }
            guard let vendor = readChunk(), offset + 4 <= data.count else { return nil }
            self.vendor = vendor
            let count = FLACCodec.readLE32(data, at: offset)
            offset += 4
            for _ in 0..<count {
                guard let entry = readChunk() else { return nil }
                entries.append(entry)
            }
            trailer = data.subdata(in: offset..<data.count)
        }

        func encoded() -> Data {
            var block = Data()
            block.append(contentsOf: FLACCodec.encodeLE32(vendor.count))
            block.append(vendor)
            block.append(contentsOf: FLACCodec.encodeLE32(entries.count))
            for entry in entries {
                block.append(contentsOf: FLACCodec.encodeLE32(entry.count))
                block.append(entry)
            }
            block.append(trailer)
            return block
        }

        private static func key(of entry: Data) -> String? {
            guard let eq = entry.firstIndex(of: 0x3D) else { return nil }
            return String(data: entry.subdata(in: entry.startIndex..<eq), encoding: .ascii)?.uppercased()
        }

        /// Trimmed value of an entry with this key; nil when it is empty or has another key
        private static func value(of entry: Data, key: String) -> String? {
            guard Self.key(of: entry) == key, let eq = entry.firstIndex(of: 0x3D) else { return nil }
            let raw = entry.subdata(in: (eq + 1)..<entry.endIndex)
            let text = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1) ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        /// Non-empty values of the first of `keys` that has any
        func values(_ keys: [String]) -> [String] {
            for key in keys {
                let found = entries.compactMap { Self.value(of: $0, key: key) }
                if !found.isEmpty { return found }
            }
            return []
        }

        func containsKey(_ key: String) -> Bool {
            entries.contains { Self.key(of: $0) == key }
        }

        mutating func removeAll(_ keys: [String]) {
            entries.removeAll { Self.key(of: $0).map(keys.contains) ?? false }
        }

        /// Replaces all entries of `keys` with `values` stored under `key`, keeping the position
        mutating func set(_ key: String, _ values: [String], replacing keys: [String]) {
            let position = entries.firstIndex { Self.key(of: $0).map(keys.contains) ?? false } ?? entries.count
            removeAll(keys)
            let new = values.filter { !$0.isEmpty }.map { Data("\(key)=\($0)".utf8) }
            entries.insert(contentsOf: new, at: min(position, entries.count))
        }

        mutating func update(metadata: AudioMetadata, changedFields: Set<TagField>) {
            func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
            func setText(_ field: TagField, _ value: String, _ keys: [String]) {
                guard changedFields.contains(field) else { return }
                // A field that held several values is shown joined; store it as several values again
                let isMultiple = values(keys).count > 1
                set(keys[0], isMultiple ? ID3Codec.splitMultiValue(value) : [trimmed(value)], replacing: keys)
            }
            setText(.title, metadata.title, ["TITLE"])
            setText(.artist, metadata.artist, ["ARTIST"])
            setText(.album, metadata.album, ["ALBUM"])
            setText(.albumArtist, metadata.albumArtist, ["ALBUMARTIST", "ALBUM ARTIST"])
            setText(.genre, metadata.genre, ["GENRE"])
            setText(.bpm, metadata.bpm, ["BPM"])
            setText(.composer, metadata.composer, ["COMPOSER"])
            setText(.isrc, metadata.isrc, ["ISRC"])
            setText(.label, metadata.label, ["PUBLISHER", "ORGANIZATION", "LABEL"])
            setText(.catalogNumber, metadata.catalogNumber, ["CATALOGNUMBER", "CATALOG NUMBER"])
            if changedFields.contains(.year) {
                set("DATE", [ID3Codec.extractYear(metadata.year)], replacing: ["DATE", "YEAR"])
            }
            if changedFields.contains(.comment) {
                // DESCRIPTION is only shown, and therefore only edited, when there is no COMMENT
                let key = values(["COMMENT"]).isEmpty && !values(["DESCRIPTION"]).isEmpty ? "DESCRIPTION" : "COMMENT"
                set(key, [trimmed(metadata.comment)], replacing: [key])
            }
            if changedFields.contains(.lyrics) { setLyrics(trimmed(metadata.lyrics)) }
            // "3/12" may live in one entry, so number and total are always rewritten together
            if !changedFields.isDisjoint(with: [.trackNumber, .trackTotal]) {
                set("TRACKNUMBER", [trimmed(metadata.trackNumber)], replacing: ["TRACKNUMBER"])
                set("TRACKTOTAL", [trimmed(metadata.trackTotal)], replacing: ["TRACKTOTAL", "TOTALTRACKS"])
            }
            if !changedFields.isDisjoint(with: [.discNumber, .discTotal]) {
                set("DISCNUMBER", [trimmed(metadata.discNumber)], replacing: ["DISCNUMBER"])
                set("DISCTOTAL", [trimmed(metadata.discTotal)], replacing: ["DISCTOTAL", "TOTALDISCS"])
            }
        }

        /// Replaces the displayed lyrics and keeps further LYRICS entries, e.g. translations; empty removes all.
        /// UNSYNCEDLYRICS is only shown, and therefore only replaced, when there is no LYRICS.
        private mutating func setLyrics(_ text: String) {
            guard !text.isEmpty else { return removeAll(Self.lyricsKeys) }
            let entry = Data("LYRICS=\(text)".utf8)
            for key in Self.lyricsKeys {
                if let index = entries.firstIndex(where: { Self.value(of: $0, key: key) != nil }) {
                    entries[index] = entry
                    return
                }
            }
            set("LYRICS", [text], replacing: ["LYRICS"])
        }

        static let lyricsKeys = ["LYRICS", "UNSYNCEDLYRICS"]

        /// Position and content of the embedded picture shown in the UI (Ogg only)
        func displayedPicture() -> (index: Int, artwork: ArtworkData)? {
            var best: (index: Int, artwork: ArtworkData, priority: Int)?
            for (i, entry) in entries.enumerated() where Self.key(of: entry) == "METADATA_BLOCK_PICTURE" {
                guard let eq = entry.firstIndex(of: 0x3D),
                      let decoded = Data(
                          base64Encoded: entry.subdata(in: (eq + 1)..<entry.endIndex),
                          options: .ignoreUnknownCharacters
                      ),
                      let (type, art) = FLACCodec.parseFLACPicture(decoded)
                else { continue }
                let priority = FLACCodec.picturePriority(type)
                if priority > (best?.priority ?? -1) { best = (i, art, priority) }
            }
            return best.map { ($0.index, $0.artwork) }
        }

        /// Replaces the displayed picture and keeps the others; nil removes all of them
        mutating func setPicture(_ artwork: ArtworkData?) {
            guard let artwork else { return removeAll(["METADATA_BLOCK_PICTURE"]) }
            let base64 = FLACCodec.buildFLACPictureBlock(artwork).base64EncodedString()
            let entry = Data("METADATA_BLOCK_PICTURE=\(base64)".utf8)
            if let index = displayedPicture()?.index { entries[index] = entry } else { entries.append(entry) }
        }
    }

    static func applyVorbisComments(_ block: VorbisCommentBlock, to meta: inout AudioMetadata) {
        func text(_ keys: String...) -> String { ID3Codec.joinMultiValue(block.values(keys)) }
        func first(_ keys: String...) -> String { block.values(keys).first ?? "" }

        meta.title = text("TITLE")
        meta.artist = text("ARTIST")
        meta.album = text("ALBUM")
        meta.albumArtist = text("ALBUMARTIST", "ALBUM ARTIST")
        meta.year = ID3Codec.extractYear(first("DATE", "YEAR"))
        meta.genre = text("GENRE")
        meta.bpm = first("BPM")
        meta.comment = first("COMMENT", "DESCRIPTION")
        meta.lyrics = block.values(VorbisCommentBlock.lyricsKeys).first ?? ""
        meta.composer = text("COMPOSER")
        meta.isrc = text("ISRC")
        meta.label = text("PUBLISHER", "ORGANIZATION", "LABEL")
        meta.catalogNumber = text("CATALOGNUMBER", "CATALOG NUMBER")
        (meta.trackNumber, meta.trackTotal) = ID3Codec.splitSlashPair(first("TRACKNUMBER"))
        (meta.discNumber, meta.discTotal) = ID3Codec.splitSlashPair(first("DISCNUMBER"))
        let trackTotal = first("TRACKTOTAL", "TOTALTRACKS")
        if !trackTotal.isEmpty { meta.trackTotal = trackTotal }
        let discTotal = first("DISCTOTAL", "TOTALDISCS")
        if !discTotal.isEmpty { meta.discTotal = discTotal }
        if meta.artwork == nil { meta.artwork = block.displayedPicture()?.artwork }
    }

    public static func parseFLACPicture(_ data: Data) -> (UInt32, ArtworkData)? {
        guard data.count >= 32 else { return nil }
        var offset = 0
        let picType = UInt32(ID3Codec.decodeBigEndian32(data[0], data[1], data[2], data[3]))
        offset += 4
        let mimeLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard mimeLen >= 0, offset + mimeLen + 4 <= data.count else { return nil }
        let mime = String(data: data.subdata(in: offset..<(offset + mimeLen)), encoding: .ascii) ?? "image/jpeg"
        offset += mimeLen

        let descLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard descLen >= 0, offset + descLen + 20 <= data.count else { return nil }
        offset += descLen
        offset += 16 // width, height, depth, colors

        let imgLen = ID3Codec.decodeBigEndian32(data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
        offset += 4
        guard imgLen > 32, offset + imgLen <= data.count else { return nil }
        let imgData = data.subdata(in: offset..<(offset + imgLen))
        return (picType, ArtworkData(data: imgData, mimeType: mime))
    }

    public static func buildFLACPictureBlock(_ artwork: ArtworkData) -> Data {
        let mimeData = Data(artwork.mimeType.utf8)
        var block = Data(capacity: 32 + mimeData.count + artwork.data.count)
        block.append(contentsOf: ID3Codec.encodeBigEndian32(3)) // Front Cover
        block.append(contentsOf: ID3Codec.encodeBigEndian32(mimeData.count))
        block.append(mimeData)
        block.append(contentsOf: ID3Codec.encodeBigEndian32(0)) // empty description
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.width))
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.height))
        block.append(contentsOf: ID3Codec.encodeBigEndian32(24)) // color depth
        block.append(contentsOf: ID3Codec.encodeBigEndian32(0)) // indexed colors
        block.append(contentsOf: ID3Codec.encodeBigEndian32(artwork.data.count))
        block.append(artwork.data)
        return block
    }

    public static func readLE32(_ data: Data, at offset: Int) -> Int {
        Int(data[offset]) |
        (Int(data[offset + 1]) << 8) |
        (Int(data[offset + 2]) << 16) |
        (Int(data[offset + 3]) << 24)
    }

    public static func encodeLE32(_ value: Int) -> [UInt8] {
        [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ]
    }
}
