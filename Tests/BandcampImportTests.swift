import XCTest
@testable import TagCraft

final class BandcampImportTests: XCTestCase {
    private let page = URL(string: "https://artist.bandcamp.com/album/record")!

    private func html(_ json: String) -> String {
        "<html><head><script type=\"application/ld+json\">\n\(json)\n</script></head><body></body></html>"
    }

    private let album = """
    {"@type": "MusicAlbum", "name": "Record", "byArtist": {"@type": "MusicGroup", "name": "Artist"},
     "datePublished": "04 Mar 2011 00:00:00 GMT", "keywords": ["electronic", "ambient"],
     "image": "https://f4.bcbits.com/img/a123_10.jpg",
     "track": {"@type": "ItemList", "itemListElement": [
       {"@type": "ListItem", "position": 1, "item": {"name": "Key", "duration": "P00H01M05S"}},
       {"@type": "ListItem", "position": 2, "item": {"name": "Door", "duration": "P00H01M51S"}},
       {"@type": "ListItem", "position": 3, "item": {"name": "Guest", "duration": "P00H03M00S",
         "byArtist": {"name": "Someone"}}}]}}
    """

    private func track(_ name: String, _ duration: Double, _ title: String = "") -> AudioTrack {
        var properties = AudioProperties()
        properties.duration = duration
        var metadata = AudioMetadata()
        metadata.title = title
        metadata.comment = "keep"
        return AudioTrack(
            url: URL(fileURLWithPath: "/tmp/none/\(name).mp3"), format: .mp3, properties: properties, metadata: metadata
        )
    }

    func testAlbum() throws {
        let release = try BandcampImport.parse(html: html(album), pageURL: page)
        XCTAssertEqual(release.album, "Record")
        XCTAssertEqual(release.artist, "Artist")
        XCTAssertEqual(release.year, "2011")
        XCTAssertEqual(release.genre, "Electronic")
        XCTAssertEqual(release.originalImageURL?.absoluteString, "https://f4.bcbits.com/img/a123_0.jpg")
        XCTAssertEqual(release.tracks.map(\.title), ["Key", "Door", "Guest"])
        XCTAssertEqual(release.tracks.map(\.number), [1, 2, 3])
        XCTAssertEqual(release.tracks.map(\.duration), [65, 111, 180])

        let guest = BandcampImport.metadata(of: release, track: 2)
        XCTAssertEqual([guest.artist, guest.albumArtist, guest.trackNumber, guest.trackTotal], ["Someone", "Artist", "3", "3"])
    }

    func testSingle() throws {
        let json = """
        {"@type": "MusicRecording", "name": "Sweden", "duration": "PT3M35S", "byArtist": {"name": "C418"},
         "keywords": "ambient, game", "image": ["https://example.org/a.png"], "datePublished": "2011-03-04"}
        """
        let release = try BandcampImport.parse(html: html(json), pageURL: page)
        XCTAssertEqual(release.album, "")
        XCTAssertEqual(release.year, "2011")
        XCTAssertEqual(release.genre, "Ambient")
        XCTAssertNil(release.originalImageURL)
        XCTAssertEqual(release.tracks, [.init(number: 0, title: "Sweden", artist: "", duration: 215)])
        let metadata = BandcampImport.metadata(of: release, track: 0)
        XCTAssertEqual([metadata.title, metadata.artist, metadata.trackNumber, metadata.albumArtist], ["Sweden", "C418", "", ""])
        // A single file takes a single track whatever it is called
        let file = track("unrelated", 10)
        XCTAssertEqual(BandcampImport.match(release, to: [file]), [file.id: 0])
    }

    func testPageWithoutReleaseData() {
        for text in ["<html><body>Nothing</body></html>", html("{\"@type\": \"Organization\", \"name\": \"X\"}"),
                     html("not json"), html("{\"@type\": \"MusicAlbum\", \"name\": \"Empty\"}")] {
            XCTAssertThrowsError(try BandcampImport.parse(html: text, pageURL: page)) {
                XCTAssertEqual($0 as? BandcampError, .noRelease)
            }
        }
    }

    func testAddresses() {
        XCTAssertEqual(BandcampImport.url(from: " artist.bandcamp.com/track/a ")?.absoluteString, "https://artist.bandcamp.com/track/a")
        XCTAssertNotNil(BandcampImport.url(from: "https://music.example.org/album/x"))
        for bad in ["", "ftp://a.com/x", "file:///etc/hosts", "just words", "word"] {
            XCTAssertNil(BandcampImport.url(from: bad), bad)
        }
    }

    func testFetchReportsStatusAndReadsThePage() async throws {
        let body = Data(html(album).utf8)
        let release = try await BandcampImport.fetch(page) { request in
            XCTAssertNotNil(request.value(forHTTPHeaderField: "User-Agent"))
            return LyricsHTTPResponse(status: 200, body: body)
        }
        XCTAssertEqual(release.tracks.count, 3)
        do {
            _ = try await BandcampImport.fetch(page) { _ in LyricsHTTPResponse(status: 404) }
            XCTFail("expected an error")
        } catch let error as BandcampError {
            XCTAssertEqual(error, .service("HTTP 404"))
        }
    }

    @MainActor
    func testFilesAreMatchedAndOnlyTheDraftsChange() throws {
        let release = try BandcampImport.parse(html: html(album), pageURL: page)
        let tracks = [track("02 Door", 111), track("01 Key", 65), track("zzz", 500, "Unrelated")]
        let matches = BandcampImport.match(release, to: tracks)
        XCTAssertEqual(matches, [tracks[0].id: 1, tracks[1].id: 0])

        let store = AppStore()
        store.tracks = tracks
        store.stageImport(release, matches: matches, artwork: nil, overwrite: true)
        XCTAssertEqual(store.tracks[0].draft.title, "Door")
        XCTAssertEqual(store.tracks[0].draft.album, "Record")
        XCTAssertEqual(store.tracks[0].draft.comment, "keep")
        XCTAssertEqual(store.tracks[0].original.title, "")
        XCTAssertEqual(store.tracks[2].draft, tracks[2].draft)
    }
}
