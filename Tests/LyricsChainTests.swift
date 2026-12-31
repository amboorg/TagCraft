import XCTest
@testable import TagCraft

final class LyricsChainTests: XCTestCase {
    private var folder: URL!
    private var cache: LookupCache!
    private let server = Server()

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tagcraft-chain-\(UUID().uuidString)")
        cache = LookupCache(directory: folder)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Answers by host; a host without an answer says 404
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: Result<LyricsHTTPResponse, LyricsError>] = [:]
        private var log: [URLRequest] = []

        var requests: [URLRequest] { lock.withLock { log } }
        var hosts: [String] { requests.compactMap { $0.url?.host } }

        func answer(_ host: String, _ result: Result<LyricsHTTPResponse, LyricsError>) {
            lock.withLock { answers[host] = result }
        }

        var transport: LrcLibProvider.Transport {
            { [self] request in
                try lock.withLock {
                    log.append(request)
                    return try (answers[request.url?.host ?? ""] ?? .success(LyricsHTTPResponse(status: 404))).get()
                }
            }
        }
    }

    private func ok(_ json: String) -> Result<LyricsHTTPResponse, LyricsError> {
        .success(LyricsHTTPResponse(status: 200, body: Data(json.utf8)))
    }

    private func record(_ id: Int, synced: String? = nil, plain: String? = nil) -> String {
        let fields = ["syncedLyrics": synced, "plainLyrics": plain].compactMapValues { $0 }
        let extra = fields.map { "\"\($0.key)\": \(String(data: try! JSONEncoder().encode($0.value), encoding: .utf8)!)" }
        return "{" + (["\"id\": \(id)", "\"trackName\": \"Song\"", "\"artistName\": \"Artist\"", "\"duration\": 200"] + extra)
            .joined(separator: ", ") + "}"
    }

    private func lrc(_ name: String, _ base: String, headers: [String: String] = [:]) -> LrcLibProvider {
        LrcLibProvider(
            transport: server.transport, cache: cache, gate: RequestGate(limit: 100, window: 1),
            name: name, baseURL: base, headers: headers
        )
    }

    private func chain() -> LyricsFinder {
        LyricsFinder(providers: [
            lrc("LRCLIB", "https://lrclib.net"),
            lrc("Karalyr", "https://www.karalyr.com", headers: ["X-Karalyr-Client": "TagCraft/test"]),
            LyricsOvhProvider(transport: server.transport, cache: cache)
        ])
    }

    private let query = LyricsQuery(title: "Song", artist: "Artist", duration: 200)

    func testFallsBackWhenTheFirstSourceHasNothing() async throws {
        server.answer("www.karalyr.com", ok(record(7, synced: "[00:01.00]<00:01.00>Hello <00:01.50>world")))
        server.answer("lrclib.net", .success(LyricsHTTPResponse(status: 404)))
        // LRCLIB answers 404 to both "get" and "search"
        let match = try await chain().find(query, preference: .preferSynced)
        XCTAssertEqual(match.result, .synced("[00:01.00]<00:01.00>Hello <00:01.50>world"))
        XCTAssertEqual(match.candidates.first?.source, "Karalyr")
        XCTAssertEqual(match.candidates.first?.plain, "Hello world")
        XCTAssertEqual(server.hosts, ["lrclib.net", "lrclib.net", "www.karalyr.com"])
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "X-Karalyr-Client"), "TagCraft/test")
        XCTAssertNil(server.requests.first?.value(forHTTPHeaderField: "X-Karalyr-Client"))
    }

    func testLyricsOvhIsTheLastResortAndOnlyForPlainText() async throws {
        server.answer("api.lyrics.ovh", ok(#"{"lyrics": "Paroles de la chanson Song par Artist\r\nOne\n\n\n\nTwo"}"#))
        let match = try await chain().find(query, preference: .preferSynced)
        XCTAssertEqual(match.result, .plain("One\n\nTwo"))
        XCTAssertEqual(match.selectedID, "Lyrics.ovh")

        let before = server.requests.count
        let synced = try await chain().find(LyricsQuery(title: "Other", artist: "Artist"), preference: .syncedOnly)
        XCTAssertEqual(synced.result, .notFound)
        XCTAssertFalse(server.hosts.dropFirst(before).contains("api.lyrics.ovh"))
    }

    func testFailuresOfLyricsOvhCountAsNothingFound() async throws {
        for failure in [.success(LyricsHTTPResponse(status: 503)), Result<LyricsHTTPResponse, LyricsError>.failure(.timedOut),
                        ok("<html>")] {
            server.answer("api.lyrics.ovh", failure)
            let match = try await chain().find(query, preference: .preferSynced)
            XCTAssertEqual(match.result, .notFound)
        }
        // None of them was cached
        XCTAssertEqual(server.hosts.filter { $0 == "api.lyrics.ovh" }.count, 3)
    }

    func testABrokenSourceDoesNotStopTheOthers() async throws {
        server.answer("lrclib.net", .failure(.timedOut))
        server.answer("www.karalyr.com", ok(record(1, synced: "[00:01.00]Line")))
        let match = try await chain().find(query, preference: .preferSynced)
        XCTAssertEqual(match.result, .synced("[00:01.00]Line"))

        // Nothing anywhere: the failure is reported for this track
        server.answer("www.karalyr.com", .success(LyricsHTTPResponse(status: 500)))
        do {
            _ = try await chain().find(LyricsQuery(title: "Other", artist: "Artist"), preference: .preferSynced)
            XCTFail("expected an error")
        } catch let error as LyricsError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    func testOtherResultsKeepWhatOneSourceFound() async throws {
        server.answer("lrclib.net", .failure(.timedOut))
        server.answer("api.lyrics.ovh", ok(#"{"lyrics": "Words"}"#))
        let all = try await chain().alternatives(for: query)
        XCTAssertEqual(all.map(\.source), ["Lyrics.ovh"])
        let synced = try await chain().alternatives(for: LyricsQuery(title: "Song", artist: "Artist"), preference: .plainOnly)
        XCTAssertEqual(synced.map(\.source), ["Lyrics.ovh"])
    }

    func testCustomURL() {
        XCTAssertEqual(LyricsSources.normalizedEndpoint(" https://my.host/lrc// "), "https://my.host/lrc")
        XCTAssertEqual(LyricsSources.normalizedEndpoint("HTTP://192.168.1.5:3000"), "HTTP://192.168.1.5:3000")
        for bad in ["", "my.host", "ftp://my.host", "https://", "https://my.host/?a=1", "https://my.host#x",
                    "https://user:secret@my.host", "https://my host"] {
            XCTAssertNil(LyricsSources.normalizedEndpoint(bad), bad)
        }
        let sources = LyricsSources(useKaralyr: true, customURL: "http://localhost:3000/")
        XCTAssertEqual(sources.providers().map(\.name), ["Custom", "LRCLIB", "Karalyr", "Lyrics.ovh"])
        XCTAssertEqual(LyricsSources().providers().map(\.name), ["LRCLIB", "Lyrics.ovh"])
        XCTAssertEqual(LyricsSources(customURL: "nonsense").providers().map(\.name), ["LRCLIB", "Lyrics.ovh"])
    }

    func testEveryServerHasItsOwnCache() async throws {
        server.answer("one.test", ok(record(1, plain: "One")))
        server.answer("two.test", ok(record(1, plain: "Two")))
        let one = try await lrc("Custom", "https://one.test").exactMatch(for: query)
        let two = try await lrc("Custom", "https://two.test").exactMatch(for: query)
        XCTAssertEqual([one?.plain, two?.plain], ["One", "Two"])
        XCTAssertEqual(server.requests.first?.url?.path, "/api/get")
    }

    func testSettingsAreKept() {
        let name = "tagcraft-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(LyricsSources.load(from: defaults), LyricsSources())
        let changed = LyricsSources(useLRCLIB: false, useKaralyr: true, useLyricsOvh: false, customURL: "https://a.b")
        changed.save(to: defaults)
        XCTAssertEqual(LyricsSources.load(from: defaults), changed)
    }

    func testOvhAddress() {
        XCTAssertEqual(
            LyricsOvhProvider.url(artist: "AC/DC", title: "Who? #1 100%")?.absoluteString,
            "https://api.lyrics.ovh/v1/AC%2FDC/Who%3F%20%231%20100%25"
        )
        XCTAssertNil(LyricsOvhProvider.url(artist: "..", title: "a"))
        XCTAssertNil(LyricsOvhProvider.url(artist: "", title: "a"))
    }
}
