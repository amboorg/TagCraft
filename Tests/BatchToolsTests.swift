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

    // MARK: - Stage 1 Audit Fixes (v1.4.2)

    func testMoveFileOnReadOnlyParentLeavesNoCopyAndNoTemp() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-move-\(UUID().uuidString)")
        let lockedDir = base.appendingPathComponent("locked")
        try fm.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)
            try? fm.removeItem(at: base)
        }

        let src = lockedDir.appendingPathComponent("a.flac")
        let dest = base.appendingPathComponent("a.flac")
        try Data("audio-payload".utf8).write(to: src)

        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedDir.path)
        XCTAssertThrowsError(try FileOrganizerEngine.moveFile(from: src, to: dest))
        XCTAssertThrowsError(try FileOrganizerEngine.copyThenRemove(from: src, to: dest))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedDir.path)

        XCTAssertTrue(fm.fileExists(atPath: src.path), "Source file must remain intact")
        XCTAssertFalse(fm.fileExists(atPath: dest.path), "Failed move must not leave a duplicate at dest")
        let entries = try fm.contentsOfDirectory(atPath: base.path)
        XCTAssertEqual(entries, ["locked"], "No orphaned .tmp files may remain")
    }

    func testMoveFileDoesNotOverwriteExistingDestinationAndCopyThenRemoveWorks() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-copy-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let src = base.appendingPathComponent("src.flac")
        let existing = base.appendingPathComponent("existing.flac")
        let moved = base.appendingPathComponent("moved.flac")
        try Data("source-bytes".utf8).write(to: src)
        try Data("existing-bytes".utf8).write(to: existing)

        XCTAssertThrowsError(try FileOrganizerEngine.moveFile(from: src, to: existing))
        XCTAssertEqual(try Data(contentsOf: existing), Data("existing-bytes".utf8))
        XCTAssertTrue(fm.fileExists(atPath: src.path))

        try FileOrganizerEngine.copyThenRemove(from: src, to: moved)
        XCTAssertFalse(fm.fileExists(atPath: src.path))
        XCTAssertEqual(try Data(contentsOf: moved), Data("source-bytes".utf8))
    }

    func testPruneEmptyDirectoriesProtectsOpenedFoldersAndHandlesSystemFiles() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-prune-\(UUID().uuidString)")
        let opened = base.appendingPathComponent("opened")
        let deep = opened.appendingPathComponent("Artist/Album")
        let singleParent = base.appendingPathComponent("parent")
        let singleFolder = singleParent.appendingPathComponent("folder")
        let withNotes = base.appendingPathComponent("notes")
        let destRoot = base.appendingPathComponent("dest")

        for dir in [deep, singleFolder, withNotes, destRoot] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: base) }

        // Put Finder/Windows junk files inside empty folders
        try Data("junk".utf8).write(to: deep.appendingPathComponent(".DS_Store"))
        try Data("junk".utf8).write(to: opened.appendingPathComponent("Artist/Thumbs.db"))
        try Data("junk".utf8).write(to: singleFolder.appendingPathComponent("desktop.ini"))
        try Data("keep".utf8).write(to: withNotes.appendingPathComponent("readme.txt"))
        try Data("junk".utf8).write(to: withNotes.appendingPathComponent(".DS_Store"))

        let deepFile = deep.appendingPathComponent("x.flac")
        let singleFile = singleFolder.appendingPathComponent("y.flac")
        try Data("x".utf8).write(to: deepFile)
        try Data("y".utf8).write(to: singleFile)

        let tDeep = makeTrack(path: deepFile.path, title: "x")
        let tSingle = makeTrack(path: singleFile.path, title: "y")

        // Inside opened folder: removes Album and Artist (even with .DS_Store/Thumbs.db), keeps `opened`
        let s1 = FileOrganizerEngine.execute(
            tracks: [tDeep],
            destinationRoot: destRoot,
            template: "%title%",
            mode: .move,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: true,
            openedFolders: [opened]
        )
        XCTAssertEqual(s1.succeededCount, 1)
        XCTAssertEqual(s1.removedEmptyFolders, 2)
        XCTAssertFalse(fm.fileExists(atPath: deep.path))
        XCTAssertFalse(fm.fileExists(atPath: opened.appendingPathComponent("Artist").path))
        XCTAssertTrue(fm.fileExists(atPath: opened.path), "Opened root folder must never be removed")

        // Outside opened folder: removes only immediate folder, keeps its parent
        let s2 = FileOrganizerEngine.execute(
            tracks: [tSingle],
            destinationRoot: destRoot,
            template: "%title%",
            mode: .move,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: true,
            openedFolders: []
        )
        XCTAssertEqual(s2.succeededCount, 1)
        XCTAssertEqual(s2.removedEmptyFolders, 1)
        XCTAssertFalse(fm.fileExists(atPath: singleFolder.path))
        XCTAssertTrue(fm.fileExists(atPath: singleParent.path), "Parent above non-opened folder must remain")

        // Folder with user file + .DS_Store must remain completely untouched
        XCTAssertFalse(FileOrganizerEngine.removeEmptyFolder(at: withNotes))
        XCTAssertTrue(fm.fileExists(atPath: withNotes.appendingPathComponent("readme.txt").path))
        XCTAssertTrue(fm.fileExists(atPath: withNotes.appendingPathComponent(".DS_Store").path))
    }

    @MainActor
    func testSaveSnapshotKeepsEditsMadeDuringSaveDirty() {
        var track = makeTrack(path: "/tmp/t1.flac", title: "Original Title")
        track.draft.title = "Saved Title"
        let savedSnapshot = track.draft

        // User edits title again while async save is in flight
        track.draft.title = "Edited During Save"
        var list = [track]

        let (saved, errors) = AppStore.applySaveOutcomes(
            to: &list,
            savedSnapshots: [track.id: savedSnapshot],
            results: [(track.id, nil)]
        )
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(errors, 0)
        XCTAssertEqual(list[0].original.title, "Saved Title")
        XCTAssertEqual(list[0].draft.title, "Edited During Save")
        XCTAssertTrue(list[0].hasChanges, "Edits made during Save must stay unsaved")
    }

    @MainActor
    func testSharedFileOperationLockAndCloseGuard() {
        let store = AppStore()
        let track = makeTrack(path: "/tmp/lock.flac", title: "Before")
        store.tracks = [track]

        XCTAssertEqual(store.evaluateCloseGuard(), .allow)

        store.tracks[0].draft.title = "After"
        XCTAssertEqual(store.evaluateCloseGuard(), .promptUnsaved(1))

        XCTAssertTrue(store.beginFileOperation(.saving))
        XCTAssertTrue(store.isSaving)
        XCTAssertTrue(store.isFileOperationInProgress)
        XCTAssertEqual(store.evaluateCloseGuard(), .blockBusy)

        // Concurrent operations must be rejected
        XCTAssertFalse(store.beginFileOperation(.organizing))
        XCTAssertFalse(store.beginFileOperation(.renaming))
        XCTAssertFalse(store.beginFileOperation(.importing))

        // Releasing wrong kind must not unlock
        store.endFileOperation(.organizing)
        XCTAssertTrue(store.isFileOperationInProgress)

        store.endFileOperation(.saving)
        XCTAssertFalse(store.isFileOperationInProgress)
        XCTAssertEqual(store.evaluateCloseGuard(), .promptUnsaved(1))
        XCTAssertTrue(store.beginFileOperation(.organizing))
        store.endFileOperation(.organizing)
    }

    @MainActor
    func testConsensusUpdatePreservesUserEditsAfterSearchStarted() {
        let store = AppStore()
        let track = makeTrack(
            path: "/tmp/cons.flac",
            title: "raw title",
            artist: "raw artist",
            album: "",
            comment: "orig comment"
        )
        store.tracks = [track]
        var options = AutoTagOptions()
        options.overwriteExistingTags = true
        options.fetchArtwork = true

        store.beginBatchLookupSnapshots(for: store.tracks)

        let artFirst = ArtworkData(data: Data(repeating: 0x11, count: 64), mimeType: "image/jpeg")
        let artUser = ArtworkData(data: Data(repeating: 0x22, count: 64), mimeType: "image/jpeg")
        let artConsensus = ArtworkData(data: Data(repeating: 0x33, count: 64), mimeType: "image/jpeg")

        // Step 1: initial per-track match
        var firstMeta = AudioMetadata()
        firstMeta.title = "Track One"
        firstMeta.artist = "The Band"
        firstMeta.album = "Single Edition"
        firstMeta.genre = "Rock"
        firstMeta.artwork = artFirst
        let firstCand = SearchCandidate(source: .itunes, metadata: firstMeta, score: 0.85)
        let firstResult = TrackLookupResult(
            trackID: track.id,
            bestCandidate: firstCand,
            allCandidates: [firstCand],
            enrichedMetadata: firstMeta,
            errorMessage: nil
        )
        store.applyLookupResult(firstResult, options: options, preserveUserEditsFromBatch: true)
        XCTAssertEqual(store.tracks[0].draft.title, "Track One")
        XCTAssertEqual(store.tracks[0].draft.album, "Single Edition")

        // Step 2: user edits title, comment, clears genre, and sets custom artwork before consensus arrives
        store.updateField(.title, value: "My Custom Title", for: track.id)
        store.updateField(.comment, value: "Vinyl Rip", for: track.id)
        store.updateField(.genre, value: "", for: track.id)
        store.tracks[0].draft.artwork = artUser

        // Step 3: consensus arrives with refined album/year and conflicting title/genre/artwork
        var consensusMeta = AudioMetadata()
        consensusMeta.title = "Track One (Remaster)"
        consensusMeta.artist = "The Band"
        consensusMeta.album = "Studio Album (Deluxe)"
        consensusMeta.year = "2022"
        consensusMeta.genre = "Alternative Rock"
        consensusMeta.artwork = artConsensus
        let consensusCand = SearchCandidate(source: .musicBrainz, metadata: consensusMeta, score: 0.92)
        let consensusResult = TrackLookupResult(
            trackID: track.id,
            bestCandidate: consensusCand,
            allCandidates: [consensusCand, firstCand],
            enrichedMetadata: consensusMeta,
            errorMessage: nil
        )
        store.applyConsensusUpdate(consensusResult, options: options)

        // User-edited fields must stay intact
        XCTAssertEqual(store.tracks[0].draft.title, "My Custom Title")
        XCTAssertEqual(store.tracks[0].draft.comment, "Vinyl Rip")
        XCTAssertEqual(store.tracks[0].draft.genre, "")
        XCTAssertEqual(store.tracks[0].draft.artwork, artUser)

        // Untouched fields must receive consensus updates
        XCTAssertEqual(store.tracks[0].draft.album, "Studio Album (Deluxe)")
        XCTAssertEqual(store.tracks[0].draft.year, "2022")
        XCTAssertEqual(store.tracks[0].draft.artist, "The Band")
    }

    // MARK: - Stage 1a Review Fixes (Р1–Р5)

    private func cleanupTempTree(_ root: URL, fileManager fm: FileManager = .default) {
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: []) {
            for case let itemURL as URL in enumerator {
                try? fm.setAttributes([.immutable: false], ofItemAtPath: itemURL.path)
            }
        }
        try? fm.setAttributes([.immutable: false], ofItemAtPath: root.path)
        try? fm.removeItem(at: root)
    }

    func testCopyFileWithImmutableFlagPreservesLockAndLeavesNoTemp() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-r1-copy-\(UUID().uuidString)")
        let srcDir = base.appendingPathComponent("src")
        let destDir = base.appendingPathComponent("dest")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let src = srcDir.appendingPathComponent("locked.flac")
        let dest = destDir.appendingPathComponent("locked.flac")
        let payload = Data("locked-audio-bytes".utf8)
        try payload.write(to: src)
        try fm.setAttributes([.immutable: true], ofItemAtPath: src.path)

        XCTAssertNoThrow(try FileOrganizerEngine.copyFile(from: src, to: dest, fileManager: fm))

        XCTAssertTrue(fm.fileExists(atPath: src.path), "Source file must remain intact")
        XCTAssertTrue(fm.fileExists(atPath: dest.path), "Destination copy must be created")
        if fm.fileExists(atPath: dest.path) {
            XCTAssertEqual(try Data(contentsOf: dest), payload)
            let destImmutable = (try fm.attributesOfItem(atPath: dest.path)[.immutable] as? NSNumber)?.boolValue ?? false
            XCTAssertTrue(destImmutable, "Copy mode must restore Finder lock (.immutable) on the created copy")
        }
        let destEntries = try fm.contentsOfDirectory(atPath: destDir.path)
        XCTAssertEqual(destEntries, ["locked.flac"], "No orphaned .tagcraft-*.tmp file may remain")
    }

    func testCopyThenRemoveAndMoveFileWithImmutableSourceFailsCleanly() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-r1-move-\(UUID().uuidString)")
        let srcDir = base.appendingPathComponent("src")
        let destDir = base.appendingPathComponent("dest")
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let src = srcDir.appendingPathComponent("locked.flac")
        let dest = destDir.appendingPathComponent("locked.flac")
        let payload = Data("locked-move-bytes".utf8)
        try payload.write(to: src)
        try fm.setAttributes([.immutable: true], ofItemAtPath: src.path)

        XCTAssertThrowsError(try FileOrganizerEngine.moveFile(from: src, to: dest, fileManager: fm))
        XCTAssertTrue(fm.fileExists(atPath: src.path), "Source file must stay intact after failed moveFile")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destDir.path), [], "Destination must be empty after failed moveFile")

        XCTAssertThrowsError(try FileOrganizerEngine.copyThenRemove(from: src, to: dest, fileManager: fm))
        XCTAssertTrue(fm.fileExists(atPath: src.path), "Source file must stay intact after failed copyThenRemove")
        XCTAssertEqual(try Data(contentsOf: src), payload)
        XCTAssertFalse(fm.fileExists(atPath: dest.path), "Destination copy must be removed when deleting locked source fails")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: destDir.path), [], "No destination file or .tagcraft-*.tmp may remain")
    }

    private func makeMinimalWAVData() -> Data {
        func le16(_ v: UInt16) -> Data {
            var x = v.littleEndian
            return Data(bytes: &x, count: 2)
        }
        func le32(_ v: UInt32) -> Data {
            var x = v.littleEndian
            return Data(bytes: &x, count: 4)
        }
        var fmt = Data()
        fmt.append(le16(1))     // PCM
        fmt.append(le16(1))     // mono
        fmt.append(le32(44100)) // sample rate
        fmt.append(le32(88200)) // byte rate
        fmt.append(le16(2))     // block align
        fmt.append(le16(16))    // bits per sample
        let samples = Data(repeating: 0, count: 32)
        var body = Data("WAVE".utf8)
        body.append(Data("fmt ".utf8))
        body.append(le32(UInt32(fmt.count)))
        body.append(fmt)
        body.append(Data("data".utf8))
        body.append(le32(UInt32(samples.count)))
        body.append(samples)
        return Data("RIFF".utf8) + le32(UInt32(body.count)) + body
    }

    @MainActor
    func testPostSaveActionRepromptsWhenEditsRemainAfterSave() {
        let store = AppStore()
        var track = makeTrack(path: "/tmp/post-save.flac", title: "Original")
        track.draft.title = "Saved Title"
        let savedSnapshot = track.draft

        // User makes another edit while async Save is in flight
        track.draft.title = "Edited During Save"
        store.tracks = [track]

        let (saved, errors) = AppStore.applySaveOutcomes(
            to: &store.tracks,
            savedSnapshots: [track.id: savedSnapshot],
            results: [(track.id, nil)]
        )
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(errors, 0)
        XCTAssertEqual(store.evaluatePostSaveAction(saveSucceeded: false), .abort)
        XCTAssertEqual(
            store.evaluatePostSaveAction(saveSucceeded: true),
            .reprompt(1),
            "Must reprompt instead of clearing/closing/quitting when edits remain after Save"
        )

        // Second save writes the remaining edit cleanly
        let secondSnapshot = store.tracks[0].draft
        _ = AppStore.applySaveOutcomes(
            to: &store.tracks,
            savedSnapshots: [track.id: secondSnapshot],
            results: [(track.id, nil)]
        )
        XCTAssertEqual(store.evaluatePostSaveAction(saveSucceeded: true), .proceed)

        // Mutating file op blocks proceeding
        XCTAssertTrue(store.beginFileOperation(.organizing))
        XCTAssertEqual(store.evaluatePostSaveAction(saveSucceeded: true), .blockBusy)
        store.endFileOperation(.organizing)
    }

    @MainActor
    func testCloseGuardAllowsClosingDuringImportButBlocksMutatingOps() {
        let store = AppStore()
        let track = makeTrack(path: "/tmp/close-guard.flac", title: "Original")
        store.tracks = [track]

        XCTAssertTrue(store.beginFileOperation(.importing))
        XCTAssertEqual(
            store.evaluateCloseGuard(),
            .allow,
            "Importing only reads files and must not block closing"
        )

        store.tracks[0].draft.title = "Dirty"
        XCTAssertEqual(
            store.evaluateCloseGuard(),
            .promptUnsaved(1),
            "Importing with unsaved edits should prompt unsaved, not blockBusy"
        )
        store.endFileOperation(.importing)

        for op in [FileOperationKind.saving, .organizing, .renaming] {
            XCTAssertTrue(store.beginFileOperation(op))
            XCTAssertEqual(store.evaluateCloseGuard(), .blockBusy)
            store.endFileOperation(op)
        }
    }

    @MainActor
    func testConcurrentImportsAreQueuedAndMutatingOpsRejectImport() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-r4-import-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let wavData = makeMinimalWAVData()
        let url1 = base.appendingPathComponent("01.wav")
        let url2 = base.appendingPathComponent("02.wav")
        let url3 = base.appendingPathComponent("03.wav")
        let url4 = base.appendingPathComponent("04.wav")
        for url in [url1, url2, url3, url4] {
            try wavData.write(to: url)
        }

        let store = AppStore()

        // Simulate onOpenURL delivering URLs one by one concurrently
        async let r1: Void = store.importURLs([url1])
        async let r2: Void = store.importURLs([url2])
        async let r3: Void = store.importURLs([url3])
        _ = await (r1, r2, r3)

        let importedNames = Set(store.tracks.map { $0.url.lastPathComponent })
        XCTAssertEqual(importedNames, ["01.wav", "02.wav", "03.wav"], "Queued concurrent imports must not be dropped")
        XCTAssertNil(store.activeFileOperation)

        // Mutating operations must still reject imports
        for op in [FileOperationKind.saving, .organizing, .renaming] {
            XCTAssertTrue(store.beginFileOperation(op))
            await store.importURLs([url4])
            store.endFileOperation(op)
            XCTAssertEqual(store.tracks.count, 3, "Import during \(op) must be rejected")
        }
    }

    @MainActor
    func testAllFilesOpenedAtOnceAreImported() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-open-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let urls = (1...5).map { base.appendingPathComponent("0\($0).wav") }
        for url in urls {
            try makeMinimalWAVData().write(to: url)
        }

        let delegate = TagCraftAppDelegate()
        let store = AppStore()

        // At launch the files can come before the store, later ones come after it
        delegate.application(NSApplication.shared, open: Array(urls[0..<3]))
        delegate.store = store
        delegate.application(NSApplication.shared, open: Array(urls[3...]))

        for _ in 0..<200 where store.tracks.count < urls.count {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(Set(store.tracks.map { $0.url.lastPathComponent }), Set(urls.map(\.lastPathComponent)))
    }

    // MARK: - Stage 2a Audit Fixes (v1.4.2)

    @MainActor
    func testCaseOnlyRenameInAppStoreAndOrganizeMoveVsCopy() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-case-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        // 1. AppStore.renameFiles case-only rename must not append " (2)"
        let renameDir = base.appendingPathComponent("rename")
        try fm.createDirectory(at: renameDir, withIntermediateDirectories: true)
        let renameFile = renameDir.appendingPathComponent("track.flac")
        try Data("audio-rename".utf8).write(to: renameFile)

        let store = AppStore()
        store.tracks = [makeTrack(path: renameFile.path, title: "Track")]
        store.renameFiles(template: "{title}", onlySelected: false)

        let renameNames = try fm.contentsOfDirectory(atPath: renameDir.path).sorted()
        XCTAssertEqual(renameNames, ["Track.flac"], "Case-only rename must not create Track (2).flac")
        XCTAssertEqual(store.tracks[0].url.lastPathComponent, "Track.flac")
        XCTAssertEqual(try Data(contentsOf: renameDir.appendingPathComponent("Track.flac")), Data("audio-rename".utf8))

        // 2. FileOrganizerEngine Move case-only rename must rename without " (2)"
        let moveDir = base.appendingPathComponent("move")
        try fm.createDirectory(at: moveDir, withIntermediateDirectories: true)
        let moveFile = moveDir.appendingPathComponent("track.flac")
        try Data("audio-move".utf8).write(to: moveFile)

        let moveTrack = makeTrack(path: moveFile.path, title: "Track")
        let movePreview = FileOrganizerEngine.preview(
            tracks: [moveTrack],
            destinationRoot: moveDir,
            template: "%title%",
            collisionPolicy: .suffix
        )
        XCTAssertEqual(movePreview.first?.status, .ready)

        let moveSummary = FileOrganizerEngine.execute(
            tracks: [moveTrack],
            destinationRoot: moveDir,
            template: "%title%",
            mode: .move,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: true
        )
        XCTAssertEqual(moveSummary.succeededCount, 1)
        XCTAssertEqual(moveSummary.failedCount, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: moveDir.path).sorted(), ["Track.flac"])
        XCTAssertEqual(try Data(contentsOf: moveDir.appendingPathComponent("Track.flac")), Data("audio-move".utf8))

        // 3. FileOrganizerEngine Copy case-only rename must be skipped cleanly
        let copyDir = base.appendingPathComponent("copy")
        try fm.createDirectory(at: copyDir, withIntermediateDirectories: true)
        let copyFile = copyDir.appendingPathComponent("track.flac")
        try Data("audio-copy".utf8).write(to: copyFile)

        let copyTrack = makeTrack(path: copyFile.path, title: "Track")
        let copySummary = FileOrganizerEngine.execute(
            tracks: [copyTrack],
            destinationRoot: copyDir,
            template: "%title%",
            mode: .copy,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: false
        )
        XCTAssertEqual(copySummary.succeededCount, 0)
        XCTAssertEqual(copySummary.skippedCount, 1)
        XCTAssertEqual(copySummary.failedCount, 0)
        XCTAssertEqual(copySummary.outcomes.first?.ok, true)
        XCTAssertEqual(copySummary.outcomes.first?.movedOrCopied, false)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: copyDir.path).sorted(), ["track.flac"])
        XCTAssertEqual(try Data(contentsOf: copyFile), Data("audio-copy".utf8))
    }

    func testOrganizeRerunWithExistingSuffixIsUnchanged() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-suffix-rerun-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let fileA = base.appendingPathComponent("Song.flac")
        let fileB = base.appendingPathComponent("Song (2).flac")
        try Data("song-a".utf8).write(to: fileA)
        try Data("song-b".utf8).write(to: fileB)

        let trackA = makeTrack(path: fileA.path, title: "Song")
        let trackB = makeTrack(path: fileB.path, title: "Song")

        let preview = FileOrganizerEngine.preview(
            tracks: [trackA, trackB],
            destinationRoot: base,
            template: "%title%",
            collisionPolicy: .suffix
        )
        XCTAssertEqual(preview.map(\.status), [.unchanged, .unchanged])

        let summary = FileOrganizerEngine.execute(
            tracks: [trackA, trackB],
            destinationRoot: base,
            template: "%title%",
            mode: .move,
            collisionPolicy: .suffix,
            removeEmptySourceFolders: false
        )
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertEqual(summary.skippedCount, 2)
        XCTAssertEqual(summary.succeededCount, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).sorted(), ["Song (2).flac", "Song.flac"])
    }

    func testCSVCRLFQuotingTitleCaseReservedNamesAndSingleLineExports() {
        // #15: CRLF inside a CSV field must be quoted (unicodeScalars check, not Character)
        XCTAssertEqual(TracklistExporter.escapeCSVField("line1\r\nline2"), "\"line1\r\nline2\"")
        XCTAssertEqual(TracklistExporter.escapeCSVField("line1\nline2"), "\"line1\nline2\"")
        XCTAssertEqual(TracklistExporter.escapeCSVField("line1\rline2"), "\"line1\rline2\"")

        // #23: Title Case must leave a letter immediately following a digit untouched
        XCTAssertEqual(BatchFindReplaceEngine.toTitleCase("2nd of the 80s"), "2nd Of The 80s")
        XCTAssertEqual(BatchFindReplaceEngine.toTitleCase("2Pac"), "2Pac")
        XCTAssertEqual(BatchFindReplaceEngine.toTitleCase("don't STOP"), "Don't Stop")
        XCTAssertEqual(BatchFindReplaceEngine.toTitleCase("bjo\u{308}rk"), "Bjo\u{308}rk")
        XCTAssertEqual(BatchFindReplaceEngine.toTitleCase("вои\u{306}на"), "Вои\u{306}на")

        // #36: Reserved Windows names with extensions and FilenameParser.proposedFileName
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent("CON.live"), "CON_.live")
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent("aux.mp3"), "aux_.mp3")
        XCTAssertEqual(FileOrganizerEngine.sanitizePathComponent("CONTROL.live"), "CONTROL.live")

        let conLive = makeTrack(path: "/tmp/old.mp3", format: .mp3, title: "CON.live")
        XCTAssertEqual(FilenameParser.proposedFileName(for: conLive, template: "{title}"), "CON_.live.mp3")
        let conBare = makeTrack(path: "/tmp/old.flac", format: .flac, title: "CON")
        XCTAssertEqual(FilenameParser.proposedFileName(for: conBare, template: "{title}"), "CON_.flac")
        let nlTitle = makeTrack(path: "/tmp/old.flac", format: .flac, title: "a\r\nb")
        XCTAssertEqual(FilenameParser.proposedFileName(for: nlTitle, template: "{title}"), "a b.flac")

        // #39: Newlines inside tags must become spaces in M3U8 #EXTINF and TXT exports
        let multiline = makeTrack(
            path: "/Music/01.flac",
            format: .flac,
            title: "Line 1\r\nLine 2",
            artist: "Artist A\nArtist B",
            trackNumber: "1",
            duration: 200
        )
        let m3u = TracklistExporter.exportM3U8(tracks: [multiline])
        let m3uLines = m3u.components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(m3uLines, [
            "#EXTM3U",
            "#EXTINF:200,Artist A Artist B - Line 1 Line 2",
            "/Music/01.flac"
        ])

        let txt = TracklistExporter.exportTXT(tracks: [multiline])
        let txtLines = txt.components(separatedBy: "\n").filter { !$0.isEmpty }
        XCTAssertEqual(txtLines, ["01. Artist A Artist B - Line 1 Line 2"])
    }

    func testCSVExportAddsBOMOnlyForFileAndNotClipboard() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-bom-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { cleanupTempTree(base, fileManager: fm) }

        let track = makeTrack(path: "/Music/01.flac", format: .flac, title: "Кириллица", artist: "Артист")

        // Clipboard / plain export must NOT have BOM
        let clipboardCSV = TracklistExporter.export(tracks: [track], format: .csv)
        XCTAssertFalse(clipboardCSV.hasPrefix("\u{FEFF}"))

        // File export MUST have UTF-8 BOM for CSV only
        let csvFileContent = TracklistExporter.exportFileContent(tracks: [track], format: .csv)
        XCTAssertTrue(csvFileContent.hasPrefix("\u{FEFF}"))
        XCTAssertEqual(String(csvFileContent.dropFirst()), clipboardCSV)

        XCTAssertFalse(TracklistExporter.exportFileContent(tracks: [track], format: .m3u8).hasPrefix("\u{FEFF}"))
        XCTAssertFalse(TracklistExporter.exportFileContent(tracks: [track], format: .txt).hasPrefix("\u{FEFF}"))

        let csvURL = base.appendingPathComponent("tracklist.csv")
        try AppStore.writeExportTracklist([track], format: .csv, to: csvURL)
        let bytes = try Data(contentsOf: csvURL)
        XCTAssertEqual(Array(bytes.prefix(3)), [0xEF, 0xBB, 0xBF])

        let txtURL = base.appendingPathComponent("tracklist.txt")
        try AppStore.writeExportTracklist([track], format: .txt, to: txtURL)
        let txtBytes = try Data(contentsOf: txtURL)
        XCTAssertNotEqual(Array(txtBytes.prefix(3)), [0xEF, 0xBB, 0xBF])
    }

    // MARK: - Stage 2b Audit Fixes (#10, #11)

    func testRegexTemplateExpansionMatchesRustRules() throws {
        let cases: [(find: String, input: String, replace: String, expected: String)] = [
            (#"(\d+)"#, "12 x", "$1abc", "12abc x"),
            (#"(\w+) (\w+)"#, "a b", "$1_$2", "a_b"),
            (#"(\d+)"#, "12", "$100", "1200"),
            (#"\d+"#, "12", "$100", "$100"),
            (#"(\d+)"#, "12", #"\$5"#, "$5"),
            (#"(\d+)"#, "12", "${1}0 $0", "120 12")
        ]

        for c in cases {
            var meta = AudioMetadata()
            meta.title = c.input
            let opts = BatchFindReplaceOptions(
                scope: .title,
                find: c.find,
                replace: c.replace,
                useRegex: true
            )
            let result = try BatchFindReplaceEngine.evaluate(metadata: meta, options: opts).get()
            XCTAssertEqual(result.metadata.title, c.expected, "Template \(c.replace) with find \(c.find)")
        }
    }

    func testCatastrophicBacktrackingRegexStopsAtTimeLimitWithReadableError() {
        let evilInput = String(repeating: "a", count: 26) + "!"
        let track = makeTrack(path: "/tmp/backtrack.mp3", title: evilInput)
        let opts = BatchFindReplaceOptions(
            scope: .title,
            find: "^(a+)+$",
            replace: "x",
            useRegex: true
        )

        let start = Date()
        let preview = BatchFindReplaceEngine.preview(tracks: [track], options: opts)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertNotNil(preview.regexError, "Pathological regex must fail with timeout error instead of hanging")
        XCTAssertTrue(preview.affectedTracks.isEmpty)
        XCTAssertLessThan(elapsed, 1.0, "Pathological regex should stop well within 1s, took \(elapsed)s")

        // Stage button must never apply a stale, computing, errored, or empty preview
        let oldOpts = BatchFindReplaceOptions(scope: .title, find: "a", replace: "b", useRegex: false)
        let newOpts = BatchFindReplaceOptions(scope: .title, find: "aa", replace: "b", useRegex: false)
        let validPreview = BatchFindReplaceEngine.preview(tracks: [track], options: oldOpts)
        XCTAssertFalse(validPreview.affectedTracks.isEmpty)
        XCTAssertTrue(
            BatchFindReplaceEngine.canStagePreview(
                currentOptions: oldOpts,
                previewOptions: oldOpts,
                preview: validPreview,
                isComputing: false
            )
        )
        XCTAssertFalse(
            BatchFindReplaceEngine.canStagePreview(
                currentOptions: newOpts,
                previewOptions: oldOpts,
                preview: validPreview,
                isComputing: false
            ),
            "Stage must be disabled when preview belongs to an older pattern"
        )
        XCTAssertFalse(
            BatchFindReplaceEngine.canStagePreview(
                currentOptions: oldOpts,
                previewOptions: oldOpts,
                preview: validPreview,
                isComputing: true
            ),
            "Stage must be disabled while a new preview is still computing"
        )
        XCTAssertFalse(
            BatchFindReplaceEngine.canStagePreview(
                currentOptions: opts,
                previewOptions: opts,
                preview: preview,
                isComputing: false
            ),
            "Stage must be disabled when preview has a regex error"
        )
    }

    // MARK: - Find & Replace over drafts that changed after the preview

    @MainActor
    func testStagingFindReplacePreviewKeepsChangesMadeAfterPreview() {
        let store = AppStore()
        let track = makeTrack(path: "/tmp/stale.flac", title: "Song (original)", artist: "Artist", album: "Old Album")
        let edited = makeTrack(path: "/tmp/stale2.flac", title: "Other (original)")
        store.tracks = [track, edited]
        var options = BatchFindReplaceOptions()
        options.scope = .title
        options.find = "original"
        options.replace = "extended"
        let preview = BatchFindReplaceEngine.preview(tracks: store.tracks, options: options)

        // Auto-Tag results arrive while the sheet is still open
        let art = ArtworkData(data: Data(repeating: 0x44, count: 64), mimeType: "image/jpeg")
        store.tracks[0].draft.album = "Album from Auto-Tag"
        store.tracks[0].draft.year = "1999"
        store.tracks[0].draft.artwork = art
        store.tracks[1].draft.title = "Title from Auto-Tag"

        store.applyBatchFindReplace(options, onlySelected: false, precomputed: preview)

        XCTAssertEqual(store.tracks[0].draft.title, "Song (extended)")
        XCTAssertEqual(store.tracks[0].draft.album, "Album from Auto-Tag")
        XCTAssertEqual(store.tracks[0].draft.year, "1999")
        XCTAssertEqual(store.tracks[0].draft.artwork, art)
        XCTAssertEqual(store.tracks[1].draft.title, "Title from Auto-Tag", "A field changed after the preview must be kept")
    }

    @MainActor
    func testStagingArtistTitleSwapIsNeverAppliedHalfway() {
        let store = AppStore()
        store.tracks = [makeTrack(path: "/tmp/swap.flac", title: "Artist", artist: "Title")]
        var options = BatchFindReplaceOptions()
        options.transform = .swapArtistTitle
        let preview = BatchFindReplaceEngine.preview(tracks: store.tracks, options: options)
        store.tracks[0].draft.title = "Changed"

        store.applyBatchFindReplace(options, onlySelected: false, precomputed: preview)

        XCTAssertEqual(store.tracks[0].draft.title, "Changed")
        XCTAssertEqual(store.tracks[0].draft.artist, "Title")
    }

    // MARK: - Lookup runs, import and cleanup

    private func lookupResult(_ id: UUID, title: String, album: String = "") -> TrackLookupResult {
        var meta = AudioMetadata()
        meta.title = title
        meta.album = album
        let candidate = SearchCandidate(source: .itunes, metadata: meta, score: 0.9)
        return TrackLookupResult(
            trackID: id, bestCandidate: candidate, allCandidates: [candidate],
            enrichedMetadata: meta, errorMessage: nil
        )
    }

    @MainActor
    func testCandidateChoiceStartsFromTagsBeforeSearchAndIgnoresLateAnswers() {
        let store = AppStore()
        let track = makeTrack(path: "/tmp/a.mp3", title: "Old", artist: "A", album: "Own album")
        store.tracks = [track]
        store.beginBatchLookupSnapshots(for: store.tracks)
        store.applyLookupResult(
            lookupResult(track.id, title: "One", album: "First"),
            options: AutoTagOptions(), preserveUserEditsFromBatch: true
        )
        XCTAssertEqual(store.tracks[0].draft.album, "First")
        store.updateField(.genre, value: "Typed", for: track.id)

        let slow = store.beginLookup(for: track.id)
        let fast = store.beginLookup(for: track.id)
        var third = AudioMetadata()
        third.title = "Three"
        third.genre = "House"
        store.applyCandidate(third, run: fast, to: track.id)
        XCTAssertEqual(store.tracks[0].draft.title, "Three")
        XCTAssertEqual(store.tracks[0].draft.album, "Own album", "The album of the previous candidate must not stay")
        XCTAssertEqual(store.tracks[0].draft.genre, "Typed")

        var late = AudioMetadata()
        late.title = "Late"
        store.applyCandidate(late, run: slow, to: track.id)
        XCTAssertEqual(store.tracks[0].draft.title, "Three")

        // After Revert the search is forgotten and another candidate can still be chosen
        let pending = store.beginLookup(for: track.id)
        store.revertTracks()
        store.applyCandidate(late, run: pending, to: track.id)
        XCTAssertEqual(store.tracks[0].draft.title, "Old")
        store.applyCandidate(late, run: store.beginLookup(for: track.id), to: track.id)
        XCTAssertEqual(store.tracks[0].draft.title, "Late")
    }

    @MainActor
    func testStoppedOrReplacedAutoTagRunLeavesNothingSearching() async {
        let store = AppStore()
        store.tracks = [makeTrack(path: "/tmp/a.mp3", title: "A", artist: "A")]
        store.autoTagOptions.useITunes = false
        store.autoTagOptions.useDeezer = false
        store.autoTagOptions.useMusicBrainzFallback = false
        store.startAutoTagging()
        store.cancelAutoTagging()
        XCTAssertFalse(store.isAutoTagging)
        store.startAutoTagging()
        XCTAssertTrue(store.isAutoTagging, "The end of the stopped run must not end the new one")
        for _ in 0..<200 where store.isAutoTagging {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.isAutoTagging)
        XCTAssertFalse(store.tracks[0].status.isSearching)
        XCTAssertEqual(store.autoTagCompleted, 1)
    }

    func testBoundedJobsKeepOrderAndLimit() async {
        actor Peak {
            var running = 0, highest = 0
            func enter() { running += 1; highest = max(highest, running) }
            func leave() { running -= 1 }
        }
        let peak = Peak()
        let results = await AppStore.runBounded(Array(0..<40), limit: 4) { i in
            await peak.enter()
            try? await Task.sleep(nanoseconds: 2_000_000)
            await peak.leave()
            return i * 2
        }
        XCTAssertEqual(results, (0..<40).map { $0 * 2 })
        let highest = await peak.highest
        XCTAssertLessThanOrEqual(highest, 4)
    }

    @MainActor
    func testImportSkipsRepeatedFilesCountsUnreadableAndRemovesStaleTempFiles() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-import-\(UUID().uuidString)")
        let sub = base.appendingPathComponent("Album")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let good = sub.appendingPathComponent("good.mp3")
        var frame = Data(repeating: 0, count: 417)
        frame.replaceSubrange(0..<4, with: [0xFF, 0xFB, 0x90, 0x00])
        try Data((0..<50).flatMap { _ in frame }).write(to: good)
        try Data("not audio".utf8).write(to: sub.appendingPathComponent("broken.flac"))
        try fm.createSymbolicLink(at: base.appendingPathComponent("link.mp3"), withDestinationURL: good)

        let old = [FileAttributeKey.modificationDate: Date(timeIntervalSinceNow: -48 * 3600)]
        let stale = [".tagcraft-\(UUID().uuidString).tmp", ".good.mp3.tagcraft-0A1B2C3D.tmp"].map(sub.appendingPathComponent)
        let kept = [".tagcraft-\(UUID().uuidString).tmp", ".notes.tmp", "notes.tmp"].map(sub.appendingPathComponent)
        for url in stale + kept { try Data("x".utf8).write(to: url) }
        for url in stale + kept.dropFirst() { try fm.setAttributes(old, ofItemAtPath: url.path) }

        let store = AppStore()
        await store.importURLs([base, sub, good])
        XCTAssertEqual(store.tracks.count, 1)
        XCTAssertEqual(store.toast?.isError, true)
        XCTAssertTrue(store.toast?.text.contains("1") == true)
        XCTAssertTrue(stale.allSatisfy { !fm.fileExists(atPath: $0.path) })
        XCTAssertTrue(kept.allSatisfy { fm.fileExists(atPath: $0.path) })
    }

    func testFpcalcEndsAfterTimeoutAndCancellation() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("tagcraft-fpcalc-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let program = base.appendingPathComponent("fpcalc")
        try Data("#!/bin/sh\necho $$ > \"$2\"\nexec sleep 60\n".utf8).write(to: program)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        func pid(_ url: URL) async -> pid_t? {
            for _ in 0..<300 {
                if let text = try? String(contentsOf: url, encoding: .utf8), text.hasSuffix("\n") {
                    return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return nil
        }

        let started = Date()
        let slow = base.appendingPathComponent("timeout.pid")
        let timedOut = await AcoustIDService.computeFingerprint(for: slow, fpcalcPath: program.path, timeout: 1)
        XCTAssertNil(timedOut)
        let slowPID = await pid(slow)
        XCTAssertEqual(kill(try XCTUnwrap(slowPID), 0), -1)

        let stopped = base.appendingPathComponent("stopped.pid")
        let task = Task { await AcoustIDService.computeFingerprint(for: stopped, fpcalcPath: program.path) }
        let stoppedPID = await pid(stopped)
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        XCTAssertEqual(kill(try XCTUnwrap(stoppedPID), 0), -1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    func testID3v1InWindows1251IsShownAndMigratedAsCyrillic() throws {
        func field(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 30 - bytes.count) }
        func block(_ title: [UInt8], _ artist: [UInt8], _ album: [UInt8]) -> Data {
            var data = Data("TAG".utf8)
            for text in [title, artist, album] { data.append(contentsOf: field(text)) }
            data.append(Data(repeating: 0, count: 34))
            data.append(17)
            return data
        }
        var frame = Data(repeating: 0, count: 417)
        frame.replaceSubrange(0..<4, with: [0xFF, 0xFB, 0x90, 0x00])
        let audio = Data((0..<50).flatMap { _ in frame })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tagcraft-v1-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: url) }

        // The same cases as in tag_writer.rs
        let cases: [([UInt8], String)] = [
            ([0xCF, 0xE5, 0xF1, 0xED, 0xFF], "Песня"),
            ([0xCC, 0xE0, 0xEA, 0x53, 0xE8, 0xEC], "МакSим"),
            ([0xDF], "Я"),
            ([0x42, 0x6A, 0xF6, 0x72, 0x6B], "Björk"),
            ([0x47, 0x72, 0xFC, 0xDF, 0x65], "Grüße"),
        ]
        for (raw, expected) in cases {
            let tag = block(raw, [0xC3, 0xF0, 0xF3, 0xEF, 0xEF, 0xE0], Array("Album".utf8))
            try (audio + tag).write(to: url)
            var meta = try ID3Codec.read(from: url)
            XCTAssertEqual(meta.title, expected)
            XCTAssertEqual(meta.artist, "Группа")
            meta.album = "New"
            try ID3Codec.writeMP3(metadata: meta, changedFields: [.album], to: url)
            let after = try ID3Codec.read(from: url)
            XCTAssertEqual(after.title, expected)
            XCTAssertEqual(after.album, "New")
            XCTAssertEqual(try Data(contentsOf: url).suffix(audio.count + 128), audio + tag)
        }
        let cutOff = Array(String(repeating: "П", count: 14).utf8) + [0x20, 0xD0]
        try (audio + block([0xDF], Array("Artist".utf8), cutOff)).write(to: url)
        let latin = try ID3Codec.read(from: url)
        XCTAssertEqual(latin.title, "ß")
        XCTAssertEqual(latin.album, String(repeating: "П", count: 14))
    }
}
