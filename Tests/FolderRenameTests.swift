import Foundation
import XCTest

@testable import TagCraft

final class FolderRenameTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent("tagcraft-folders-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: base)
    }

    // MARK: - Helpers

    @discardableResult
    private func file(_ path: String) throws -> URL {
        let url = base.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
        return url
    }

    private func track(
        _ path: String, artist: String = "", album: String = "", albumArtist: String = "",
        year: String = "", disc: String = ""
    ) throws -> AudioTrack {
        var meta = AudioMetadata()
        meta.artist = artist
        meta.album = album
        meta.albumArtist = albumArtist
        meta.year = year
        meta.discNumber = disc
        return AudioTrack(url: try file(path), format: .flac, properties: AudioProperties(), metadata: meta)
    }

    private func names(_ path: String = "") throws -> [String] {
        try fm.contentsOfDirectory(atPath: base.appendingPathComponent(path).path).sorted()
    }

    private func preview(
        _ tracks: [AudioTrack], _ template: String = "%albumartist% - %album%",
        _ policy: CollisionPolicy = .suffix, selected: Set<UUID>? = nil
    ) -> [FolderRenameItem] {
        FolderRenameEngine.preview(tracks: tracks, selectedIDs: selected, template: template, collisionPolicy: policy)
    }

    private func execute(
        _ tracks: [AudioTrack], _ template: String = "%albumartist% - %album%",
        _ policy: CollisionPolicy = .suffix, selected: Set<UUID>? = nil, opened: [URL] = []
    ) -> FolderRenameSummary {
        FolderRenameEngine.execute(
            tracks: tracks, selectedIDs: selected, template: template,
            collisionPolicy: policy, openedFolders: opened)
    }

    // MARK: - Tests

    func testOneRenamePerFolderKeepsSidecarsAndRelocatesEveryTrack() throws {
        let tracks = try (1...3).map { try track("old/0\($0).flac", artist: "Band", album: "Record", year: "1999-05-01") }
        for name in ["old/cover.jpg", "old/01.lrc", "old/rip.log", "old/Scans/back.png"] { try file(name) }

        // Only one track is selected: its whole folder moves, and all loaded tracks with it
        let items = preview(tracks, "%albumartist% - %album% (%year%)", selected: [tracks[1].id])
        XCTAssertEqual(items.map(\.newName), ["Band - Record (1999)"])
        XCTAssertEqual(items.first?.trackCount, 3)
        XCTAssertEqual(items.first?.status, .ready)
        XCTAssertEqual(try names(), ["old"], "a preview renames nothing")

        let summary = execute(
            tracks, "%albumartist% - %album% (%year%)", selected: [tracks[1].id],
            opened: [base.appendingPathComponent("old")])
        XCTAssertEqual(summary.renamedCount, 1)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertEqual(try names(), ["Band - Record (1999)"])
        XCTAssertEqual(
            try names("Band - Record (1999)"),
            ["01.flac", "01.lrc", "02.flac", "03.flac", "Scans", "cover.jpg", "rip.log"])
        XCTAssertEqual(summary.trackURLs.count, 3)
        for track in tracks {
            let url = try XCTUnwrap(summary.trackURLs[track.id])
            XCTAssertTrue(fm.fileExists(atPath: url.path))
            XCTAssertEqual(url.lastPathComponent, track.fileName)
        }
        XCTAssertEqual(summary.openedFolders.map(\.lastPathComponent), ["Band - Record (1999)"])
    }

    func testFolderTagsAndEmptyValues() throws {
        let compilation = [
            try track("a/1.flac", artist: "One", album: "Hits"),
            try track("a/2.flac", artist: "Two", album: "Hits")
        ]
        XCTAssertEqual(preview(compilation).first?.newName, "Various Artists - Hits")

        let shared = [
            try track("b/1.flac", artist: "One", album: "Hits", albumArtist: "DJ"),
            try track("b/2.flac", artist: "Two", album: "Hits", albumArtist: "DJ")
        ]
        XCTAssertEqual(preview(shared).first?.newName, "DJ - Hits")

        let bare = [try track("c/1.flac")]
        XCTAssertEqual(preview(bare, "%albumartist% - %album% (%year%)").first?.newName, "Unknown Artist - Unknown Album")
        XCTAssertEqual(preview(bare, "[%year%] %artist% - %year% - %album%").first?.newName, "Unknown Artist - Unknown Album")
        XCTAssertEqual(preview(bare, "%year%").first?.status, .emptyName)

        // Brackets that belong to a tag stay
        let brackets = [try track("d/1.flac", artist: "Sigur", album: "( )")]
        XCTAssertEqual(preview(brackets, "%album% (%year%)").first?.newName, "( )")

        let mixed = [
            try track("e/1.flac", artist: "One", album: "First"),
            try track("e/2.flac", artist: "One", album: "Second")
        ]
        XCTAssertEqual(preview(mixed).first?.status, .mixedAlbums)
        XCTAssertEqual(preview(mixed, "%artist%").first?.newName, "One")
    }

    func testCaseOnlyRename() throws {
        let tracks = [try track("demo/1.flac", album: "Demo")]
        try file("demo/cover.jpg")
        XCTAssertEqual(preview(tracks, "%album%").first?.status, .ready)

        let summary = execute(tracks, "%album%")
        XCTAssertEqual(summary.renamedCount, 1)
        XCTAssertEqual(try names(), ["Demo"])
        XCTAssertEqual(try names("Demo"), ["1.flac", "cover.jpg"])
        XCTAssertEqual(summary.trackURLs[tracks[0].id]?.deletingLastPathComponent().lastPathComponent, "Demo")
    }

    func testCollisionsAreSkippedOrNumbered() throws {
        try file("Album/keep.txt")
        let tracks = [try track("x/1.flac", album: "Album"), try track("y/1.flac", album: "Album")]

        XCTAssertEqual(preview(tracks, "%album%", .skip).map(\.status), [.collisionSkip, .collisionSkip])
        let skipped = execute(tracks, "%album%", .skip)
        XCTAssertEqual(skipped.skippedCount, 2)
        XCTAssertEqual(try names(), ["Album", "x", "y"])

        let items = preview(tracks, "%album%")
        XCTAssertEqual(items.map(\.newName), ["Album (2)", "Album (3)"])
        XCTAssertEqual(items.map(\.status), [.collisionSuffix, .collisionSuffix])
        XCTAssertEqual(execute(tracks, "%album%").renamedCount, 2)
        XCTAssertEqual(try names(), ["Album", "Album (2)", "Album (3)"])
        XCTAssertEqual(try names("Album"), ["keep.txt"], "folders are never merged")

        // A second run keeps the number
        var again = tracks[0]
        again.url = base.appendingPathComponent("Album (2)/1.flac")
        XCTAssertEqual(preview([again], "%album%").first?.status, .unchanged)
    }

    func testNestedFoldersAreRenamedDeepestFirst() throws {
        let tracks = [
            try track("Album/intro.flac", album: "Record"),
            try track("Album/CD1/1.flac", album: "Record", disc: "1")
        ]
        try file("Album/CD1/disc.cue")

        let summary = execute(tracks, "%album% %disc%", opened: [base.appendingPathComponent("Album/CD1")])
        XCTAssertEqual(summary.renamedCount, 2)
        XCTAssertEqual(summary.failedCount, 0)
        XCTAssertEqual(summary.outcomes.map(\.item.oldName), ["CD1", "Album"])
        XCTAssertEqual(try names(), ["Record"])
        XCTAssertEqual(try names("Record"), ["Record 1", "intro.flac"])
        XCTAssertEqual(try names("Record/Record 1"), ["1.flac", "disc.cue"])
        for track in tracks {
            XCTAssertTrue(fm.fileExists(atPath: try XCTUnwrap(summary.trackURLs[track.id]).path))
        }
        XCTAssertTrue(fm.fileExists(atPath: summary.openedFolders[0].path))
    }

    func testNamesAreSanitizedAndImportantFoldersProtected() throws {
        let tracks = [try track("in/1.flac", artist: "AC/DC", album: #"..\Up: "Live"?..."#)]
        let item = try XCTUnwrap(preview(tracks, "%artist%/%album%\\x").first)
        XCTAssertEqual(item.newName, "AC DC Up Live . x")
        XCTAssertEqual(item.destinationURL.deletingLastPathComponent().path, item.parentPath)
        XCTAssertEqual(preview(tracks, "CON").first?.newName, "CON_")
        XCTAssertEqual(preview(tracks, "..").first?.status, .emptyName)
        let long = preview(tracks, String(repeating: "я", count: 300)).first?.newName
        XCTAssertLessThanOrEqual(long?.utf8.count ?? .max, 240)

        let home = URL(fileURLWithPath: "/Users/someone")
        for path in ["/", "/Users", "/Volumes", "/Volumes/Disk", "/Users/someone", "/Users/Someone/Music",
                     "/Users/someone/Downloads"] {
            XCTAssertTrue(
                FolderRenameEngine.isProtectedFolder(URL(fileURLWithPath: path), homeDirectory: home), path)
        }
        for path in ["/Volumes/Disk/Album", "/Users/someone/Music/Album"] {
            XCTAssertFalse(
                FolderRenameEngine.isProtectedFolder(URL(fileURLWithPath: path), homeDirectory: home), path)
        }

        let atHome = FolderRenameEngine.execute(
            tracks: tracks, template: "%album%", collisionPolicy: .suffix,
            homeDirectory: base.appendingPathComponent("in"))
        XCTAssertEqual(atHome.renamedCount, 0)
        XCTAssertEqual(atHome.outcomes.first?.item.status, .protected)
        XCTAssertEqual(try names(), ["in"])
    }

    @MainActor
    func testStoreUpdatesPathsAndKeepsEditsAndSelection() async throws {
        let store = AppStore()
        store.tracks = [try track("src/1.flac", album: "New"), try track("src/2.flac", album: "New")]
        store.tracks[1].draft.title = "staged"
        store.selectedIDs = [store.tracks[0].id]
        let ids = store.tracks.map(\.id)

        await store.renameFolders(template: "%album%", collisionPolicy: .suffix, onlySelected: true)?.value

        XCTAssertEqual(store.tracks.map(\.id), ids)
        XCTAssertEqual(store.selectedIDs, [ids[0]])
        XCTAssertEqual(store.tracks.map(\.parentFolderName), ["New", "New"])
        XCTAssertEqual(store.tracks[1].draft.title, "staged")
        XCTAssertTrue(store.tracks[1].hasChanges)
        XCTAssertFalse(store.isFileOperationInProgress)
        XCTAssertEqual(try names("New"), ["1.flac", "2.flac"])
    }
}
