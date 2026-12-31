import Foundation

public enum MP4Codec {
    private struct Atom {
        let type: [UInt8]
        let offset: Int
        let size: Int
        let headerSize: Int

        var payloadStart: Int { offset + headerSize }
        var end: Int { offset + size }
        var typeString: String { String(bytes: type, encoding: .isoLatin1) ?? "" }
    }

    public static func read(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var meta = AudioMetadata()

        let topAtoms = parseAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.typeString == "moov" }) else {
            return meta
        }
        let moovChildren = parseAtoms(in: data, range: moov.payloadStart..<moov.end)
        guard let udta = moovChildren.first(where: { $0.typeString == "udta" }) else {
            return meta
        }
        let udtaChildren = parseAtoms(in: data, range: udta.payloadStart..<udta.end)
        guard let metaAtom = udtaChildren.first(where: { $0.typeString == "meta" }) else {
            return meta
        }
        let metaChildren = parseAtoms(in: data, range: metaChildrenStart(metaAtom, in: data)..<metaAtom.end)
        guard let ilst = metaChildren.first(where: { $0.typeString == "ilst" }) else {
            return meta
        }

        let items = parseAtoms(in: data, range: ilst.payloadStart..<ilst.end)
        for item in items {
            let children = parseAtoms(in: data, range: item.payloadStart..<item.end)
            if item.typeString == "----" {
                if isFreeform(children, named: "ISRC", in: data) { meta.isrc = joinedText(children, in: data) }
                else if isFreeform(children, named: "LABEL", in: data) || isFreeform(children, named: "PUBLISHER", in: data) {
                    if meta.label.isEmpty { meta.label = joinedText(children, in: data) }
                }
                else if isFreeform(children, named: "CATALOGNUMBER", in: data) {
                    meta.catalogNumber = joinedText(children, in: data)
                }
                continue
            }
            guard let dataAtom = children.first(where: { $0.typeString == "data" }),
                  dataAtom.payloadStart + 8 <= dataAtom.end
            else { continue }

            let typeIndicator = ID3Codec.decodeBigEndian32(
                data[dataAtom.payloadStart],
                data[dataAtom.payloadStart + 1],
                data[dataAtom.payloadStart + 2],
                data[dataAtom.payloadStart + 3]
            )
            let valueData = data.subdata(in: (dataAtom.payloadStart + 8)..<dataAtom.end)

            switch item.type {
            case [0xA9, 0x6E, 0x61, 0x6D]: // ©nam
                meta.title = joinedText(children, in: data)
            case [0xA9, 0x41, 0x52, 0x54]: // ©ART
                meta.artist = joinedText(children, in: data)
            case [0xA9, 0x61, 0x6C, 0x62]: // ©alb
                meta.album = joinedText(children, in: data)
            case [0x61, 0x41, 0x52, 0x54]: // aART
                meta.albumArtist = joinedText(children, in: data)
            case [0xA9, 0x64, 0x61, 0x79]: // ©day
                meta.year = ID3Codec.extractYear(decodeUTF8(valueData))
            case [0xA9, 0x67, 0x65, 0x6E]: // ©gen
                meta.genre = joinedText(children, in: data)
            case [0x67, 0x6E, 0x72, 0x65]: // gnre
                if meta.genre.isEmpty && valueData.count >= 2 {
                    let idx = ((Int(valueData[0]) << 8) | Int(valueData[1])) - 1
                    if idx >= 0 && idx < ID3Codec.id3v1Genres.count {
                        meta.genre = ID3Codec.id3v1Genres[idx]
                    }
                }
            case [0x74, 0x72, 0x6B, 0x6E]: // trkn
                if valueData.count >= 4 {
                    let num = (Int(valueData[2]) << 8) | Int(valueData[3])
                    if num > 0 { meta.trackNumber = "\(num)" }
                    if valueData.count >= 6 {
                        let tot = (Int(valueData[4]) << 8) | Int(valueData[5])
                        if tot > 0 { meta.trackTotal = "\(tot)" }
                    }
                }
            case [0x64, 0x69, 0x73, 0x6B]: // disk
                if valueData.count >= 4 {
                    let num = (Int(valueData[2]) << 8) | Int(valueData[3])
                    if num > 0 { meta.discNumber = "\(num)" }
                    if valueData.count >= 6 {
                        let tot = (Int(valueData[4]) << 8) | Int(valueData[5])
                        if tot > 0 { meta.discTotal = "\(tot)" }
                    }
                }
            case [0x74, 0x6D, 0x70, 0x6F]: // tmpo
                if valueData.count >= 2 {
                    let bpm = (Int(valueData[0]) << 8) | Int(valueData[1])
                    if bpm > 0 { meta.bpm = "\(bpm)" }
                }
            case [0xA9, 0x63, 0x6D, 0x74]: // ©cmt
                meta.comment = joinedText(children, in: data)
            case [0xA9, 0x77, 0x72, 0x74]: // ©wrt
                meta.composer = joinedText(children, in: data)
            case [0xA9, 0x6C, 0x79, 0x72]: // ©lyr
                meta.lyrics = decodeUTF8(valueData)
            case [0x63, 0x6F, 0x76, 0x72]: // covr
                if valueData.count > 32 {
                    let mime = (typeIndicator == 14) ? "image/png" : ArtworkData.detectMimeType(valueData)
                    meta.artwork = ArtworkData(data: valueData, mimeType: mime)
                }
            default:
                break
            }
        }

        return meta
    }

    /// Applies only `changedFields`; every other atom is kept byte for byte
    public static func write(metadata: AudioMetadata, changedFields: Set<TagField>, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let topAtoms = try parseAllAtoms(in: data, range: 0..<data.count)
        guard let moov = topAtoms.first(where: { $0.typeString == "moov" }) else {
            throw AudioTagError.invalidFileFormat("Missing moov atom in MP4/M4A file")
        }
        guard topAtoms.contains(where: { $0.typeString == "mdat" }) else {
            throw AudioTagError.corruptedFile("No audio data in MP4/M4A file, file left unchanged")
        }

        var ilstItems: [(type: [UInt8], raw: Data)] = []
        var metaPrefix = Data([0x00, 0x00, 0x00, 0x00]) // FullBox version+flags
        var preservedMetaOthers = Data()
        var hasExistingHdlr = false
        var preservedUdtaOthers = Data()
        var preservedMoovOthers = Data()

        for child in try parseAllAtoms(in: data, range: moov.payloadStart..<moov.end) {
            guard child.typeString == "udta" else {
                preservedMoovOthers.append(data.subdata(in: child.offset..<child.end))
                continue
            }
            for uChild in try parseAllAtoms(in: data, range: child.payloadStart..<child.end) {
                guard uChild.typeString == "meta" else {
                    preservedUdtaOthers.append(data.subdata(in: uChild.offset..<uChild.end))
                    continue
                }
                let childrenStart = metaChildrenStart(uChild, in: data)
                metaPrefix = data.subdata(in: uChild.payloadStart..<childrenStart)
                for mChild in try parseAllAtoms(in: data, range: childrenStart..<uChild.end) {
                    if mChild.typeString == "ilst" {
                        for item in try parseAllAtoms(in: data, range: mChild.payloadStart..<mChild.end) {
                            ilstItems.append((item.type, data.subdata(in: item.offset..<item.end)))
                        }
                    } else {
                        if mChild.typeString == "hdlr" { hasExistingHdlr = true }
                        preservedMetaOthers.append(data.subdata(in: mChild.offset..<mChild.end))
                    }
                }
            }
        }

        try updateItems(&ilstItems, metadata: metadata, changedFields: changedFields)
        let newIlst = wrapAtom(type: Array("ilst".utf8), payload: ilstItems.reduce(into: Data()) { $0.append($1.raw) })

        var metaPayload = metaPrefix
        if !hasExistingHdlr {
            metaPayload.append(buildMdirHdlrAtom())
        }
        metaPayload.append(preservedMetaOthers)
        metaPayload.append(newIlst)
        let newMeta = wrapAtom(type: Array("meta".utf8), payload: metaPayload)
        let newUdta = wrapAtom(type: Array("udta".utf8), payload: preservedUdtaOthers + newMeta)
        var newMoov = wrapAtom(type: Array("moov".utf8), payload: preservedMoovOthers + newUdta)

        let delta = newMoov.count - moov.size

        // If any mdat occurs AFTER moov, shift chunk offsets inside newMoov by delta
        let hasMdatAfterMoov = topAtoms.contains { $0.typeString == "mdat" && $0.offset > moov.offset }
        if hasMdatAfterMoov && delta != 0 {
            guard !topAtoms.contains(where: { $0.typeString == "moof" }) else {
                throw AudioTagError.invalidFileFormat("Fragmented MP4 files are not supported, file left unchanged")
            }
            try shiftChunkOffsets(in: &newMoov, range: 8..<newMoov.count, delta: Int64(delta), thresholdOffset: Int64(moov.end))
        }

        var output = Data(capacity: data.count + max(delta, 0))
        output.append(data.subdata(in: 0..<moov.offset))
        output.append(newMoov)
        if moov.end < data.count {
            output.append(data.subdata(in: moov.end..<data.count))
        }

        try AtomicFileWriter.write(output, to: url)
    }

    // MARK: - Item Editing

    private static func updateItems(
        _ items: inout [(type: [UInt8], raw: Data)],
        metadata: AudioMetadata,
        changedFields: Set<TagField>
    ) throws {
        func replace(_ types: [[UInt8]], with raw: Data?) {
            let position = items.firstIndex { types.contains($0.type) } ?? items.count
            items.removeAll { types.contains($0.type) }
            if let raw { items.insert((types[0], raw), at: min(position, items.count)) }
        }

        func textAtoms(_ value: String, replacing old: Data?) -> Data? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            // A field that held several values is shown joined; store it as several values again
            let oldCount = old.map { raw in
                parseAtoms(in: raw, range: 8..<raw.count).filter { $0.typeString == "data" }.count
            } ?? 0
            let values = oldCount > 1 ? ID3Codec.splitMultiValue(trimmed) : [trimmed]
            return values.reduce(into: Data()) { $0.append(buildDataAtom(typeIndicator: 1, value: Data($1.utf8))) }
        }

        func setText(_ field: TagField, _ value: String, _ types: [[UInt8]]) {
            guard changedFields.contains(field) else { return }
            let old = items.first { types.contains($0.type) }?.raw
            replace(types, with: textAtoms(value, replacing: old).map { wrapAtom(type: types[0], payload: $0) })
        }

        func number(_ value: String, _ name: String) throws -> Int {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return 0 }
            guard let parsed = Int(trimmed), (0...0xFFFF).contains(parsed) else {
                throw AudioTagError.writeFailed("M4A can only store a whole number as \(name), not \"\(trimmed)\"")
            }
            return parsed
        }

        setText(.title, metadata.title, [[0xA9, 0x6E, 0x61, 0x6D]]) // ©nam
        setText(.artist, metadata.artist, [[0xA9, 0x41, 0x52, 0x54]]) // ©ART
        setText(.album, metadata.album, [[0xA9, 0x61, 0x6C, 0x62]]) // ©alb
        setText(.albumArtist, metadata.albumArtist, [Array("aART".utf8)])
        setText(.year, ID3Codec.extractYear(metadata.year), [[0xA9, 0x64, 0x61, 0x79]]) // ©day
        setText(.genre, metadata.genre, [[0xA9, 0x67, 0x65, 0x6E], Array("gnre".utf8)]) // ©gen
        setText(.comment, metadata.comment, [[0xA9, 0x63, 0x6D, 0x74]]) // ©cmt
        setText(.composer, metadata.composer, [[0xA9, 0x77, 0x72, 0x74]]) // ©wrt

        if changedFields.contains(.lyrics) {
            // Not `setText`: lyrics may contain ";", which separates the values of other fields
            let lyr: [UInt8] = [0xA9, 0x6C, 0x79, 0x72] // ©lyr
            let trimmed = metadata.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            let atom = buildDataAtom(typeIndicator: 1, value: Data(trimmed.utf8))
            replace([lyr], with: trimmed.isEmpty ? nil : wrapAtom(type: lyr, payload: atom))
        }

        func setPair(_ type: String, _ first: Int, _ total: Int, trailingZeros: Int) {
            var bytes: [UInt8] = [
                0, 0,
                UInt8(first >> 8), UInt8(first & 0xFF),
                UInt8(total >> 8), UInt8(total & 0xFF)
            ]
            bytes += [UInt8](repeating: 0, count: trailingZeros)
            let raw = wrapAtom(type: Array(type.utf8), payload: buildDataAtom(typeIndicator: 0, value: Data(bytes)))
            replace([Array(type.utf8)], with: first > 0 || total > 0 ? raw : nil)
        }
        if !changedFields.isDisjoint(with: [.trackNumber, .trackTotal]) {
            setPair("trkn", try number(metadata.trackNumber, "track number"),
                    try number(metadata.trackTotal, "track total"), trailingZeros: 2)
        }
        if !changedFields.isDisjoint(with: [.discNumber, .discTotal]) {
            setPair("disk", try number(metadata.discNumber, "disc number"),
                    try number(metadata.discTotal, "disc total"), trailingZeros: 0)
        }

        if changedFields.contains(.bpm) {
            // tmpo is an integer field: 127.98 is stored as 128
            let text = metadata.bpm.trimmingCharacters(in: .whitespacesAndNewlines)
            let rounded = Double(text.replacingOccurrences(of: ",", with: ".")).map { $0.rounded() }
            let isInRange = rounded.map { $0 >= 0 && $0 <= 65535 } ?? false
            let bpm = try number(isInRange ? String(Int(rounded!)) : text, "BPM")
            let value = Data([UInt8(bpm >> 8), UInt8(bpm & 0xFF)])
            let raw = wrapAtom(type: Array("tmpo".utf8), payload: buildDataAtom(typeIndicator: 21, value: value))
            replace([Array("tmpo".utf8)], with: bpm > 0 ? raw : nil)
        }

        func setFreeform(_ name: String, aliases: [String] = [], value: String) {
            let targets = [name] + aliases
            let matches: ((type: [UInt8], raw: Data)) -> Bool = { item in
                guard item.type == Array("----".utf8) else { return false }
                let children = parseAtoms(in: item.raw, range: 8..<item.raw.count)
                return targets.contains { isFreeform(children, named: $0, in: item.raw) }
            }
            let index = items.firstIndex(where: matches)
            let atoms = textAtoms(value, replacing: index.map { items[$0].raw })
            items.removeAll(where: matches)
            if let atoms {
                let flags = Data([0, 0, 0, 0])
                var payload = wrapAtom(type: Array("mean".utf8), payload: flags + Data("com.apple.iTunes".utf8))
                payload.append(wrapAtom(type: Array("name".utf8), payload: flags + Data(name.utf8)))
                payload.append(atoms)
                let raw = wrapAtom(type: Array("----".utf8), payload: payload)
                items.insert((Array("----".utf8), raw), at: min(index ?? items.count, items.count))
            }
        }

        if changedFields.contains(.isrc) {
            setFreeform("ISRC", value: metadata.isrc)
        }
        if changedFields.contains(.label) {
            setFreeform("LABEL", aliases: ["PUBLISHER"], value: metadata.label)
        }
        if changedFields.contains(.catalogNumber) {
            setFreeform("CATALOGNUMBER", value: metadata.catalogNumber)
        }

        if changedFields.contains(.artwork) {
            let covr = Array("covr".utf8)
            if let art = metadata.artwork?.normalizedForEmbedding() {
                var payload = buildDataAtom(typeIndicator: art.isPNG ? 14 : 13, value: art.data)
                // Only the first picture is shown and replaced; the others stay
                if let old = items.first(where: { $0.type == covr })?.raw {
                    for atom in parseAtoms(in: old, range: 8..<old.count).dropFirst() {
                        payload.append(old.subdata(in: atom.offset..<atom.end))
                    }
                }
                replace([covr], with: wrapAtom(type: covr, payload: payload))
            } else {
                replace([covr], with: nil)
            }
        }
    }

    private static func joinedText(_ children: [Atom], in data: Data) -> String {
        ID3Codec.joinMultiValue(
            children
                .filter { $0.typeString == "data" && $0.payloadStart + 8 <= $0.end }
                .map { decodeUTF8(data.subdata(in: ($0.payloadStart + 8)..<$0.end)) }
                .filter { !$0.isEmpty }
        )
    }

    private static func isFreeform(_ children: [Atom], named name: String, in data: Data) -> Bool {
        guard let atom = children.first(where: { $0.typeString == "name" }), atom.payloadStart + 4 <= atom.end else {
            return false
        }
        return decodeUTF8(data.subdata(in: (atom.payloadStart + 4)..<atom.end)).uppercased() == name
    }

    // MARK: - Atom Builders

    private static func buildMdirHdlrAtom() -> Data {
        var payload = Data()
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // version/flags
        payload.append(contentsOf: [0x00, 0x00, 0x00, 0x00]) // pre_defined
        payload.append(contentsOf: "mdir".utf8)
        payload.append(contentsOf: "appl".utf8)
        payload.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 0, 0]) // reserved + empty name
        return wrapAtom(type: Array("hdlr".utf8), payload: payload)
    }

    private static func buildDataAtom(typeIndicator: Int, value: Data) -> Data {
        var payload = Data(capacity: 8 + value.count)
        payload.append(contentsOf: ID3Codec.encodeBigEndian32(typeIndicator))
        payload.append(contentsOf: [0, 0, 0, 0])
        payload.append(value)
        return wrapAtom(type: Array("data".utf8), payload: payload)
    }

    private static func wrapAtom(type: [UInt8], payload: Data) -> Data {
        let totalSize = 8 + payload.count
        var atom = Data(capacity: totalSize)
        atom.append(contentsOf: ID3Codec.encodeBigEndian32(totalSize))
        atom.append(contentsOf: type.prefix(4))
        atom.append(payload)
        return atom
    }

    // MARK: - Atom Parser & Chunk Offset Shifter

    /// Like `parseAtoms`, but throws when part of the range cannot be parsed and would be lost on rewrite
    private static func parseAllAtoms(in data: Data, range: Range<Int>) throws -> [Atom] {
        let atoms = parseAtoms(in: data, range: range)
        let end = atoms.last?.end ?? range.lowerBound
        // QuickTime ends some containers with a 32-bit zero
        guard data[end..<range.upperBound].allSatisfy({ $0 == 0 }) else {
            throw AudioTagError.corruptedFile("Damaged MP4/M4A structure, file left unchanged")
        }
        return atoms
    }

    /// `meta` normally starts with version+flags; QuickTime files omit them
    private static func metaChildrenStart(_ atom: Atom, in data: Data) -> Int {
        let start = atom.payloadStart
        if start + 8 <= atom.end, data.subdata(in: (start + 4)..<(start + 8)) == Data("hdlr".utf8) { return start }
        return min(start + 4, atom.end)
    }

    private static func parseAtoms(in data: Data, range: Range<Int>) -> [Atom] {
        var result: [Atom] = []
        var cursor = range.lowerBound
        while cursor + 8 <= range.upperBound {
            let size32 = UInt32(data[cursor]) << 24 |
                         UInt32(data[cursor + 1]) << 16 |
                         UInt32(data[cursor + 2]) << 8 |
                         UInt32(data[cursor + 3])
            let type = [data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7]]
            let size: Int
            let headerSize: Int
            if size32 == 1 {
                guard cursor + 16 <= range.upperBound else { break }
                var size64: UInt64 = 0
                for i in 0..<8 {
                    size64 = (size64 << 8) | UInt64(data[cursor + 8 + i])
                }
                size = Int(min(size64, UInt64(range.upperBound - cursor)))
                headerSize = 16
            } else if size32 == 0 {
                size = range.upperBound - cursor
                headerSize = 8
            } else {
                size = Int(size32)
                headerSize = 8
            }
            guard size >= headerSize, cursor + size <= range.upperBound else { break }
            result.append(Atom(type: type, offset: cursor, size: size, headerSize: headerSize))
            cursor += size
        }
        return result
    }

    private static let containerAtoms: Set<String> = [
        "moov", "trak", "mdia", "minf", "stbl", "edts", "dinf"
    ]

    private static func shiftChunkOffsets(in data: inout Data, range: Range<Int>, delta: Int64, thresholdOffset: Int64) throws {
        let atoms = parseAtoms(in: data, range: range)
        let thresholdU64 = UInt64(max(0, thresholdOffset))

        for atom in atoms {
            let name = atom.typeString
            if containerAtoms.contains(name) {
                try shiftChunkOffsets(in: &data, range: atom.payloadStart..<atom.end, delta: delta, thresholdOffset: thresholdOffset)
            } else if name == "stco" {
                // FullBox: 4 bytes version/flags, 4 bytes entry count, then N * UInt32
                let start = atom.payloadStart
                guard start + 8 <= atom.end else { continue }
                let count = ID3Codec.decodeBigEndian32(data[start + 4], data[start + 5], data[start + 6], data[start + 7])
                var pos = start + 8
                for _ in 0..<count {
                    guard pos + 4 <= atom.end else { break }
                    let val = UInt32(data[pos]) << 24 | UInt32(data[pos + 1]) << 16 | UInt32(data[pos + 2]) << 8 | UInt32(data[pos + 3])
                    let signed = Int64(val)
                    if signed >= thresholdOffset {
                        let shifted = signed + delta
                        guard shifted >= 0, shifted <= Int64(UInt32.max) else {
                            throw AudioTagError.writeFailed("stco offset exceeds 4 GB after resizing moov")
                        }
                        let updated = UInt32(shifted)
                        data[pos] = UInt8((updated >> 24) & 0xFF)
                        data[pos + 1] = UInt8((updated >> 16) & 0xFF)
                        data[pos + 2] = UInt8((updated >> 8) & 0xFF)
                        data[pos + 3] = UInt8(updated & 0xFF)
                    }
                    pos += 4
                }
            } else if name == "co64" {
                let start = atom.payloadStart
                guard start + 8 <= atom.end else { continue }
                let count = ID3Codec.decodeBigEndian32(data[start + 4], data[start + 5], data[start + 6], data[start + 7])
                var pos = start + 8
                for _ in 0..<count {
                    guard pos + 8 <= atom.end else { break }
                    var val: UInt64 = 0
                    for i in 0..<8 {
                        val = (val << 8) | UInt64(data[pos + i])
                    }
                    if val >= thresholdU64 {
                        let updated: UInt64
                        if delta >= 0 {
                            let (sum, overflow) = val.addingReportingOverflow(UInt64(delta))
                            guard !overflow else {
                                throw AudioTagError.writeFailed("co64 offset overflow after resizing moov")
                            }
                            updated = sum
                        } else {
                            let mag = UInt64(delta.magnitude)
                            updated = val >= mag ? (val - mag) : 0
                        }
                        for i in 0..<8 {
                            data[pos + i] = UInt8((updated >> ((7 - i) * 8)) & 0xFF)
                        }
                    }
                    pos += 8
                }
            }
        }
    }

    private static func decodeUTF8(_ data: Data) -> String {
        (String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }
}
