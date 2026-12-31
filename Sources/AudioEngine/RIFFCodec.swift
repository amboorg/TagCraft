import Foundation

public enum RIFFCodec {
    // MARK: - WAV (RIFF / WAVE — ID3 chunk + LIST/INFO fallback)

    public static func readWAV(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid WAV")
        }

        var id3Meta: AudioMetadata?
        var infoMeta = AudioMetadata()
        var cursor = 12

        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = FLACCodec.readLE32(data, at: cursor + 4)
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }
            let payload = data.subdata(in: payloadStart..<(payloadStart + chunkSize))

            if chunkID.lowercased() == "id3 " {
                id3Meta = id3Meta ?? ID3Codec.parseID3v2(from: payload)
            } else if chunkID == "LIST", payload.count >= 4,
                      String(data: payload.subdata(in: 0..<4), encoding: .ascii) == "INFO" {
                parseWAVInfoList(payload.subdata(in: 4..<payload.count), into: &infoMeta)
            }

            cursor = payloadStart + chunkSize + (chunkSize % 2)
        }

        if let id3Meta {
            var merged = id3Meta.merged(with: infoMeta, overwriteExisting: false, includeArtwork: false)
            if merged.comment.isEmpty { merged.comment = infoMeta.comment }
            return merged
        }
        return infoMeta
    }

    /// Applies only `changedFields`; audio and all other chunks are kept byte for byte
    public static func writeWAV(metadata: AudioMetadata, changedFields: Set<TagField>, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid WAV")
        }

        var (chunks, trailer) = try splitChunks(data, audioChunkID: "data") { FLACCodec.readLE32(data, at: $0) }

        // INFO has no entry for lyrics, so they leave the list alone
        if changedFields != [.lyrics] {
            let infoIndex = chunks.firstIndex {
                $0.id == Data("LIST".utf8) && $0.payload.starts(with: Data("INFO".utf8))
            }
            let info = try updatedInfoList(
                infoIndex.map { chunks[$0].payload }, metadata: metadata, changedFields: changedFields
            )
            if let infoIndex {
                if let info { chunks[infoIndex].payload = info } else { chunks.remove(at: infoIndex) }
            } else if let info {
                chunks.append(Chunk(id: Data("LIST".utf8), payload: info))
            }
        }
        try updateID3Chunk(in: &chunks, newChunkID: "id3 ", metadata: metadata, changedFields: changedFields)

        let output = try joinChunks(chunks, container: "RIFF", formType: data.subdata(in: 8..<12)) {
            FLACCodec.encodeLE32($0)
        }
        try AtomicFileWriter.write(output + trailer, to: url)
    }

    // MARK: - AIFF (FORM / AIFF or AIFC — ID3  chunk)

    public static func readAIFF(from url: URL) throws -> AudioMetadata {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "FORM"
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid AIFF")
        }

        var cursor = 12
        while cursor + 8 <= data.count {
            let chunkID = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let chunkSize = ID3Codec.decodeBigEndian32(data[cursor + 4], data[cursor + 5], data[cursor + 6], data[cursor + 7])
            let payloadStart = cursor + 8
            guard chunkSize >= 0, payloadStart + chunkSize <= data.count else { break }

            if chunkID.lowercased() == "id3 " {
                let payload = data.subdata(in: payloadStart..<(payloadStart + chunkSize))
                if let meta = ID3Codec.parseID3v2(from: payload) {
                    return meta
                }
            }
            cursor = payloadStart + chunkSize + (chunkSize % 2)
        }
        return AudioMetadata()
    }

    /// Applies only `changedFields`; audio and all other chunks are kept byte for byte
    public static func writeAIFF(metadata: AudioMetadata, changedFields: Set<TagField>, to url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= 12,
              String(data: data.subdata(in: 0..<4), encoding: .ascii) == "FORM",
              ["AIFF", "AIFC"].contains(String(data: data.subdata(in: 8..<12), encoding: .ascii))
        else {
            throw AudioTagError.invalidFileFormat("File is not a valid AIFF")
        }

        var (chunks, trailer) = try splitChunks(data, audioChunkID: "SSND") {
            ID3Codec.decodeBigEndian32(data[$0], data[$0 + 1], data[$0 + 2], data[$0 + 3])
        }
        try updateID3Chunk(in: &chunks, newChunkID: "ID3 ", metadata: metadata, changedFields: changedFields)

        let output = try joinChunks(chunks, container: "FORM", formType: data.subdata(in: 8..<12)) {
            ID3Codec.encodeBigEndian32($0)
        }
        try AtomicFileWriter.write(output + trailer, to: url)
    }

    // MARK: - Chunk Helpers

    private struct Chunk {
        let id: Data
        var payload: Data
        var isID3: Bool { String(data: id, encoding: .ascii)?.lowercased() == "id3 " }
    }

    /// Splits the file into chunks and throws unless all of it, including the audio chunk, is accounted for.
    /// Bytes appended after the declared end of the container are returned separately.
    private static func splitChunks(
        _ data: Data,
        audioChunkID: String,
        readSize: (Int) -> Int
    ) throws -> (chunks: [Chunk], trailer: Data) {
        let audioID = Data(audioChunkID.utf8)
        let declaredEnd = 8 + readSize(4)
        var chunks: [Chunk] = []
        var cursor = 12

        while cursor < data.count {
            let hasAudio = chunks.contains { $0.id == audioID }
            let isPastEnd = hasAudio && cursor >= declaredEnd
            let size = cursor + 8 <= data.count ? readSize(cursor + 4) : Int.max
            guard size <= data.count - cursor - 8 else {
                // Leftover bytes behind a complete container are not a chunk; keep them where they are
                if isPastEnd { return (chunks, data.subdata(in: cursor..<data.count)) }
                if hasAudio && data[cursor...].allSatisfy({ $0 == 0 }) { break }
                throw AudioTagError.corruptedFile(
                    "Audio file is incomplete or has a damaged header, file left unchanged"
                )
            }
            let start = cursor + 8
            chunks.append(Chunk(
                id: data.subdata(in: cursor..<(cursor + 4)),
                payload: data.subdata(in: start..<(start + size))
            ))
            cursor = start + size + (size % 2)
        }

        guard let audio = chunks.first(where: { $0.id == audioID }), !audio.payload.isEmpty else {
            throw AudioTagError.corruptedFile("No audio data found, file left unchanged")
        }
        return (chunks, Data())
    }

    private static func joinChunks(
        _ chunks: [Chunk],
        container: String,
        formType: Data,
        encodeSize: (Int) -> [UInt8]
    ) throws -> Data {
        let total = 4 + chunks.reduce(0) { $0 + 8 + $1.payload.count + $1.payload.count % 2 }
        guard total <= Int(UInt32.max) else {
            throw AudioTagError.writeFailed("File exceeds the 4 GB limit of the format")
        }
        var output = Data(capacity: 8 + total)
        output.append(Data(container.utf8))
        output.append(contentsOf: encodeSize(total))
        output.append(formType)
        for chunk in chunks {
            output.append(chunk.id)
            output.append(contentsOf: encodeSize(chunk.payload.count))
            output.append(chunk.payload)
            if chunk.payload.count % 2 != 0 { output.append(0x00) }
        }
        return output
    }

    private static func updateID3Chunk(
        in chunks: inout [Chunk],
        newChunkID: String,
        metadata: AudioMetadata,
        changedFields: Set<TagField>
    ) throws {
        let index = chunks.firstIndex { $0.isID3 }
        let tag = try ID3Codec.updatedTag(
            existing: index.map { chunks[$0].payload }, metadata: metadata, changedFields: changedFields
        )
        if let index {
            chunks[index].payload = tag
        } else {
            chunks.append(Chunk(id: Data(newChunkID.utf8), payload: tag))
        }
    }

    // MARK: - LIST/INFO

    private static func parseWAVInfoList(_ data: Data, into meta: inout AudioMetadata) {
        var cursor = 0
        while cursor + 8 <= data.count {
            let id = String(data: data.subdata(in: cursor..<(cursor + 4)), encoding: .ascii) ?? ""
            let size = FLACCodec.readLE32(data, at: cursor + 4)
            let start = cursor + 8
            guard size >= 0, start + size <= data.count else { break }
            let valData = data.subdata(in: start..<(start + size))
            let val = (String(data: valData, encoding: .utf8) ?? String(data: valData, encoding: .isoLatin1) ?? "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
            switch id {
            case "INAM": meta.title = val
            case "IART": meta.artist = val
            case "IPRD": meta.album = val
            case "ICRD": meta.year = ID3Codec.extractYear(val)
            case "IGNR": meta.genre = val
            case "ICMT": meta.comment = val
            case "IPRT", "ITRK": meta.trackNumber = val
            default: break
            }
            cursor = start + size + (size % 2)
        }
    }

    /// Returns the new LIST payload, or nil when no entries are left
    private static func updatedInfoList(
        _ existing: Data?,
        metadata: AudioMetadata,
        changedFields: Set<TagField>
    ) throws -> Data? {
        var entries: [(id: String, value: Data)] = []
        if let existing {
            var cursor = 4
            while cursor + 8 <= existing.count {
                let size = FLACCodec.readLE32(existing, at: cursor + 4)
                let start = cursor + 8
                guard start + size <= existing.count,
                      let id = String(data: existing.subdata(in: cursor..<(cursor + 4)), encoding: .isoLatin1)
                else {
                    throw AudioTagError.corruptedFile("Damaged WAV INFO list, file left unchanged")
                }
                entries.append((id, existing.subdata(in: start..<(start + size))))
                cursor = start + size + (size % 2)
            }
        }
        // A new list gets every field, an existing one only the edited ones
        let fields = existing == nil ? Set(TagField.allCases) : changedFields

        func set(_ field: TagField, _ id: String, _ value: String, replacing ids: [String]? = nil) {
            guard fields.contains(field) else { return }
            let ids = ids ?? [id]
            let position = entries.firstIndex { ids.contains($0.id) } ?? entries.count
            entries.removeAll { ids.contains($0.id) }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            entries.insert((id, Data(trimmed.utf8) + Data([0x00])), at: min(position, entries.count))
        }
        set(.title, "INAM", metadata.title)
        set(.artist, "IART", metadata.artist)
        set(.album, "IPRD", metadata.album)
        set(.year, "ICRD", ID3Codec.extractYear(metadata.year))
        set(.genre, "IGNR", metadata.genre)
        set(.comment, "ICMT", metadata.comment)
        set(.trackNumber, "ITRK", metadata.trackNumber, replacing: ["ITRK", "IPRT"])

        guard !entries.isEmpty else { return nil }
        var payload = Data("INFO".utf8)
        for entry in entries {
            payload.append(entry.id.data(using: .isoLatin1) ?? Data("JUNK".utf8))
            payload.append(contentsOf: FLACCodec.encodeLE32(entry.value.count))
            payload.append(entry.value)
            if entry.value.count % 2 != 0 { payload.append(0x00) }
        }
        return payload
    }
}
