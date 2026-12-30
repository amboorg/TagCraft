import Foundation
import XCTest

@testable import TagCraft

final class BatchToolsTests: XCTestCase {

    // MARK: - Helpers

    private func makeTrack(
        path: String,
        format: AudioFormat = .flac,
        title: String = "",
        artist: String = "",
        album: String = "",
        albumArtist: String = "",
        year: String = "",
        genre: String = "",
        trackNumber: String = "",
        trackTotal: String = "",
        discNumber: String = "",
        discTotal: String = "",
        comment: String = "",
        duration: TimeInterval = 215,
        bitrateKbps: Int = 980,
        sampleRateHz: Int = 44100
    ) -> AudioTrack {
        var meta = AudioMetadata()
        meta.title = title
        meta.artist = artist
        meta.album = album
        meta.albumArtist = albumArtist
        meta.year = year
        meta.genre = genre
        meta.trackNumber = trackNumber
        meta.trackTotal = trackTotal
        meta.discNumber = discNumber
        meta.discTotal = discTotal
        meta.comment = comment

        var props = AudioProperties()
        props.duration = duration
        props.bitrateKbps = bitrateKbps
        props.sampleRateHz = sampleRateHz

        return AudioTrack(
            url: URL(fileURLWithPath: path),
            format: format,
            properties: props,
            metadata: meta
        )
    }

    // MARK: - 1. Tags from Filename / Path

    func testFilenamePatternParsesNestedFoldersAndWindowsSeparators() {
        let posixPath = "/Music/Pink Floyd/1973 - The Dark Side of the Moon/1-04 - Time.flac"
        let res = FilenameTagPatternParser.parse(
            path: posixPath,
            pattern: "%artist%/%year% - %album%/%disc%-%track% - %title%"
        )
        XCTAssertTrue(res.matched)
        XCTAssertEqual(res.fields[.artist], "Pink Floyd")
        XCTAssertEqual(res.fields[.year], "1973")
        XCTAssertEqual(res.fields[.album], "The Dark Side of the Moon")
        XCTAssertEqual(res.fields[.discNumber], "1")
        XCTAssertEqual(res.fields[.trackNumber], "4")
        XCTAssertEqual(res.fields[.title], "Time")

        let winPath = #"C:\Library\Electronic\Daft Punk\02 - Aerodynamic.mp3"#
        let winRes = FilenameTagPatternParser.parse(
            path: winPath,
            pattern: #"%genre%\%albumartist%\%track% - %title%"#
        )
        XCTAssertTrue(winRes.matched)
        XCTAssertEqual(winRes.fields[.genre], "Electronic")
        XCTAssertEqual(winRes.fields[.albumArtist], "Daft Punk")
        XCTAssertEqual(winRes.fields[.trackNumber], "2")
        XCTAssertEqual(winRes.fields[.title], "Aerodynamic")
    }

    func testFilenamePatternSupportsIgnoreAndDetectsNonMatches() {
        let res = FilenameTagPatternParser.parse(
            path: "/Drops/WEB-2024 - Boards of Canada - Roygbiv.flac",
            pattern: "%ignore% - %artist% - %title%"
        )
        XCTAssertTrue(res.matched)
        XCTAssertEqual(res.fields[.artist], "Boards of Canada")
        XCTAssertEqual(res.fields[.title], "Roygbiv")
        XCTAssertEqual(res.fields.count, 2)

        let unmatched = FilenameTagPatternParser.parse(
            path: "/Drops/SingleTrackWithoutDash.mp3",
            pattern: "%track% - %artist% - %title%"
        )
        XCTAssertFalse(unmatched.matched)
        XCTAssertTrue(unmatched.fields.isEmpty)

        // Pattern requiring more directory levels than the path has
        let tooDeep = FilenameTagPatternParser.parse(
            path: "/01 - Song.mp3",
            pattern: "%artist%/%album%/%track% - %title%"
        )
        XCTAssertFalse(tooDeep.matched)
    }

    func testFilenamePatternRespectsOverwriteToggle() {
        let track = makeTrack(
            path: "/Music/03 - Radiohead - Subterranean Homesick Alien.flac",
            title: "Existing Title",
            artist: ""
        )

        let keepPreview = FilenameTagPatternParser.preview(
            tracks: [track],
            pattern: "%track% - %artist% - %title%",
            overwriteExisting: false
        )
        XCTAssertEqual(keepPreview.count, 1)
        XCTAssertTrue(keepPreview[0].matched)
        XCTAssertEqual(keepPreview[0].resultingMetadata.title, "Existing Title")
        XCTAssertEqual(keepPreview[0].resultingMetadata.artist, "Radiohead")
        XCTAssertEqual(keepPreview[0].resultingMetadata.trackNumber, "3")

        let overwritePreview = FilenameTagPatternParser.preview(
            tracks: [track],
            pattern: "%track% - %artist% - %title%",
            overwriteExisting: true
        )
        XCTAssertEqual(overwritePreview[0].resultingMetadata.title, "Subterranean Homesick Alien")
    }

    // MARK: - 2. Batch Find & Replace + Transform

    func testBatchFindReplacePlainCaseWholeWordAndLiteralDollar() {
        let t1 = makeTrack(
            path: "/a.mp3",
            title: "Feat. Guest (featuring someone)",
            artist: "Main Artist",
            comment: "Promo"
        )

        // Case-insensitive whole word "feat" should match "Feat" but NOT "featuring"
        let opts = BatchFindReplaceOptions(
            scope: .title,
            find: "feat",
            replace: "$1ft",
            caseSensitive: false,
            useRegex: false,
            wholeWord: true,
            transform: .none
        )
        let preview = BatchFindReplaceEngine.preview(tracks: [t1], options: opts)
        XCTAssertNil(preview.regexError)
        XCTAssertEqual(preview.totalMatches, 1)
        XCTAssertEqual(preview.affectedTracks.count, 1)
        // Literal "$1" must NOT be expanded in non-regex mode
        XCTAssertEqual(preview.affectedTracks[0].resultingMetadata.title, "$1ft. Guest (featuring someone)")
        // Untouched fields remain identical
        XCTAssertEqual(preview.affectedTracks[0].resultingMetadata.artist, "Main Artist")
        XCTAssertEqual(preview.affectedTracks[0].resultingMetadata.comment, "Promo")

        // Case-sensitive "feat" should NOT match "Feat"
        var csOpts = opts
        csOpts.caseSensitive = true
        let csPreview = BatchFindReplaceEngine.preview(tracks: [t1], options: csOpts)
        XCTAssertEqual(csPreview.totalMatches, 0)
        XCTAssertTrue(csPreview.affectedTracks.isEmpty)
    }

    func testBatchFindReplaceRegexCaptureGroupsAndInvalidRegexSafety() {
        let track = makeTrack(
            path: "/b.flac",
            title: "Time (2011 Remaster)",
            album: "Dark Side (2011 Remaster)"
        )

        let regexOpts = BatchFindReplaceOptions(
            scope: .allText,
            find: #"\((\d{4}) Remaster\)"#,
            replace: "[$1]",
            caseSensitive: false,
            useRegex: true,
            wholeWord: false,
            transform: .none
        )
        let preview = BatchFindReplaceEngine.preview(tracks: [track], options: regexOpts)
        XCTAssertNil(preview.regexError)
        XCTAssertEqual(preview.totalMatches, 2)
        XCTAssertEqual(preview.affectedTracks[0].resultingMetadata.title, "Time [2011]")
        XCTAssertEqual(preview.affectedTracks[0].resultingMetadata.album, "Dark Side [2011]")

        // Invalid regex must safely return regexError without crashing
        let badOpts = BatchFindReplaceOptions(
            scope: .allText,
            find: "(unclosed[group",
            replace: "x",
            caseSensitive: false,
            useRegex: true,
            wholeWord: false,
            transform: .none
        )
        let badPreview = BatchFindReplaceEngine.preview(tracks: [track], options: badOpts)
        XCTAssertNotNil(badPreview.regexError)
        XCTAssertTrue(badPreview.affectedTracks.isEmpty)
    }

    func testBatchQuickTransforms() {
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.titleCase, to: "don't stop believing (live)"), "Don't Stop Believing (Live)")
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.titleCase, to: "привет мир"), "Привет Мир")
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.sentenceCase, to: "HELLO WORLD. HOW ARE YOU?"), "Hello world. How are you?")
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.uppercase, to: "daft punk"), "DAFT PUNK")
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.lowercase, to: "DAFT PUNK"), "daft punk")
        XCTAssertEqual(BatchFindReplaceEngine.applyTransform(.trimCollapse, to: "  Hello   world \t test  "), "Hello world test")

        let track = makeTrack(path: "/c.mp3", title: "Daft Punk", artist: "Harder Better")
        let swapOpts = BatchFindReplaceOptions(scope: .title, transform: .swapArtistTitle)
        let swapPreview = BatchFindReplaceEngine.preview(tracks: [track], options: swapOpts)
        XCTAssertEqual(swapPreview.affectedTracks.count, 1)
        XCTAssertEqual(swapPreview.affectedTracks[0].resultingMetadata.artist, "Daft Punk")
        XCTAssertEqual(swapPreview.affectedTracks[0].resultingMetadata.title, "Harder Better")
    }

    // MARK: - 3. Organize Files into Folders

    func testOrganizeSanitizationPathTraversalAndFallbacks() {
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent(#"AC/DC: "Live" *?<>|..."#), "AC DC Live")
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent("CON"), "CON_")
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent(".."), "")
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent("  Album...  "), "Album")

        // Empty tags fallback to Unknown Artist / Unknown Album
        let untagged = makeTrack(path: "/inbox/song.flac")
        let comps = FileOrganizerEngine.proposedRelativeComponents(
            for: untagged,
            template: "%albumartist%/%year% - %album%/%track% - %title%"
        )
        XCTAssertEqual(comps, ["Unknown Artist", "Unknown Album", "song.flac"])

        // Path traversal in template and tags cannot escape destination root
        let evil = makeTrack(
            path: "/inbox/evil.mp3",
            title: "../../etc/passwd",
            artist: "../Outside",
            album: "..\\..\\Hack"
        )
        let root = URL(fileURLWithPath: "/tmp/music_root")
        let preview = FileOrganizerEngine.preview(
            tracks: [evil],
            destinationRoot: root,
            template: "../../%artist%/%album%/%title%",
            collisionPolicy: .suffix
        )
        XCTAssertEqual(preview.count, 1)
        XCTAssertTrue(FileOrganizerEngine.isPathInsideRoot(preview[0].destinationURL, root: root))
        XCTAssertFalse(preview[0].destinationURL.path.contains(".."))
    }

    func testOrganizeCollisionsMoveCopyAndEmptyFolderPruning() throws {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory.appendingPathComponent("tagcraft-org-\(UUID().uuidString)")
        let srcDir = tempBase.appendingPathComponent("Inbox/SubFolder")
        let keepDir = tempBase.appendingPathComponent("InboxKeep")
        let destRoot = tempBase.appendingPathComponent("Library")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: keepDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempBase) }

        let fileA = srcDir.appendingPathComponent("a.flac")
        let fileB = srcDir.appendingPathComponent("b.flac")
        let fileKeep = keepDir.appendingPathComponent("c.flac")
        let extraNote = keepDir.appendingPathComponent("notes.txt")
        try Data("audio-a".utf8).write(to: fileA)
        try Data("audio-b".utf8).write(to: fileB)
        try Data("audio-c".utf8).write(to: fileKeep)
        try Data("keep folder".utf8).write(to: extraNote)

        // Two tracks with identical tags -> batch collision!
        let trackA = makeTrack(path: fileA.path, title: "Intro", artist: "Artist", album: "Debut", year: "2020", trackNumber: "1")
        let trackB = makeTrack(path: fileB.path, title: "Intro", artist: "Artist", album: "Debut", year: "2020", trackNumber: "1")
        let trackC = makeTrack(path: fileKeep.path, title: "Outro", artist: "Artist", album: "Debut", year: "2020", trackNumber: "2")

        // Preview with skip policy
        let skipPlan = FileOrganizerEngine.preview(
            tracks: [trackA, trackB],
            destinationRoot: destRoot,
            template: "%artist%/%year% - %album%/%track% - %title%",
            collisionPolicy: .skip
        )
        XCTAssertEqual(skipPlan[0].status, .ready)
        XCTAssertEqual(skipPlan[1].status, .collisionSkip)

        // Execute move with suffix policy + prune empty source folders
        let summary = FileOrganizerEngine.execute(
            tracks: [trackA, trackB, trackC],
            destinationRoot: destRoot,
            template: "%artist%/%year% - %album%/%track% - %title%",
            mode: .move,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: true
        )
        XCTAssertEqual(summary.succeededCount, 3)
        XCTAssertEqual(summary.failedCount, 0)

        let expectedA = destRoot.appendingPathComponent("Artist/2020 - Debut/01 - Intro.flac")
        let expectedB = destRoot.appendingPathComponent("Artist/2020 - Debut/01 - Intro (2).flac")
        let expectedC = destRoot.appendingPathComponent("Artist/2020 - Debut/02 - Outro.flac")
        XCTAssertTrue(fm.fileExists(atPath: expectedA.path))
        XCTAssertTrue(fm.fileExists(atPath: expectedB.path))
        XCTAssertTrue(fm.fileExists(atPath: expectedC.path))

        // Truly empty source folder (Inbox/SubFolder and Inbox) must be removed
        XCTAssertFalse(fm.fileExists(atPath: srcDir.path))
        // Non-empty folder (InboxKeep still has notes.txt) must NOT be removed
        XCTAssertTrue(fm.fileExists(atPath: keepDir.path))
        XCTAssertTrue(fm.fileExists(atPath: extraNote.path))
    }

    // MARK: - 4. Export Tracklist (CSV, M3U8, TXT)

    func testExportCSV_M3U8_TXT() {
        let t1 = makeTrack(
            path: "/Music/01 - Air.flac",
            format: .flac,
            title: "Hello, \"World\"",
            artist: "Daft Punk",
            album: "Discovery",
            albumArtist: "Daft Punk",
            year: "2001",
            genre: "Electronic",
            trackNumber: "1",
            trackTotal: "14",
            discNumber: "1",
            discTotal: "1",
            duration: 320,
            bitrateKbps: 1024,
            sampleRateHz: 44100
        )
        let t2 = makeTrack(
            path: "/Music/02 - Track Two.mp3",
            format: .mp3,
            title: "Nightcall",
            artist: "",
            album: "OutRun",
            duration: 258,
            bitrateKbps: 320,
            sampleRateHz: 48000
        )

        // CSV (RFC 4180)
        let csv = TracklistExporter.exportCSV(tracks: [t1, t2])
        XCTAssertTrue(csv.contains("\r\n"))
        let rows = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0], "Track,Disc,Artist,Album Artist,Title,Album,Year,Genre,Duration,Format,Bitrate/Sample Rate,Filename")
        XCTAssertTrue(rows[1].contains(#""Hello, ""World""""#))
        XCTAssertTrue(rows[1].contains("1/14,1/1,Daft Punk,Daft Punk"))
        XCTAssertTrue(rows[1].contains("5:20,FLAC,1024 kbps / 44.1 kHz,01 - Air.flac"))
        XCTAssertTrue(rows[2].contains("4:18,MP3,320 kbps / 48 kHz,02 - Track Two.mp3"))

        // M3U8
        let m3u = TracklistExporter.exportM3U8(tracks: [t1, t2])
        let m3uLines = m3u.components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(m3uLines[0], "#EXTM3U")
        XCTAssertEqual(m3uLines[1], #"#EXTINF:320,Daft Punk - Hello, "World""#)
        XCTAssertEqual(m3uLines[2], "/Music/01 - Air.flac")
        XCTAssertEqual(m3uLines[3], "#EXTINF:258,Nightcall")
        XCTAssertEqual(m3uLines[4], "/Music/02 - Track Two.mp3")

        // TXT
        let txt = TracklistExporter.exportTXT(tracks: [t1, t2])
        let txtLines = txt.components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(txtLines[0], #"01. Daft Punk - Hello, "World""#)
        XCTAssertEqual(txtLines[1], "02. Nightcall")
    }
}
