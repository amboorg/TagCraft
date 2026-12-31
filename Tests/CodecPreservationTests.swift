import Foundation
import XCTest

@testable import TagCraft

/// Changing only the title must leave the audio and every foreign tag untouched.
/// All test files are built here byte by byte and live in a temporary folder.
final class CodecPreservationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagcraft-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - One test per format

    func testMP3() throws {
        let audio = mpegAudio()
        let id3v1 = Data("TAG".utf8) + Data(count: 125)
        let (tag, foreign) = id3Tag(major: 3)
        try check(
            file: "track.mp3", format: .mp3,
            content: tag + audio + id3v1,
            foreign: foreign,
            read: { try ID3Codec.read(from: $0) },
            verifyAudio: { output in
                XCTAssertEqual(output.suffix(from: self.id3Size(output)), audio + id3v1)
            }
        )
    }

    func testFLAC() throws {
        let audio = Data([0xFF, 0xF8, 0x69, 0x08]) + noise(4000)
        var streamInfo = Data(count: 34)
        streamInfo[10] = 0x0A
        streamInfo[11] = 0xC4
        streamInfo[12] = 0x42
        let comments = vorbisComments()
        let application = flacBlock(2, Data("SeRa".utf8) + noise(64))
        let back = flacBlock(6, flacPicture(type: 4))
        let front = flacBlock(6, flacPicture(type: 3))
        let content = Data("fLaC".utf8)
            + flacBlock(0, streamInfo)
            + flacBlock(4, comments.block)
            + application + front + back
            + flacBlock(1, Data(count: 64), last: true)
            + audio

        try check(
            file: "track.flac", format: .flac,
            content: content,
            foreign: comments.foreign + [
                ("APPLICATION block", application),
                ("front cover", front),
                ("back cover", back),
                ("STREAMINFO", flacBlock(0, streamInfo))
            ],
            read: { try FLACCodec.read(from: $0).0 },
            verifyAudio: { output in
                var cursor = 4
                var isLast = false
                while !isLast {
                    isLast = output[cursor] & 0x80 != 0
                    cursor += 4 + (Int(output[cursor + 1]) << 16 | Int(output[cursor + 2]) << 8 | Int(output[cursor + 3]))
                }
                XCTAssertEqual(output.suffix(from: cursor), audio)
            }
        )
    }

    func testM4A() throws {
        let audio = noise(4000)
        let title = atom("©nam", dataAtom(1, Data("Old Title".utf8)))
        let artists = atom("©ART", dataAtom(1, Data("First Artist".utf8)) + dataAtom(1, Data("Second Artist".utf8)))
        let smpb = freeform("iTunSMPB", " 00000000 00000840 000001C4")
        let mbid = freeform("MusicBrainz Track Id", "6f9b1c2e-0000-4000-8000-000000000001")
        let serato = freeform("serato_overview", "opaque")
        let covers = atom("covr", dataAtom(13, picture(0x11)) + dataAtom(13, picture(0x22)))
        let tempo = atom("tmpo", dataAtom(21, Data([0x00, 0x80])))
        let ilst = atom("ilst", title + artists + covers + tempo + smpb + mbid + serato)
        let hdlr = atom("hdlr", Data(count: 8) + Data("mdirappl".utf8) + Data(count: 9))
        let udta = atom("udta", atom("meta", Data(count: 4) + hdlr + ilst))

        // moov sits before mdat, so the chunk offset has to follow the audio when moov grows
        func moov(chunkOffset: Int) -> Data {
            let stco = atom("stco", Data(count: 4) + be32(1) + be32(chunkOffset))
            let trak = atom("trak", atom("mdia", atom("minf", atom("stbl", stco))))
            return atom("moov", atom("mvhd", Data(count: 100)) + trak + udta)
        }
        let ftyp = atom("ftyp", Data("M4A ".utf8) + Data(count: 4) + Data("M4A isom".utf8))
        let chunkOffset = ftyp.count + moov(chunkOffset: 0).count + 8
        let content = ftyp + moov(chunkOffset: chunkOffset) + atom("mdat", audio)

        try check(
            file: "track.m4a", format: .m4a,
            content: content,
            foreign: [
                ("two artists", artists), ("front and back cover", covers), ("tmpo", tempo),
                ("iTunSMPB", smpb), ("MusicBrainz ID", mbid), ("Serato data", serato)
            ],
            read: { try MP4Codec.read(from: $0) },
            verifyAudio: { output in
                XCTAssertEqual(output.suffix(audio.count + 8), self.atom("mdat", audio))
                guard let stco = output.range(of: Data("stco".utf8)) else { return XCTFail("stco is gone") }
                let offset = self.readBE32(output, at: stco.upperBound + 8)
                XCTAssertEqual(offset, output.count - audio.count, "chunk offset no longer points at the audio")
            }
        )
    }

    func testWAV() throws {
        let audio = noise(4000)
        let (content, foreign) = wavFile(audio: audio)
        try check(
            file: "track.wav", format: .wav,
            content: content,
            foreign: foreign,
            read: { try RIFFCodec.readWAV(from: $0) },
            verifyAudio: { output in
                XCTAssertNotNil(output.range(of: self.riffChunk("data", audio)))
                XCTAssertEqual(self.readLE32(output, at: 4), output.count - 8, "wrong RIFF size")
            }
        )
    }

    func testAIFF() throws {
        let sound = Data(count: 8) + noise(4000)
        let (tag, foreign) = id3Tag(major: 3)
        let comm = aiffChunk("COMM", noise(18))
        let annotation = aiffChunk("ANNO", Data("made by another program".utf8))
        let body = Data("AIFF".utf8) + comm + aiffChunk("SSND", sound) + annotation + aiffChunk("ID3 ", tag)

        try check(
            file: "track.aiff", format: .aiff,
            content: Data("FORM".utf8) + be32(body.count) + body,
            foreign: foreign + [("COMM chunk", comm), ("ANNO chunk", annotation)],
            read: { try RIFFCodec.readAIFF(from: $0) },
            verifyAudio: { output in
                XCTAssertNotNil(output.range(of: self.aiffChunk("SSND", sound)))
                XCTAssertEqual(self.readBE32(output, at: 4), output.count - 8, "wrong FORM size")
            }
        )
    }

    func testOggVorbis() throws {
        let comments = vorbisComments(includePictures: true)
        let identification = Data([0x01]) + Data("vorbis".utf8) + noise(23)
        let commentPacket = Data([0x03]) + Data("vorbis".utf8) + comments.block + Data([0x01])
        let setup = Data([0x05]) + Data("vorbis".utf8) + noise(120)
        try checkOgg(
            file: "track.ogg", format: .ogg,
            headers: oggPage([identification], sequence: 0, flags: 0x02)
                + oggPage([commentPacket, setup], sequence: 1),
            foreign: comments.foreign + [("setup header", setup)]
        )
    }

    func testOpus() throws {
        let comments = vorbisComments(includePictures: true)
        let head = Data("OpusHead".utf8) + Data([1, 2]) + noise(9)
        try checkOgg(
            file: "track.opus", format: .opus,
            headers: oggPage([head], sequence: 0, flags: 0x02)
                + oggPage([Data("OpusTags".utf8) + comments.block], sequence: 1),
            foreign: comments.foreign
        )
    }

    // MARK: - Multi-value Vorbis Comments (artwork-only & field edits)

    func testFLACArtworkOnlySavePreservesMultiValueArtistsAndVorbisCommentBlock() throws {
        let audio = Data([0xFF, 0xF8, 0x69, 0x08]) + noise(4000)
        var streamInfo = Data(count: 34)
        streamInfo[10] = 0x0A
        streamInfo[11] = 0xC4
        streamInfo[12] = 0x42

        let commentsData = rawVorbisCommentBlock(entries: [
            "ARTIST=Artist A",
            "ARTIST=Artist B",
            "ALBUMARTIST=Artist A",
            "TITLE=Track One"
        ])
        let commentBlock = flacBlock(4, commentsData)
        let oldFront = flacBlock(6, flacPicture(type: 3))
        let content = Data("fLaC".utf8)
            + flacBlock(0, streamInfo)
            + commentBlock
            + oldFront
            + flacBlock(1, Data(count: 64), last: true)
            + audio

        let url = folder.appendingPathComponent("multi-artist.flac")
        try content.write(to: url)

        var meta = try FLACCodec.read(from: url).0
        XCTAssertEqual(meta.artist, "Artist A; Artist B")
        XCTAssertEqual(meta.albumArtist, "Artist A")

        let newCover = ArtworkData(data: picture(0x99), mimeType: "image/jpeg")
        meta.artwork = newCover
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.artwork], format: .flac, to: url)

        let output = try Data(contentsOf: url)
        // Entire VORBIS_COMMENT block must stay byte-for-byte untouched when only artwork changed
        XCTAssertNotNil(output.range(of: commentBlock), "VORBIS_COMMENT block was altered on artwork-only save")

        let rawComments = try XCTUnwrap(extractFLACVorbisComments(from: output))
        XCTAssertEqual(rawComments.values(["ARTIST"]), ["Artist A", "Artist B"])
        XCTAssertEqual(rawComments.values(["ALBUMARTIST"]), ["Artist A"])

        let reloaded = try FLACCodec.read(from: url).0
        XCTAssertEqual(reloaded.artist, "Artist A; Artist B")
        XCTAssertEqual(reloaded.albumArtist, "Artist A")
        XCTAssertEqual(reloaded.artwork?.data, newCover.data)
    }

    func testOggAndOpusArtworkOnlySavePreservesMultiValueArtists() throws {
        let commentsData = rawVorbisCommentBlock(entries: [
            "ARTIST=Artist A",
            "ARTIST=Artist B",
            "ALBUMARTIST=Artist A",
            "TITLE=Track One"
        ])
        let audio = oggPage([noise(2000)], sequence: 2, granule: 960, flags: 0x04)

        let oggHeader = oggPage([Data([0x01]) + Data("vorbis".utf8) + noise(23)], sequence: 0, flags: 0x02)
            + oggPage([Data([0x03]) + Data("vorbis".utf8) + commentsData + Data([0x01]), Data([0x05]) + Data("vorbis".utf8) + noise(80)], sequence: 1)
        let opusHeader = oggPage([Data("OpusHead".utf8) + Data([1, 2]) + noise(9)], sequence: 0, flags: 0x02)
            + oggPage([Data("OpusTags".utf8) + commentsData], sequence: 1)

        for (file, format, header) in [("multi.ogg", AudioFormat.ogg, oggHeader), ("multi.opus", AudioFormat.opus, opusHeader)] {
            let url = folder.appendingPathComponent(file)
            try (header + audio).write(to: url)

            var meta = try OggCodec.read(from: url)
            XCTAssertEqual(meta.artist, "Artist A; Artist B")
            XCTAssertEqual(meta.albumArtist, "Artist A")

            let newCover = ArtworkData(data: picture(0x77), mimeType: "image/jpeg")
            meta.artwork = newCover
            try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.artwork], format: format, to: url)

            let output = try Data(contentsOf: url)
            let artistEntryA = le32("ARTIST=Artist A".utf8.count) + Data("ARTIST=Artist A".utf8)
            let artistEntryB = le32("ARTIST=Artist B".utf8.count) + Data("ARTIST=Artist B".utf8)
            let albumArtistEntry = le32("ALBUMARTIST=Artist A".utf8.count) + Data("ALBUMARTIST=Artist A".utf8)
            XCTAssertNotNil(output.range(of: artistEntryA + artistEntryB), "\(file): separate ARTIST entries lost or merged")
            XCTAssertNotNil(output.range(of: albumArtistEntry), "\(file): ALBUMARTIST entry lost")

            let reloaded = try OggCodec.read(from: url)
            XCTAssertEqual(reloaded.artist, "Artist A; Artist B")
            XCTAssertEqual(reloaded.albumArtist, "Artist A")
            XCTAssertEqual(reloaded.artwork?.data, newCover.data)
        }
    }

    // MARK: - Damaged files

    func testTruncatedWAVIsRefusedAndNotTouched() throws {
        let (complete, _) = wavFile(audio: noise(4000))
        let truncated = complete.prefix(complete.count - 2000)
        let url = folder.appendingPathComponent("cut.wav")
        try Data(truncated).write(to: url)

        var metadata = try RIFFCodec.readWAV(from: url)
        metadata.title = "New Title"

        XCTAssertThrowsError(
            try AudioTagEngine.saveTrack(metadata: metadata, changedFields: [.title], format: .wav, to: url)
        )
        XCTAssertEqual(try Data(contentsOf: url), Data(truncated))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["cut.wav"])
    }

    // MARK: - Stage 2a Audit Fixes (#24, #25, #26, Repeated ID3 Frames)

    func testID3TotalWithoutNumberWritesZeroSlashAndReadsEmptyNumber() throws {
        // Unit assertions for #24
        XCTAssertEqual(ID3Codec.joinSlashPair("", "12"), "0/12")
        XCTAssertEqual(ID3Codec.joinSlashPair("3", "12"), "3/12")
        XCTAssertEqual(ID3Codec.joinSlashPair("3", ""), "3")
        XCTAssertEqual(ID3Codec.joinSlashPair("", ""), "")

        let p1 = ID3Codec.splitSlashPair("0/12")
        XCTAssertEqual(p1.0, "")
        XCTAssertEqual(p1.1, "12")
        let p2 = ID3Codec.splitSlashPair("00/12")
        XCTAssertEqual(p2.0, "")
        XCTAssertEqual(p2.1, "12")
        let p3 = ID3Codec.splitSlashPair("0")
        XCTAssertEqual(p3.0, "")
        XCTAssertEqual(p3.1, "")
        let p4 = ID3Codec.splitSlashPair("3/0")
        XCTAssertEqual(p4.0, "3")
        XCTAssertEqual(p4.1, "")

        // Full MP3 round-trip checking audio stream and foreign frames byte-for-byte
        let audio = mpegAudio()
        let id3v1 = Data("TAG".utf8) + Data(count: 125)
        let (tag, foreign) = id3Tag(major: 3)
        let url = folder.appendingPathComponent("total-only.mp3")
        try (tag + audio + id3v1).write(to: url)

        var meta = try ID3Codec.read(from: url)
        meta.trackNumber = ""
        meta.trackTotal = "12"
        meta.discNumber = ""
        meta.discTotal = "2"

        try AudioTagEngine.saveTrack(
            metadata: meta,
            changedFields: [.trackNumber, .trackTotal, .discNumber, .discTotal],
            format: .mp3,
            to: url
        )

        let output = try Data(contentsOf: url)
        XCTAssertNotNil(output.range(of: id3Frame("TRCK", Data([0x00]) + Data("0/12".utf8), major: 3)))
        XCTAssertNotNil(output.range(of: id3Frame("TPOS", Data([0x00]) + Data("0/2".utf8), major: 3)))

        let reloaded = try ID3Codec.read(from: url)
        XCTAssertEqual(reloaded.trackNumber, "")
        XCTAssertEqual(reloaded.trackTotal, "12")
        XCTAssertEqual(reloaded.discNumber, "")
        XCTAssertEqual(reloaded.discTotal, "2")

        for (name, bytes) in foreign {
            XCTAssertNotNil(output.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(output.suffix(from: id3Size(output)), audio + id3v1)
    }

    func testMP4LabelEditRemovesBothLabelAndPublisherAndPreservesForeignAtoms() throws {
        let audio = noise(4000)
        let title = atom("©nam", dataAtom(1, Data("Old Title".utf8)))
        let artists = atom("©ART", dataAtom(1, Data("First Artist".utf8)) + dataAtom(1, Data("Second Artist".utf8)))
        let smpb = freeform("iTunSMPB", " 00000000 00000840 000001C4")
        let mbid = freeform("MusicBrainz Track Id", "6f9b1c2e-0000-4000-8000-000000000001")
        let serato = freeform("serato_overview", "opaque")
        let covers = atom("covr", dataAtom(13, picture(0x11)) + dataAtom(13, picture(0x22)))
        let publisher = freeform("PUBLISHER", "Old Publisher")
        let oldLabel = freeform("LABEL", "Old Label")

        func buildM4A(extraAtoms: Data) -> Data {
            let ilst = atom("ilst", title + artists + covers + smpb + mbid + serato + extraAtoms)
            let hdlr = atom("hdlr", Data(count: 8) + Data("mdirappl".utf8) + Data(count: 9))
            let udta = atom("udta", atom("meta", Data(count: 4) + hdlr + ilst))
            func moov(chunkOffset: Int) -> Data {
                let stco = atom("stco", Data(count: 4) + be32(1) + be32(chunkOffset))
                let trak = atom("trak", atom("mdia", atom("minf", atom("stbl", stco))))
                return atom("moov", atom("mvhd", Data(count: 100)) + trak + udta)
            }
            let ftyp = atom("ftyp", Data("M4A ".utf8) + Data(count: 4) + Data("M4A isom".utf8))
            let chunkOffset = ftyp.count + moov(chunkOffset: 0).count + 8
            return ftyp + moov(chunkOffset: chunkOffset) + atom("mdat", audio)
        }

        let foreign: [(String, Data)] = [
            ("title", title), ("two artists", artists), ("covers", covers),
            ("iTunSMPB", smpb), ("MusicBrainz ID", mbid), ("Serato data", serato)
        ]

        // Case A: file has PUBLISHER before LABEL -> editing Label must remove both and write LABEL
        let urlA = folder.appendingPathComponent("pub-and-label.m4a")
        try buildM4A(extraAtoms: publisher + oldLabel).write(to: urlA)

        var metaA = try MP4Codec.read(from: urlA)
        XCTAssertEqual(metaA.label, "Old Publisher")
        metaA.label = "New Label"
        try AudioTagEngine.saveTrack(metadata: metaA, changedFields: [.label], format: .m4a, to: urlA)

        let outA = try Data(contentsOf: urlA)
        XCTAssertEqual(try MP4Codec.read(from: urlA).label, "New Label")
        XCTAssertNil(outA.range(of: Data("PUBLISHER".utf8)), "PUBLISHER atom must be removed when editing Label")
        XCTAssertNil(outA.range(of: Data("Old Label".utf8)), "Old LABEL atom must be replaced")
        for (name, bytes) in foreign {
            XCTAssertNotNil(outA.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(outA.suffix(audio.count + 8), atom("mdat", audio))

        // Clearing Label on a PUBLISHER-only file must remove PUBLISHER cleanly
        let urlB = folder.appendingPathComponent("pub-only.m4a")
        try buildM4A(extraAtoms: publisher).write(to: urlB)

        var metaB = try MP4Codec.read(from: urlB)
        XCTAssertEqual(metaB.label, "Old Publisher")
        metaB.label = ""
        try AudioTagEngine.saveTrack(metadata: metaB, changedFields: [.label], format: .m4a, to: urlB)

        let outB = try Data(contentsOf: urlB)
        XCTAssertEqual(try MP4Codec.read(from: urlB).label, "")
        XCTAssertNil(outB.range(of: Data("PUBLISHER".utf8)))
        XCTAssertNil(outB.range(of: Data("LABEL".utf8)))
        for (name, bytes) in foreign {
            XCTAssertNotNil(outB.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(outB.suffix(audio.count + 8), atom("mdat", audio))
    }

    func testID3FirstWriteMigratesVisibleID3v1ValuesIntoID3v2AndPreservesAudioAndForeignFrames() throws {
        func padded(_ text: String, length: Int) -> Data {
            var d = Data(text.utf8.prefix(length))
            if d.count < length { d.append(Data(count: length - d.count)) }
            return d
        }

        // Build valid ID3v1.1 block
        var id3v1 = Data("TAG".utf8)
        id3v1 += padded("V1 Title", length: 30)
        id3v1 += padded("V1 Artist", length: 30)
        id3v1 += padded("V1 Album", length: 30)
        id3v1 += padded("1999", length: 4)
        id3v1 += padded("V1 Comment", length: 28)
        id3v1 += Data([0x00, 5, 17]) // track 5, genre 17 ("Rock")
        XCTAssertEqual(id3v1.count, 128)

        let audio = mpegAudio()
        let priv = id3Frame("PRIV", Data("TRAKTOR4\0".utf8) + noise(64), major: 3)
        let geob = id3Frame("GEOB", Data([0x00]) + Data("application/octet-stream\0\0Serato\0".utf8) + noise(64), major: 3)
        let apic = id3Frame("APIC", Data([0x00]) + Data("image/jpeg".utf8) + Data([0, 3, 0]) + picture(0x33), major: 3)
        let foreign: [(String, Data)] = [("PRIV", priv), ("GEOB", geob), ("APIC", apic)]

        // Existing ID3v2 with empty title/artist/album (only foreign frames + cover art) + ID3v1 fallback
        let frames = priv + geob + apic + Data(count: 128)
        let v2Tag = Data("ID3".utf8) + Data([3, 0, 0]) + syncsafe(frames.count) + frames

        let url = folder.appendingPathComponent("v1-fallback.mp3")
        try (v2Tag + audio + id3v1).write(to: url)

        var meta = try ID3Codec.read(from: url)
        XCTAssertEqual(meta.title, "V1 Title")
        XCTAssertEqual(meta.artist, "V1 Artist")
        XCTAssertEqual(meta.album, "V1 Album")
        XCTAssertEqual(meta.year, "1999")
        XCTAssertEqual(meta.comment, "V1 Comment")
        XCTAssertEqual(meta.trackNumber, "5")
        XCTAssertEqual(meta.genre, "Rock")
        XCTAssertNotNil(meta.artwork)

        // User edits ONLY title; all other visible ID3v1 fields must be carried into ID3v2 instead of disappearing
        meta.title = "Edited Title"
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.title], format: .mp3, to: url)

        let output = try Data(contentsOf: url)
        let reloaded = try ID3Codec.read(from: url)
        XCTAssertEqual(reloaded.title, "Edited Title")
        XCTAssertEqual(reloaded.artist, "V1 Artist")
        XCTAssertEqual(reloaded.album, "V1 Album")
        XCTAssertEqual(reloaded.year, "1999")
        XCTAssertEqual(reloaded.comment, "V1 Comment")
        XCTAssertEqual(reloaded.trackNumber, "5")
        XCTAssertEqual(reloaded.genre, "Rock")
        XCTAssertEqual(reloaded.artwork?.data, picture(0x33))

        let v2Only = try XCTUnwrap(ID3Codec.parseID3v2(from: output))
        XCTAssertEqual(v2Only.artist, "V1 Artist")
        XCTAssertEqual(v2Only.album, "V1 Album")
        XCTAssertEqual(v2Only.year, "1999")
        XCTAssertEqual(v2Only.comment, "V1 Comment")
        XCTAssertEqual(v2Only.trackNumber, "5")
        XCTAssertEqual(v2Only.genre, "Rock")

        for (name, bytes) in foreign {
            XCTAssertNotNil(output.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(output.suffix(from: id3Size(output)), audio + id3v1)
    }

    func testID3RepeatedFramesReadJoinedPreserveWhenUntouchedAndWriteMultiValueOnEdit() throws {
        func latin(_ text: String) -> Data { Data([0x00]) + Data(text.utf8) }
        let tpe1A = id3Frame("TPE1", latin("Artist A"), major: 3)
        let tpe1B = id3Frame("TPE1", latin("Artist B"), major: 3)
        let tit2 = id3Frame("TIT2", latin("Old Title"), major: 3)
        let geob = id3Frame("GEOB", latin("application/octet-stream") + Data("\0\0Serato\0".utf8) + noise(80), major: 3)
        let priv = id3Frame("PRIV", Data("TRAKTOR4\0".utf8) + noise(64), major: 3)
        let smpb = id3Frame("COMM", Data([0]) + Data("engiTunSMPB\0 00000000 00000840".utf8), major: 3)
        let apic = id3Frame("APIC", latin("image/jpeg") + Data([0, 3, 0]) + picture(0x44), major: 3)

        let body = tit2 + tpe1A + tpe1B + geob + priv + smpb + apic + Data(count: 128)
        let tag = Data("ID3".utf8) + Data([3, 0, 0]) + syncsafe(body.count) + body
        let audio = mpegAudio()
        let url = folder.appendingPathComponent("repeated-tpe1.mp3")
        try (tag + audio).write(to: url)

        // 1. Reading must join repeated TPE1 frames as "Artist A; Artist B"
        var meta = try ID3Codec.read(from: url)
        XCTAssertEqual(meta.artist, "Artist A; Artist B")
        XCTAssertEqual(meta.title, "Old Title")

        // 2. Editing only title must preserve both TPE1 frames, foreign frames, and audio byte-for-byte
        meta.title = "New Title"
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.title], format: .mp3, to: url)

        let afterTitle = try Data(contentsOf: url)
        XCTAssertNotNil(afterTitle.range(of: tpe1A + tpe1B), "Untouched repeated TPE1 frames must stay byte-for-byte")
        for (name, bytes) in [("GEOB", geob), ("PRIV", priv), ("iTunSMPB", smpb), ("APIC", apic)] {
            XCTAssertNotNil(afterTitle.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(afterTitle.suffix(from: id3Size(afterTitle)), audio)
        XCTAssertEqual(try ID3Codec.read(from: url).artist, "Artist A; Artist B")

        // 3. Editing artist must store multiple values (NUL-separated), preserving foreign frames and audio byte-for-byte
        meta.artist = "Artist A; Artist C"
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.artist], format: .mp3, to: url)

        let afterArtist = try Data(contentsOf: url)
        let expectedMultiFrame = id3Frame("TPE1", latin("Artist A\0Artist C"), major: 3)
        XCTAssertNotNil(afterArtist.range(of: expectedMultiFrame), "Edited repeated TPE1 must be saved as multiple values")
        XCTAssertEqual(try ID3Codec.read(from: url).artist, "Artist A; Artist C")
        for (name, bytes) in [("GEOB", geob), ("PRIV", priv), ("iTunSMPB", smpb), ("APIC", apic)] {
            XCTAssertNotNil(afterArtist.range(of: bytes), "\(name) was lost or altered")
        }
        XCTAssertEqual(afterArtist.suffix(from: id3Size(afterArtist)), audio)
    }

    // MARK: - Lyrics

    func testLyricsFrameHasNoDescriptionAndTheEncodingOfTheTagVersion() throws {
        let text = "[00:01.00]Привет\n[00:02.00]мир"
        let utf16 = Data([0xFF, 0xFE]) + text.data(using: .utf16LittleEndian)!
        let bodies: [(Int, Data)] = [
            (3, Data([1]) + Data("eng".utf8) + Data([0xFF, 0xFE, 0, 0]) + utf16),
            (4, Data([3]) + Data("eng".utf8) + Data([0]) + Data(text.utf8))
        ]
        for (major, body) in bodies {
            let url = folder.appendingPathComponent("v2\(major).mp3")
            try (id3Tag(major: major).tag + mpegAudio()).write(to: url)
            var meta = try ID3Codec.read(from: url)
            meta.lyrics = text
            try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.lyrics], format: .mp3, to: url)
            XCTAssertNotNil(
                try Data(contentsOf: url).range(of: id3Frame("USLT", body, major: major)), "wrong USLT in v2.\(major)"
            )
        }
    }

    func testOnlyTheDisplayedLyricsFrameIsReplaced() throws {
        func uslt(_ language: String, _ description: String, _ text: String) -> Data {
            id3Frame("USLT", Data([0]) + Data("\(language)\(description)\0\(text)".utf8), major: 3)
        }
        let translation = uslt("deu", "Translation", "Zeile")
        let frames = translation + uslt("fra", "", "Ligne") + id3Frame("TIT2", Data("\0Title".utf8), major: 3)
        let url = folder.appendingPathComponent("languages.mp3")
        try (Data("ID3".utf8) + Data([3, 0, 0]) + syncsafe(frames.count) + frames + mpegAudio()).write(to: url)

        var meta = try ID3Codec.read(from: url)
        XCTAssertEqual(meta.lyrics, "Ligne")
        meta.lyrics = "New"
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.lyrics], format: .mp3, to: url)

        let output = try Data(contentsOf: url)
        XCTAssertNotNil(output.range(of: translation))
        XCTAssertNil(output.range(of: Data("Ligne".utf8)))
        XCTAssertNotNil(output.range(of: Data([1]) + Data("fra".utf8)), "the language must be kept")
        XCTAssertEqual(try ID3Codec.read(from: url).lyrics, "New")
    }

    func testVorbisLyricsKeepOtherEntriesAndReplaceUnsyncedOnes() throws {
        func saved(_ entries: [String], lyrics: String) throws -> [String] {
            var block = try XCTUnwrap(FLACCodec.VorbisCommentBlock(rawVorbisCommentBlock(entries: entries)))
            var meta = AudioMetadata()
            meta.lyrics = lyrics
            block.update(metadata: meta, changedFields: [.lyrics])
            return block.entries.map { String(decoding: $0, as: UTF8.self) }
        }

        XCTAssertEqual(
            try saved(["LYRICS=one", "ARTIST=A", "lyrics=two", "ARTIST=B", "UNSYNCEDLYRICS=three"], lyrics: "x;\ny"),
            ["LYRICS=x;\ny", "ARTIST=A", "lyrics=two", "ARTIST=B", "UNSYNCEDLYRICS=three"]
        )
        XCTAssertEqual(try saved(["UNSYNCEDLYRICS=old", "ARTIST=A"], lyrics: "new"), ["LYRICS=new", "ARTIST=A"])
        XCTAssertEqual(try saved(["ARTIST=A", "ARTIST=B"], lyrics: "new"), ["ARTIST=A", "ARTIST=B", "LYRICS=new"])
        XCTAssertEqual(try saved(["LYRICS=a", "ARTIST=A", "UNSYNCEDLYRICS=b"], lyrics: ""), ["ARTIST=A"])
    }

    func testWAVWithoutInfoListGetsNoneFromSavingLyrics() throws {
        let format = riffChunk("fmt ", Data([1, 0, 2, 0]) + le32(44100) + le32(176_400) + Data([4, 0, 16, 0]))
        let body = Data("WAVE".utf8) + format + riffChunk("data", noise(400))
        let original = Data("RIFF".utf8) + le32(body.count) + body
        let url = folder.appendingPathComponent("plain.wav")
        try original.write(to: url)
        var meta = AudioMetadata()
        meta.title = "Unsaved"
        meta.lyrics = "Text"
        try AudioTagEngine.saveTrack(metadata: meta, changedFields: [.lyrics], format: .wav, to: url)
        let output = try Data(contentsOf: url)
        XCTAssertNil(output.range(of: Data("LIST".utf8)))
        XCTAssertEqual(output.subdata(in: 8..<original.count), original.suffix(from: 8))
        XCTAssertEqual(try RIFFCodec.readWAV(from: url).lyrics, "Text")
    }

    // MARK: - Shared checks

    private func check(
        file: String,
        format: AudioFormat,
        content: Data,
        foreign: [(String, Data)],
        read: (URL) throws -> AudioMetadata,
        verifyAudio: (Data) -> Void
    ) throws {
        let url = folder.appendingPathComponent(file)
        try content.write(to: url)
        for (name, bytes) in foreign {
            XCTAssertNotNil(content.range(of: bytes), "broken test file: \(name) is missing before saving")
        }

        var expected = try read(url)
        XCTAssertEqual(expected.title, "Old Title")
        expected.title = "A Much Longer New Title"

        try AudioTagEngine.saveTrack(metadata: expected, changedFields: [.title], format: format, to: url)

        let output = try Data(contentsOf: url)
        XCTAssertEqual(try read(url), expected, "a field other than the title changed")
        for (name, bytes) in foreign {
            XCTAssertNotNil(output.range(of: bytes), "\(name) was lost or altered")
        }
        verifyAudio(output)

        // Lyrics: added, replaced by a longer text, removed. ";" separates values in other fields only.
        for lyrics in [Self.syncedLyrics, "Плейн; text\n\n" + Self.syncedLyrics + "\nおわり 🎵", ""] {
            expected.lyrics = lyrics
            try AudioTagEngine.saveTrack(metadata: expected, changedFields: [.lyrics], format: format, to: url)
            let output = try Data(contentsOf: url)
            XCTAssertEqual(try read(url), expected, "a field other than the lyrics changed")
            for (name, bytes) in foreign {
                XCTAssertNotNil(output.range(of: bytes), "\(name) was lost or altered by saving lyrics")
            }
            verifyAudio(output)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [file])
    }

    private static let syncedLyrics = "[ar:Кино]\n[00:12.34]Группа крови — на рукаве\n[00:17.05]\n[01:02.00]It's; a line"

    private func checkOgg(file: String, format: AudioFormat, headers: Data, foreign: [(String, Data)]) throws {
        let audio = oggPage([noise(3000)], sequence: 2, granule: 960)
            + oggPage([noise(3000)], sequence: 3, granule: 1920, flags: 0x04)
        try check(
            file: file, format: format,
            content: headers + audio,
            foreign: foreign,
            read: { try OggCodec.read(from: $0) },
            // Header pages may be repacked, which renumbers the audio pages and changes their checksums.
            // The audio itself (flags, position and packets) must be identical.
            verifyAudio: { output in
                let pages = self.oggPages(output)
                XCTAssertEqual(pages.suffix(2).map(\.content), self.oggPages(audio).map(\.content))
                XCTAssertEqual(pages.map(\.sequence), Array(0..<pages.count), "page numbers have a gap")
                XCTAssertTrue(pages.allSatisfy(\.hasValidChecksum))
            }
        )
    }

    private func oggPages(_ data: Data) -> [(content: Data, sequence: Int, hasValidChecksum: Bool)] {
        var pages: [(Data, Int, Bool)] = []
        var start = 0
        while start + 27 <= data.count {
            let page = Data(data.dropFirst(start))
            let segments = Int(page[26])
            let size = 27 + segments + page.subdata(in: 27..<(27 + segments)).reduce(0) { $0 + Int($1) }
            var blank = page.subdata(in: 0..<size)
            blank.replaceSubrange(22..<26, with: Data(count: 4))
            pages.append((
                page.subdata(in: 4..<14) + page.subdata(in: 26..<size),
                readLE32(page, at: 18),
                oggChecksum(blank) == readLE32(page, at: 22)
            ))
            start += size
        }
        XCTAssertEqual(start, data.count, "bytes left over after the last Ogg page")
        return pages
    }

    private func oggChecksum(_ page: Data) -> Int {
        var crc: UInt32 = 0
        for byte in page {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 { crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1 }
        }
        return Int(crc)
    }

    // MARK: - Builders

    private func noise(_ count: Int) -> Data {
        var state: UInt32 = UInt32(count) &+ 12345
        return Data((0..<count).map { _ in
            state = state &* 1_103_515_245 &+ 12345
            return UInt8(truncatingIfNeeded: state >> 16)
        })
    }

    private func picture(_ marker: UInt8) -> Data {
        Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: marker, count: 64) + Data([0xFF, 0xD9])
    }

    /// Ten MPEG-1 Layer III frames, 128 kbps, 44.1 kHz
    private func mpegAudio() -> Data {
        var audio = Data()
        for _ in 0..<10 { audio += Data([0xFF, 0xFB, 0x90, 0x00]) + noise(413) }
        return audio
    }

    private func be32(_ value: Int) -> Data {
        Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) })
    }

    private func le32(_ value: Int) -> Data {
        Data([0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) })
    }

    private func readBE32(_ data: Data, at offset: Int) -> Int {
        data.subdata(in: offset..<(offset + 4)).reduce(0) { $0 << 8 | Int($1) }
    }

    private func readLE32(_ data: Data, at offset: Int) -> Int {
        data.subdata(in: offset..<(offset + 4)).reversed().reduce(0) { $0 << 8 | Int($1) }
    }

    private func syncsafe(_ value: Int) -> Data {
        Data([21, 14, 7, 0].map { UInt8((value >> $0) & 0x7F) })
    }

    private func id3Size(_ data: Data) -> Int {
        10 + data.subdata(in: 6..<10).reduce(0) { $0 << 7 | Int($1) }
    }

    private func id3Frame(_ id: String, _ body: Data, major: Int) -> Data {
        Data(id.utf8) + (major == 4 ? syncsafe(body.count) : be32(body.count)) + Data([0, 0]) + body
    }

    private func id3Tag(major: Int) -> (tag: Data, foreign: [(String, Data)]) {
        func frame(_ id: String, _ body: Data) -> Data { id3Frame(id, body, major: major) }
        func latin(_ text: String) -> Data { Data([0x00]) + Data(text.utf8) }
        func apic(_ type: UInt8, _ marker: UInt8) -> Data {
            frame("APIC", latin("image/jpeg") + Data([0, type, 0]) + picture(marker))
        }

        let foreign: [(String, Data)] = [
            ("two artists", frame("TPE1", latin("First Artist\0Second Artist"))),
            ("GEOB", frame("GEOB", latin("application/octet-stream") + Data("\0\0Serato Markers2\0".utf8) + noise(200))),
            ("PRIV", frame("PRIV", Data("TRAKTOR4\0".utf8) + noise(120))),
            ("TXXX", frame("TXXX", latin("MusicBrainz Album Id\0b84ee12a-0000-4000-8000-000000000002"))),
            ("iTunSMPB", frame("COMM", Data([0]) + Data("engiTunSMPB\0 00000000 00000840 000001C4".utf8))),
            ("front cover", apic(3, 0x11)),
            ("back cover", apic(4, 0x22))
        ]
        var frames = frame("TIT2", latin("Old Title"))
        for (_, bytes) in foreign { frames += bytes }
        frames += Data(count: 256)
        let tag = Data("ID3".utf8) + Data([UInt8(major), 0, 0]) + syncsafe(frames.count) + frames
        return (tag, foreign)
    }

    private func riffChunk(_ id: String, _ payload: Data) -> Data {
        Data(id.utf8) + le32(payload.count) + payload + Data(count: payload.count % 2)
    }

    private func aiffChunk(_ id: String, _ payload: Data) -> Data {
        Data(id.utf8) + be32(payload.count) + payload + Data(count: payload.count % 2)
    }

    /// The audio chunk comes last, so cutting the file short cuts into the audio
    private func wavFile(audio: Data) -> (Data, [(String, Data)]) {
        let (tag, tagForeign) = id3Tag(major: 4)
        let format = riffChunk("fmt ", Data([1, 0, 2, 0]) + le32(44100) + le32(176_400) + Data([4, 0, 16, 0]))
        let broadcast = riffChunk("bext", noise(602))
        let software = riffChunk("ISFT", Data("Another Program\0".utf8))
        let info = riffChunk("LIST", Data("INFO".utf8) + riffChunk("INAM", Data("Old Title\0".utf8)) + software)
        let body = Data("WAVE".utf8) + format + broadcast + info + riffChunk("id3 ", tag) + riffChunk("data", audio)
        let foreign = tagForeign + [("fmt chunk", format), ("bext chunk", broadcast), ("INFO software", software)]
        return (Data("RIFF".utf8) + le32(body.count) + body, foreign)
    }

    private func flacPicture(type: Int) -> Data {
        let mime = Data("image/jpeg".utf8)
        let image = picture(UInt8(type))
        return be32(type) + be32(mime.count) + mime + be32(0) + be32(1) + be32(1) + be32(24) + be32(0)
            + be32(image.count) + image
    }

    private func rawVorbisCommentBlock(vendor: String = "reference libFLAC", entries: [String]) -> Data {
        func chunk(_ text: String) -> Data { le32(text.utf8.count) + Data(text.utf8) }
        var block = chunk(vendor) + le32(entries.count)
        for item in entries { block += chunk(item) }
        return block
    }

    private func extractFLACVorbisComments(from data: Data) -> FLACCodec.VorbisCommentBlock? {
        var cursor = 4
        var isLast = false
        while !isLast && cursor + 4 <= data.count {
            let header = data[cursor]
            isLast = (header & 0x80) != 0
            let type = header & 0x7F
            let size = (Int(data[cursor + 1]) << 16) | (Int(data[cursor + 2]) << 8) | Int(data[cursor + 3])
            cursor += 4
            guard cursor + size <= data.count else { return nil }
            if type == 4 {
                return FLACCodec.VorbisCommentBlock(data.subdata(in: cursor..<(cursor + size)))
            }
            cursor += size
        }
        return nil
    }

    private func flacBlock(_ type: UInt8, _ payload: Data, last: Bool = false) -> Data {
        let size = be32(payload.count).dropFirst()
        return Data([type | (last ? 0x80 : 0)]) + size + payload
    }

    private func vorbisComments(includePictures: Bool = false) -> (block: Data, foreign: [(String, Data)]) {
        func entry(_ text: String) -> Data { le32(text.utf8.count) + Data(text.utf8) }

        var foreign: [(String, Data)] = [
            ("two artists", entry("ARTIST=First Artist") + entry("ARTIST=Second Artist")),
            ("full date", entry("DATE=2019-03-07")),
            ("MusicBrainz ID", entry("MUSICBRAINZ_TRACKID=6f9b1c2e-0000-4000-8000-000000000001")),
            ("iTunSMPB", entry("ITUNSMPB= 00000000 00000840 000001C4")),
            ("Serato data", entry("SERATO_MARKERS_V2=" + noise(90).base64EncodedString()))
        ]
        if includePictures {
            foreign.append(("front cover", entry("METADATA_BLOCK_PICTURE=" + flacPicture(type: 3).base64EncodedString())))
            foreign.append(("back cover", entry("METADATA_BLOCK_PICTURE=" + flacPicture(type: 4).base64EncodedString())))
        }

        let vendor = "another encoder"
        // TITLE, plus one entry per foreign item, plus the second ARTIST
        let count = foreign.count + 2
        var block = entry(vendor) + le32(count) + entry("TITLE=Old Title")
        for (_, bytes) in foreign { block += bytes }
        return (block, foreign)
    }

    private func atom(_ type: String, _ payload: Data) -> Data {
        be32(payload.count + 8) + type.data(using: .isoLatin1)! + payload
    }

    private func dataAtom(_ kind: Int, _ value: Data) -> Data {
        atom("data", be32(kind) + Data(count: 4) + value)
    }

    private func freeform(_ name: String, _ value: String) -> Data {
        atom(
            "----",
            atom("mean", Data(count: 4) + Data("com.apple.iTunes".utf8))
                + atom("name", Data(count: 4) + Data(name.utf8))
                + dataAtom(1, Data(value.utf8))
        )
    }

    private func oggPage(_ packets: [Data], sequence: Int, granule: Int = 0, flags: UInt8 = 0) -> Data {
        var segments: [UInt8] = []
        var payload = Data()
        for packet in packets {
            var left = packet.count
            while left >= 255 {
                segments.append(255)
                left -= 255
            }
            segments.append(UInt8(left))
            payload += packet
        }

        var page = Data("OggS".utf8) + Data([0, flags])
        page += le32(granule) + le32(0)
        page += le32(0x1234_5678) + le32(sequence) + le32(0)
        page += Data([UInt8(segments.count)]) + Data(segments) + payload

        page.replaceSubrange(22..<26, with: le32(oggChecksum(page)))
        return page
    }
}
