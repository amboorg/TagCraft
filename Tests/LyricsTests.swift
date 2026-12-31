import Foundation
import XCTest

@testable import TagCraft

/// LRCLIB answers come from `FakeServer`; nothing here uses the network.
final class LyricsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tagcraft-lyrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Requests

    func testExactRequestHasAllParametersAndUserAgent() async throws {
        let server = FakeServer([.json(record(1, synced: "[00:01.00]Hi", plain: "Hi"))])
        let query = LyricsQuery(title: "Rock & Roll + 1", artist: "Кино; Other", album: "A=B?", duration: 215.6)
        let match = try await finder(server).find(query, preference: .preferSynced)
        XCTAssertEqual(match.result, .synced("[00:01.00]Hi"))

        let requests = await server.requests
        XCTAssertEqual(requests.count, 1)
        let url = try XCTUnwrap(requests[0].url)
        XCTAssertEqual(url.host, "lrclib.net")
        XCTAssertEqual(url.path, "/api/get")
        XCTAssertEqual(parameters(url), [
            "track_name": "Rock & Roll + 1", "artist_name": "Кино; Other", "album_name": "A=B?", "duration": "216"
        ])
        XCTAssertFalse(url.absoluteString.contains("+"), "servers read + as a space")
        let agent = try XCTUnwrap(requests[0].value(forHTTPHeaderField: "User-Agent"))
        XCTAssertNotNil(agent.range(
            of: #"^TagCraft/\S+ \(https://github\.com/amboorg/TagCraft\)$"#, options: .regularExpression
        ), agent)
    }

    func testDurationIsRoundedAndOmittedOutsideOfTheAcceptedRange() {
        func duration(_ value: Double) -> Int? { LyricsQuery(title: "T", artist: "A", duration: value).duration }
        XCTAssertEqual(duration(0.5), 1)
        XCTAssertEqual(duration(200.49), 200)
        XCTAssertEqual(duration(3600.4), 3600)
        for value in [0, 0.4, 3600.6, -5, .nan, .infinity] { XCTAssertNil(duration(value), "\(value)") }
    }

    func testNotFoundFallsBackToSearch() async throws {
        let server = FakeServer([
            .init(status: 404, body: Data(#"{"message":"Failed to find specified track","name":"TrackNotFound","statusCode":404}"#.utf8)),
            .json([record(1, duration: 300, synced: "[00:01.00]No"), record(2, duration: 201, synced: "[00:01.00]Yes")])
        ])
        let match = try await finder(server).find(query(200), preference: .preferSynced)
        XCTAssertEqual(match.result, .synced("[00:01.00]Yes"))
        XCTAssertEqual(match.selectedID, "LRCLIB-2")
        XCTAssertEqual(match.candidates.count, 2)
        let requests = await server.requests
        XCTAssertEqual(requests.compactMap { $0.url?.path }, ["/api/get", "/api/search"])
        XCTAssertEqual(parameters(try XCTUnwrap(requests[1].url)), ["track_name": "Song", "artist_name": "Artist"])
    }

    func testTrackWithoutArtistIsOnlySearched() async throws {
        let server = FakeServer([.json([record(1, duration: 200, plain: "Text")])])
        let match = try await finder(server).find(
            LyricsQuery(title: "Song", artist: "", duration: 200), preference: .preferSynced
        )
        XCTAssertEqual(match.result, .plain("Text"))
        let count = await server.requests.count
        XCTAssertEqual(count, 1)
    }

    func testInstrumentalHasNoText() async throws {
        let server = FakeServer([.json(record(1, instrumental: true, plain: ""))])
        let match = try await finder(server).find(query(200), preference: .preferSynced)
        XCTAssertEqual(match.result, .instrumental)
        XCTAssertNil(match.result.text)
    }

    func testTooManyRequestsWaitsForRetryAfter() async throws {
        let server = FakeServer([
            .init(status: 429, retryAfter: "0.3"), .json(record(1, plain: "Text"))
        ])
        let start = Date()
        let match = try await finder(server).find(query(200), preference: .preferSynced)
        XCTAssertEqual(match.result, .plain("Text"))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.3)
    }

    func testLongRetryAfterIsReportedAndBlocksFurtherRequests() async throws {
        let server = FakeServer([.init(status: 429, retryAfter: "3600"), .json(record(1, plain: "Text"))])
        let finder = finder(server)
        for _ in 0..<2 {
            do {
                _ = try await finder.find(query(200), preference: .preferSynced)
                XCTFail("must throw")
            } catch {
                XCTAssertEqual(error as? LyricsError, .rateLimited)
            }
        }
        let count = await server.requests.count
        XCTAssertEqual(count, 1)
    }

    func testRetryAfterCanBeADate() {
        let now = Date(timeIntervalSince1970: 1_445_412_420) // Wed, 21 Oct 2015 07:27:00 GMT
        XCTAssertEqual(LrcLibProvider.retryDelay("Wed, 21 Oct 2015 07:28:00 GMT", now: now), 60)
        XCTAssertEqual(LrcLibProvider.retryDelay(" 7 "), 7)
        XCTAssertNil(LrcLibProvider.retryDelay("soon"))
        XCTAssertNil(LrcLibProvider.retryDelay(nil))
    }

    func testTimeoutAndServerErrorsAreNotCached() async throws {
        let server = FakeServer([
            .init(status: 500), .init(status: 502), .init(status: 500), .json([Any]()), .json(record(1, plain: "Text"))
        ])
        let finder = finder(server)
        await server.failNext(with: LyricsError.timedOut)
        do {
            _ = try await LyricsFinder(providers: finder.providers).find(
                LyricsQuery(title: "Song", artist: ""), preference: .preferSynced
            )
            XCTFail("must throw")
        } catch {
            XCTAssertEqual(error as? LyricsError, .timedOut)
        }
        do {
            _ = try await finder.find(query(200), preference: .preferSynced)
            XCTFail("must throw")
        } catch {
            XCTAssertEqual(error as? LyricsError, .service("HTTP 500"))
        }
    }

    func testAnswersAreCachedIncludingNotFound() async throws {
        let server = FakeServer([.init(status: 404), .json([Any]()), .json(record(1, plain: "Text"))])
        let finder = finder(server)
        for _ in 0..<2 {
            let match = try await finder.find(query(200), preference: .preferSynced)
            XCTAssertEqual(match.result, .notFound)
        }
        for _ in 0..<2 {
            let match = try await finder.find(query(100), preference: .preferSynced)
            XCTAssertEqual(match.result, .plain("Text"))
        }
        let count = await server.requests.count
        XCTAssertEqual(count, 3)
    }

    // MARK: - Choosing

    func testSameLengthThenSyncedThenPlain() {
        let far = candidate("far", 210, synced: "[00:01.00]a")
        let plain = candidate("plain", 200, plain: "b")
        let synced = candidate("synced", 203, synced: "[00:01.00]c")
        let tooFar = candidate("4 seconds", 204, synced: "[00:01.00]d")
        func best(_ list: [LyricsCandidate], _ preference: LyricsPreference = .preferSynced) -> LyricsCandidate? {
            LyricsFinder.best(in: list, for: query(200), preference: preference)
        }

        XCTAssertEqual(best([far, plain, tooFar, synced])?.id, "synced")
        XCTAssertEqual(best([far, tooFar, plain])?.id, "plain")
        XCTAssertEqual(best([synced, plain], .plainOnly)?.id, "plain")
        XCTAssertNil(best([plain, far], .syncedOnly), "timestamps of another recording are wrong")
        XCTAssertNil(best([]))

        // Another length: words may be used, timestamps may not
        let fallback = best([far])
        XCTAssertEqual(fallback.map { LyricsResult($0, preference: .preferSynced) }, .plain("a"))
        XCTAssertNil(best([candidate("other song", 210, plain: "x", title: "Different")]))
    }

    func testPreferenceDecidesWhichTextIsUsed() {
        let both = candidate("1", 200, synced: "[00:01.00]s", plain: "p")
        XCTAssertEqual(LyricsResult(both, preference: .preferSynced), .synced("[00:01.00]s"))
        XCTAssertEqual(LyricsResult(both, preference: .syncedOnly), .synced("[00:01.00]s"))
        XCTAssertEqual(LyricsResult(both, preference: .plainOnly), .plain("p"))
        XCTAssertEqual(LyricsResult(candidate("2", 200, plain: "p"), preference: .syncedOnly), .notFound)
        XCTAssertEqual(LyricsResult(candidate("3", 200, synced: "  \n", plain: ""), preference: .preferSynced), .notFound)
        // "Synced" text without timestamps is plain text
        XCTAssertEqual(LyricsResult(candidate("4", 200, synced: "words"), preference: .preferSynced), .plain("words"))
        XCTAssertEqual(
            LyricsResult(candidate("5", 200, synced: "[ar:X]\r\n[00:01.00] one\r\n[00:02.00][00:03.00]two"), preference: .plainOnly),
            .plain("one\ntwo")
        )
    }

    // MARK: - .lrc files

    func testSidecarPathAndContent() throws {
        let audio = folder.appendingPathComponent("01. Кино - Группа крови (feat. X).v2.flac")
        XCTAssertEqual(LyricsSidecar.url(for: audio).lastPathComponent, "01. Кино - Группа крови (feat. X).v2.lrc")

        XCTAssertEqual(try LyricsSidecar.write("[00:01.00]Привет\r\n[00:02.00]мир\n\n", for: audio, overwrite: false), .saved)
        XCTAssertEqual(try Data(contentsOf: LyricsSidecar.url(for: audio)), Data("[00:01.00]Привет\n[00:02.00]мир\n".utf8))
    }

    func testSidecarIsOnlyReplacedWithOverwrite() throws {
        let audio = folder.appendingPathComponent("song.mp3")
        let target = LyricsSidecar.url(for: audio)
        try Data("mine".utf8).write(to: target)

        XCTAssertEqual(try LyricsSidecar.write("new", for: audio, overwrite: false), .skipped)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "mine")
        XCTAssertEqual(try LyricsSidecar.write(" \n", for: audio, overwrite: true), .skipped)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "mine")
        XCTAssertEqual(try LyricsSidecar.write("new", for: audio, overwrite: true), .saved)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new\n")

        let other = folder.appendingPathComponent("other.mp3")
        XCTAssertEqual(try LyricsSidecar.write("new", for: other, overwrite: true), .saved)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["other.lrc", "song.lrc"])
    }

    // MARK: - Tag changes and the sheet

    func testLyricsAreAChangeAndSurviveAutoTag() {
        let original = metadata(title: "T")
        var draft = original
        draft.lyrics = "Text"
        XCTAssertEqual(draft.modifiedFields(comparedTo: original), [.lyrics])
        XCTAssertEqual(FilenameParser.cleanMetadata(draft).lyrics, "Text")
        XCTAssertEqual(draft.merged(with: metadata(title: "New"), overwriteExisting: true, includeArtwork: true).lyrics, "Text")
    }

    @MainActor
    func testSheetSkipsTracksWithLyricsAndOnlyStages() async throws {
        let server = FakeServer([.json(record(1, synced: "[00:01.00]New", plain: "New"))])
        let store = AppStore()
        store.tracks = [track("has.mp3", lyrics: "Mine"), track("none.mp3", lyrics: "")]
        let ids = store.tracks.map(\.id)
        try Data("mine".utf8).write(to: folder.appendingPathComponent("none.lrc"))

        let model = LyricsFetchModel(finder: finder(server))
        model.start(tracks: store.tracks, destination: .both, preference: .preferSynced, overwrite: false)
        while model.isRunning { try await Task.sleep(nanoseconds: 5_000_000) }

        // The first one has lyrics but no .lrc, the second one the other way round
        XCTAssertEqual(Set(model.lyricsForTags.keys), [ids[1]])
        XCTAssertEqual(Set(model.lyricsForSidecars.keys), [ids[0]])

        store.stageLyrics(model.lyricsForTags, overwrite: false, replaceable: model.stagedTexts)
        model.markStaged(model.lyricsForTags)
        XCTAssertEqual(store.tracks.map(\.draft.lyrics), ["Mine", "[00:01.00]New"])
        XCTAssertEqual(store.tracks[1].original.lyrics, "")

        // Another version replaces the one that was just added, but never the user's own text
        model.choose(candidate("x", 200, plain: "Other"), for: ids[1])
        store.stageLyrics(model.lyricsForTags, overwrite: false, replaceable: model.stagedTexts)
        XCTAssertEqual(store.tracks.map(\.draft.lyrics), ["Mine", "Other"])

        let saved = await store.saveLyricsFiles([ids[0]: "a", ids[1]: "b"], overwrite: false)
        XCTAssertEqual(saved, [ids[0]])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("none.lrc"), encoding: .utf8), "mine")

        model.start(tracks: [store.tracks[0]], destination: .both, preference: .preferSynced, overwrite: false)
        while model.isRunning { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(model.rows.map(\.status), [.skipped])
    }

    // MARK: - Helpers

    private actor FakeServer {
        private(set) var requests: [URLRequest] = []
        private var answers: [LyricsHTTPResponse]
        private var failure: Error?

        init(_ answers: [LyricsHTTPResponse]) { self.answers = answers }

        func failNext(with error: Error) { failure = error }

        func answer(_ request: URLRequest) throws -> LyricsHTTPResponse {
            requests.append(request)
            if let error = failure {
                failure = nil
                throw error
            }
            return answers.isEmpty ? .init(status: 404) : answers.count == 1 ? answers[0] : answers.removeFirst()
        }
    }

    private func finder(_ server: FakeServer) -> LyricsFinder {
        LyricsFinder(providers: [LrcLibProvider(
            transport: { try await server.answer($0) },
            cache: LookupCache(directory: folder.appendingPathComponent("cache-\(UUID().uuidString)")),
            gate: RequestGate(limit: 1000, window: 1)
        )])
    }

    private func query(_ duration: Double) -> LyricsQuery {
        LyricsQuery(title: "Song", artist: "Artist", album: "Album", duration: duration)
    }

    private func candidate(
        _ id: String, _ duration: Double, synced: String? = nil, plain: String? = nil, title: String = "Song"
    ) -> LyricsCandidate {
        LyricsCandidate(id: id, source: "Test", title: title, artist: "Artist", duration: duration, synced: synced, plain: plain)
    }

    private func record(
        _ id: Int, duration: Double = 200, instrumental: Bool = false, synced: String? = nil, plain: String? = nil
    ) -> [String: Any] {
        [
            "id": id, "name": "Song", "trackName": "Song", "artistName": "Artist", "albumName": "Album",
            "duration": duration, "instrumental": instrumental, "hasWordSync": false,
            "plainLyrics": plain ?? NSNull(), "syncedLyrics": synced ?? NSNull()
        ]
    }

    private func parameters(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func metadata(title: String, artist: String = "", lyrics: String = "") -> AudioMetadata {
        var meta = AudioMetadata()
        meta.title = title
        meta.artist = artist
        meta.lyrics = lyrics
        return meta
    }

    private func track(_ name: String, lyrics: String) -> AudioTrack {
        var properties = AudioProperties()
        properties.duration = 200
        return AudioTrack(
            url: folder.appendingPathComponent(name), format: .mp3, properties: properties,
            metadata: metadata(title: "Song", artist: "Artist", lyrics: lyrics)
        )
    }
}

private extension LyricsHTTPResponse {
    static func json(_ object: Any) -> LyricsHTTPResponse {
        LyricsHTTPResponse(status: 200, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }
}
