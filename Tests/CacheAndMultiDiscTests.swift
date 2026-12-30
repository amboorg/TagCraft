import Foundation
import XCTest

@testable import TagCraft

final class CacheAndMultiDiscTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tagcraft-v120-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeArtwork(_ marker: UInt8) -> ArtworkData {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: marker, count: 128) + Data([0xFF, 0xD9])
        return ArtworkData(data: data, mimeType: "image/jpeg")
    }

    private func makeTrack(
        path: String,
        title: String = "",
        artist: String = "",
        album: String = "",
        trackNumber: String = "",
        discNumber: String = "",
        duration: TimeInterval = 240
    ) -> AudioTrack {
        var meta = AudioMetadata()
        meta.title = title
        meta.artist = artist
        meta.album = album
        meta.trackNumber = trackNumber
        meta.discNumber = discNumber
        var props = AudioProperties()
        props.duration = duration
        return AudioTrack(
            url: URL(fileURLWithPath: path),
            format: .flac,
            properties: props,
            metadata: meta
        )
    }

    // MARK: - 1. Local Release Cache Tests

    func testLookupCacheHitMissKeyNormalizationAndClear() async {
        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 50)
        let k1 = LookupCache.makeKey(provider: "MusicBrainz", kind: "Release-Search", parts: ["  Pink   Floyd ", "The Wall"])
        let k2 = LookupCache.makeKey(provider: "musicbrainz", kind: "release-search", parts: ["pink floyd", "the   wall"])
        XCTAssertEqual(k1, k2)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let miss = await cache.get(key: k1, now: t0)
        XCTAssertNil(miss)

        let payload = Data(#"{"releases":[{"id":"rel-1"}]}"#.utf8)
        await cache.set(key: k1, payload: payload, now: t0)

        let hit = await cache.get(key: k2, now: t0.addingTimeInterval(30))
        XCTAssertEqual(hit, payload)

        let stats = await cache.stats()
        XCTAssertEqual(stats.entryCount, 1)
        XCTAssertGreaterThan(stats.totalBytes, 0)

        let removed = await cache.clear()
        XCTAssertEqual(removed, 1)
        let afterClear = await cache.stats()
        XCTAssertEqual(afterClear.entryCount, 0)
    }

    func testCacheKeyVersionPrefixIgnoresLegacyUnversionedEntries() async {
        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 50)
        let legacyKey = "deezer|track-search|daft punk|10"
        let currentKey = LookupCache.makeKey(provider: "deezer", kind: "track-search", parts: ["daft punk", "10"])

        XCTAssertTrue(currentKey.hasPrefix("v2|"), "Cache key must carry v2 version prefix: \(currentKey)")
        XCTAssertNotEqual(currentKey, legacyKey)

        // An error cached under the legacy v1 key must never be returned for a v2 lookup
        let quotaError = Data(#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.utf8)
        await cache.set(key: legacyKey, payload: quotaError)
        let hit = await cache.get(key: currentKey)
        XCTAssertNil(hit)
    }

    func testFetchCachedJSONCachesOnlyValid2xxNonErrorParsedPayloads() async {
        struct SampleResp: Decodable, Equatable {
            let data: [String]
        }

        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 50)
        let key = LookupCache.makeKey(provider: "deezer", kind: "track-search", parts: ["quota-test"])

        // 1. Non-2xx HTTP status must not be cached
        let r500: SampleResp? = await OnlineProviders.fetchCachedJSON(
            key: key,
            cache: cache,
            decode: { try JSONDecoder().decode(SampleResp.self, from: $0) },
            fetch: { (Data(#"{"data":["x"]}"#.utf8), 500) }
        )
        XCTAssertNil(r500)
        let c1 = await cache.get(key: key)
        XCTAssertNil(c1)

        // 2. HTTP 200 Deezer quota error JSON must not be cached
        let quota = Data(#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.utf8)
        XCTAssertTrue(OnlineProviders.hasAPIError(quota))
        let rQuota: SampleResp? = await OnlineProviders.fetchCachedJSON(
            key: key,
            cache: cache,
            decode: { try JSONDecoder().decode(SampleResp.self, from: $0) },
            fetch: { (quota, 200) }
        )
        XCTAssertNil(rQuota)
        let c2 = await cache.get(key: key)
        XCTAssertNil(c2)

        // 3. HTTP 200 unparseable / wrong-schema JSON must not be cached
        let rBad: SampleResp? = await OnlineProviders.fetchCachedJSON(
            key: key,
            cache: cache,
            decode: { try JSONDecoder().decode(SampleResp.self, from: $0) },
            fetch: { (Data(#"{"unexpected":true}"#.utf8), 200) }
        )
        XCTAssertNil(rBad)
        let c3 = await cache.get(key: key)
        XCTAssertNil(c3)

        // 4. Valid HTTP 200 parsed JSON must be cached and reused without re-fetching
        var fetchCalls = 0
        let rOk: SampleResp? = await OnlineProviders.fetchCachedJSON(
            key: key,
            cache: cache,
            decode: { try JSONDecoder().decode(SampleResp.self, from: $0) },
            fetch: {
                fetchCalls += 1
                return (Data(#"{"data":["One More Time"]}"#.utf8), 200)
            }
        )
        XCTAssertEqual(rOk, SampleResp(data: ["One More Time"]))
        XCTAssertEqual(fetchCalls, 1)

        let rCached: SampleResp? = await OnlineProviders.fetchCachedJSON(
            key: key,
            cache: cache,
            decode: { try JSONDecoder().decode(SampleResp.self, from: $0) },
            fetch: {
                fetchCalls += 1
                return nil
            }
        )
        XCTAssertEqual(rCached, SampleResp(data: ["One More Time"]))
        XCTAssertEqual(fetchCalls, 1, "Second call must hit cache without re-fetching")
    }

    func testLookupCacheTTLExpirationAndLRUEviction() async {
        let cache = LookupCache(directory: tempDir, ttl: 100, maxEntries: 2)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let k1 = LookupCache.makeKey(provider: "itunes", kind: "search", parts: ["alpha"])
        let k2 = LookupCache.makeKey(provider: "itunes", kind: "search", parts: ["beta"])
        let k3 = LookupCache.makeKey(provider: "itunes", kind: "search", parts: ["gamma"])

        await cache.set(key: k1, payload: Data("1".utf8), now: t0)
        await cache.set(key: k2, payload: Data("2".utf8), now: t0.addingTimeInterval(10))

        // Touch k1 at t+80 so k2 becomes least-recently-used
        let touched = await cache.get(key: k1, now: t0.addingTimeInterval(80))
        XCTAssertEqual(touched, Data("1".utf8))

        // Insert k3 -> maxEntries=2 evicts k2, keeps k1 and k3
        await cache.set(key: k3, payload: Data("3".utf8), now: t0.addingTimeInterval(90))
        let k2After = await cache.get(key: k2, now: t0.addingTimeInterval(95))
        let k1After = await cache.get(key: k1, now: t0.addingTimeInterval(95))
        let k3After = await cache.get(key: k3, now: t0.addingTimeInterval(95))
        XCTAssertNil(k2After)
        XCTAssertEqual(k1After, Data("1".utf8))
        XCTAssertEqual(k3After, Data("3".utf8))

        // Past TTL (created at t0, ttl=100 -> expired at t0+101)
        let expired = await cache.get(key: k1, now: t0.addingTimeInterval(101))
        XCTAssertNil(expired)
    }

    func testLookupCacheConcurrentAtomicWritesLeaveNoCorruptOrTempFiles() async throws {
        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 50)
        let key = LookupCache.makeKey(provider: "discogs", kind: "release-detail", parts: ["987654"])

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for iter in 0..<10 {
                        let json = Data("{\"worker\":\(worker),\"iter\":\(iter)}".utf8)
                        await cache.set(key: key, payload: json)
                        if let readBack = await cache.get(key: key) {
                            let parsed = try? JSONSerialization.jsonObject(with: readBack)
                            XCTAssertNotNil(parsed)
                        }
                    }
                }
            }
        }

        let finalData = await cache.get(key: key)
        XCTAssertNotNil(finalData)
        if let finalData {
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: finalData))
        }
        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertFalse(files.contains(where: { $0.pathExtension == "tmp" }), "No stray .tmp files should remain")
    }

    func testLookupCacheDefaultLimitsSupport100kTracks() {
        XCTAssertEqual(LookupCache.defaultMaxEntries, 20_000)
        XCTAssertEqual(LookupCache.defaultMaxBytes, 500 * 1024 * 1024)
    }

    func testLookupCacheByteBudgetAndPersistedIndexReload() async {
        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 100, maxBytes: 1_500)
        let payload = Data(repeating: 0x78, count: 320) // ~430B base64 inside JSON envelope
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 0..<6 {
            let key = LookupCache.makeKey(provider: "deezer", kind: "album", parts: ["\(i)"])
            await cache.set(key: key, payload: payload, now: t0.addingTimeInterval(Double(i * 10)))
        }

        let stats = await cache.stats()
        XCTAssertLessThanOrEqual(stats.totalBytes, 1_500)
        XCTAssertGreaterThanOrEqual(stats.entryCount, 2)
        await cache.flushIndex()

        // Reload in a brand-new LookupCache instance -> reads _index.v1 directly
        let reloaded = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 100, maxBytes: 1_500)
        let reloadedStats = await reloaded.stats()
        XCTAssertEqual(reloadedStats, stats)
        let newest = LookupCache.makeKey(provider: "deezer", kind: "album", parts: ["5"])
        let hit = await reloaded.get(key: newest, now: t0.addingTimeInterval(100))
        XCTAssertEqual(hit, payload)
    }

    func testLookupCacheLegacyFlatFileFallbackAndClear() async throws {
        let key = LookupCache.makeKey(provider: "itunes", kind: "album", parts: ["legacy"])
        let legacyFile = tempDir.appendingPathComponent(LookupCache.fileName(forKey: key))
        let payload = Data(#"{"legacy":true}"#.utf8)
        let legacyJSON: [String: Any] = [
            "key": key,
            "createdAt": 1_700_000_000.0,
            "lastAccessedAt": 1_700_000_000.0,
            "payload": payload.base64EncodedString()
        ]
        let raw = try JSONSerialization.data(withJSONObject: legacyJSON)
        try raw.write(to: legacyFile)

        let cache = LookupCache(directory: tempDir, ttl: 3600, maxEntries: 100)
        let t = Date(timeIntervalSince1970: 1_700_000_020)
        let hit = await cache.get(key: key, now: t)
        XCTAssertEqual(hit, payload)
        let stats = await cache.stats()
        XCTAssertEqual(stats.entryCount, 1)

        let removed = await cache.clear()
        XCTAssertEqual(removed, 1)
        let after = await cache.stats()
        XCTAssertEqual(after.entryCount, 0)
    }

    func testLookupCacheBenchmark20kEntriesScaleAndPruneSpeed() async {
        let cache = LookupCache(
            directory: tempDir,
            ttl: LookupCache.defaultTTL,
            maxEntries: LookupCache.defaultMaxEntries,
            maxBytes: LookupCache.defaultMaxBytes
        )
        let payload = Data(#"{"release":"Benchmark Album","tracks":10,"year":"2024"}"#.utf8)
        let baseTs: TimeInterval = 1_700_000_000

        // 1. Write 20,200 entries -> 200 O(log N) LRU evictions
        let tWrite = CFAbsoluteTimeGetCurrent()
        for i in 0..<20_200 {
            await cache.set(key: "mb|rel|\(i)", payload: payload, now: Date(timeIntervalSince1970: baseTs + Double(i)))
        }
        await cache.flushIndex()
        let writeMs = Int((CFAbsoluteTimeGetCurrent() - tWrite) * 1000)

        let stats = await cache.stats()
        XCTAssertEqual(stats.entryCount, 20_000)

        let checkDate = Date(timeIntervalSince1970: baseTs + 30_000)
        let evicted0 = await cache.get(key: "mb|rel|0", now: checkDate)
        let evicted199 = await cache.get(key: "mb|rel|199", now: checkDate)
        let kept200 = await cache.get(key: "mb|rel|200", now: checkDate)
        XCTAssertNil(evicted0)
        XCTAssertNil(evicted199)
        XCTAssertEqual(kept200, payload)

        // 2. Measure prune() on full 20,000-entry cache (in-memory index -> zero JSON reads)
        let tPrune = CFAbsoluteTimeGetCurrent()
        await cache.prune(now: checkDate)
        let pruneMs = Int((CFAbsoluteTimeGetCurrent() - tPrune) * 1000)

        // 3. Measure cold restart index load on 20,000 entries
        let tReload = CFAbsoluteTimeGetCurrent()
        let reloaded = LookupCache(
            directory: tempDir,
            ttl: LookupCache.defaultTTL,
            maxEntries: LookupCache.defaultMaxEntries,
            maxBytes: LookupCache.defaultMaxBytes
        )
        let reloadedStats = await reloaded.stats()
        let reloadMs = Int((CFAbsoluteTimeGetCurrent() - tReload) * 1000)

        XCTAssertEqual(reloadedStats.entryCount, 20_000)
        XCTAssertLessThan(pruneMs, 500, "prune() on 20,000 entries took \(pruneMs)ms")
        XCTAssertLessThan(reloadMs, 1000, "cold index reload on 20,000 entries took \(reloadMs)ms")
        print("[SWIFT BENCH 20k] write+200evict=\(writeMs)ms | prune=\(pruneMs)ms | cold_reload=\(reloadMs)ms | bytes=\(reloadedStats.totalBytes)")
    }

    // MARK: - 2. Multi-Disc Box Set Grouping, Parsing & Matching

    func testMultiDiscSubfoldersAndFlatFilenamesGroupAndExtractDiscNumber() {
        let base = "/library/Pink Floyd - The Wall (1979)"
        let paths = [
            "\(base)/CD1/01 - In the Flesh?.flac",
            "\(base)/CD01/02 - The Thin Ice.flac",
            "\(base)/Disc 2/01 - Hey You.flac",
            "\(base)/Disk 2/02 - Is There Anybody Out There?.flac",
            "\(base)/Side A/01 - Track A.flac",
            "\(base)/Side B/01 - Track B.flac"
        ]
        let expectedRoot = URL(fileURLWithPath: base).standardizedFileURL.path
        for p in paths {
            let groupDir = FilenameParser.albumGroupDirectory(for: URL(fileURLWithPath: p)).path
            XCTAssertEqual(groupDir, expectedRoot, "Disc subfolder \(p) must group under album root")
        }

        // Verify disc numbers from subfolders
        XCTAssertEqual(FilenameParser.extractQuery(for: makeTrack(path: paths[0])).discNumberHint, "1")
        XCTAssertEqual(FilenameParser.extractQuery(for: makeTrack(path: paths[2])).discNumberHint, "2")
        XCTAssertEqual(FilenameParser.extractQuery(for: makeTrack(path: paths[4])).discNumberHint, "1")
        XCTAssertEqual(FilenameParser.extractQuery(for: makeTrack(path: paths[5])).discNumberHint, "2")

        // Flat folder filenames: "1-01 - Title", "2-01 - Title", "Disc 2 - 03 - Title" and DISCNUMBER tag
        let flat1 = FilenameParser.parseFilenameWithDisc("1-01 - In the Flesh?")
        XCTAssertEqual(flat1.discNumber, "1")
        XCTAssertEqual(flat1.trackNumber, "1")
        XCTAssertEqual(flat1.title, "In the Flesh?")

        let flat2 = FilenameParser.parseFilenameWithDisc("Disc 2 - 03 - Comfortably Numb")
        XCTAssertEqual(flat2.discNumber, "2")
        XCTAssertEqual(flat2.trackNumber, "3")
        XCTAssertEqual(flat2.title, "Comfortably Numb")

        let taggedFlat = makeTrack(path: "\(base)/01 - Hey You.flac", title: "Hey You", discNumber: "2/2")
        XCTAssertEqual(FilenameParser.extractQuery(for: taggedFlat).discNumberHint, "2")

        // Edge case: Live Trax, Vol. 75 and Vol. 74 MUST NOT merge into one group!
        let vol75 = FilenameParser.albumGroupDirectory(for: URL(fileURLWithPath: "/library/Dave Matthews Band - Live Trax, Vol. 75/01 - Seek Up.flac")).path
        let vol74 = FilenameParser.albumGroupDirectory(for: URL(fileURLWithPath: "/library/Dave Matthews Band - Live Trax, Vol. 74/01 - Seek Up.flac")).path
        XCTAssertNotEqual(vol75, vol74)
    }

    func testMultiDiscBoxSetReleaseFirstMatchesBothDiscsWithoutTrackConfusion() {
        let base = "/library/Pink Floyd - The Wall (1979)"
        let tracks = [
            makeTrack(path: "\(base)/CD1/01 - In the Flesh?.flac", duration: 199),
            makeTrack(path: "\(base)/CD1/02 - The Thin Ice.flac", duration: 147),
            makeTrack(path: "\(base)/CD1/03 - Another Brick in the Wall, Pt. 1.flac", duration: 191),
            makeTrack(path: "\(base)/CD2/01 - Hey You.flac", duration: 280),
            makeTrack(path: "\(base)/CD2/02 - Is There Anybody Out There?.flac", duration: 164),
            makeTrack(path: "\(base)/CD2/03 - Comfortably Numb.flac", duration: 382)
        ]

        // Competing 1-disc release with wrong disc numbering
        let singleDiscRel = AlbumRelease(
            id: "rel-single",
            source: .itunes,
            title: "The Wall",
            artist: "Pink Floyd",
            year: "1979",
            artworkURL: URL(string: "https://example.com/wall-1cd.jpg"),
            tracks: [
                AlbumReleaseTrack(trackNumber: 1, discNumber: 1, title: "In the Flesh?", artist: "Pink Floyd", duration: 199),
                AlbumReleaseTrack(trackNumber: 2, discNumber: 1, title: "The Thin Ice", artist: "Pink Floyd", duration: 147),
                AlbumReleaseTrack(trackNumber: 3, discNumber: 1, title: "Another Brick in the Wall, Pt. 1", artist: "Pink Floyd", duration: 191),
                AlbumReleaseTrack(trackNumber: 4, discNumber: 1, title: "Hey You", artist: "Pink Floyd", duration: 280),
                AlbumReleaseTrack(trackNumber: 5, discNumber: 1, title: "Is There Anybody Out There?", artist: "Pink Floyd", duration: 164),
                AlbumReleaseTrack(trackNumber: 6, discNumber: 1, title: "Comfortably Numb", artist: "Pink Floyd", duration: 382)
            ]
        )

        // True 2-disc box set release
        let twoDiscRel = AlbumRelease(
            id: "rel-box-2cd",
            source: .musicBrainz,
            title: "The Wall",
            artist: "Pink Floyd",
            year: "1979",
            artworkURL: URL(string: "https://example.com/wall-2cd.jpg"),
            tracks: [
                AlbumReleaseTrack(trackNumber: 1, discNumber: 1, title: "In the Flesh?", artist: "Pink Floyd", duration: 199),
                AlbumReleaseTrack(trackNumber: 2, discNumber: 1, title: "The Thin Ice", artist: "Pink Floyd", duration: 147),
                AlbumReleaseTrack(trackNumber: 3, discNumber: 1, title: "Another Brick in the Wall, Pt. 1", artist: "Pink Floyd", duration: 191),
                AlbumReleaseTrack(trackNumber: 1, discNumber: 2, title: "Hey You", artist: "Pink Floyd", duration: 280),
                AlbumReleaseTrack(trackNumber: 2, discNumber: 2, title: "Is There Anybody Out There?", artist: "Pink Floyd", duration: 164),
                AlbumReleaseTrack(trackNumber: 3, discNumber: 2, title: "Comfortably Numb", artist: "Pink Floyd", duration: 382)
            ]
        )

        let boxArt = makeArtwork(0x55)
        let match = ReleaseFirstMatcher.matchFolderToReleases(
            tracks: tracks,
            releases: [singleDiscRel, twoDiscRel],
            folderAlbumHint: "The Wall",
            sharedArtworkByReleaseID: ["rel-box-2cd": boxArt]
        )

        XCTAssertNotNil(match)
        XCTAssertEqual(match?.release.id, "rel-box-2cd", "Multi-disc release must beat single-disc release")
        XCTAssertEqual(match?.matchedResults.count, 6)

        let byID = Dictionary(uniqueKeysWithValues: (match?.matchedResults ?? []).map { ($0.trackID, $0) })
        for i in 0..<3 {
            let meta = byID[tracks[i].id]?.enrichedMetadata
            XCTAssertEqual(meta?.discNumber, "1")
            XCTAssertEqual(meta?.discTotal, "2")
            XCTAssertEqual(meta?.trackNumber, "\(i + 1)")
            XCTAssertEqual(meta?.trackTotal, "3")
            XCTAssertEqual(meta?.artwork, boxArt)
        }
        for i in 3..<6 {
            let meta = byID[tracks[i].id]?.enrichedMetadata
            XCTAssertEqual(meta?.discNumber, "2")
            XCTAssertEqual(meta?.discTotal, "2")
            XCTAssertEqual(meta?.trackNumber, "\(i - 2)")
            XCTAssertEqual(meta?.trackTotal, "3")
            XCTAssertEqual(meta?.artwork, boxArt)
        }
    }

    func testMultiDiscSubfoldersUnifyInAlbumConsensusAndShareSingleCover() async {
        let base = "/library/Pink Floyd - The Wall (1979)"
        let wallArt = makeArtwork(0xAA)
        let compArt = makeArtwork(0xCC)

        let tracks = [
            makeTrack(path: "\(base)/CD1/01 - In the Flesh?.flac", title: "In the Flesh?", artist: "Pink Floyd"),
            makeTrack(path: "\(base)/CD1/02 - The Thin Ice.flac", title: "The Thin Ice", artist: "Pink Floyd"),
            makeTrack(path: "\(base)/CD2/01 - Hey You.flac", title: "Hey You", artist: "Pink Floyd"),
            makeTrack(path: "\(base)/CD2/02 - Comfortably Numb.flac", title: "Comfortably Numb", artist: "Pink Floyd")
        ]

        func cand(_ id: String, _ title: String, _ album: String, _ artURL: String, _ score: Double, _ comp: Bool = false) -> SearchCandidate {
            var m = AudioMetadata()
            m.title = title
            m.artist = "Pink Floyd"
            m.album = album
            m.albumArtist = "Pink Floyd"
            m.year = "1979"
            return SearchCandidate(id: id, source: .itunes, metadata: m, artworkURL: URL(string: artURL), score: score, isCompilation: comp)
        }

        // CD1 tracks + CD2 track 1 matched "The Wall"; CD2 track 2 drifted to "Echoes: Best Of"
        var results: [TrackLookupResult] = []
        for i in 0..<3 {
            let c = cand("wall-\(i)", tracks[i].draft.title, "The Wall", "https://example.com/wall.jpg", 0.95)
            var enr = c.metadata
            enr.artwork = wallArt
            results.append(TrackLookupResult(trackID: tracks[i].id, bestCandidate: c, allCandidates: [c], enrichedMetadata: enr, errorMessage: nil))
        }
        let drift = cand("comp-3", "Comfortably Numb", "Echoes: The Best of Pink Floyd", "https://example.com/comp.jpg", 0.92, true)
        let wall3 = cand("wall-3", "Comfortably Numb", "The Wall", "https://example.com/wall.jpg", 0.88)
        var enr3 = drift.metadata
        enr3.artwork = compArt
        results.append(TrackLookupResult(trackID: tracks[3].id, bestCandidate: drift, allCandidates: [drift, wall3], enrichedMetadata: enr3, errorMessage: nil))

        let reconciled = await BatchAutoTagger.applyAlbumConsensus(
            tracks: tracks,
            results: results,
            options: AutoTagOptions(),
            allowNetworkEnrichment: false
        )

        for res in reconciled {
            XCTAssertEqual(res.bestCandidate?.metadata.album, "The Wall")
            XCTAssertEqual(res.enrichedMetadata?.artwork, wallArt, "CD1 and CD2 must converge on the same cover art")
        }
    }

    func testDiscogsMultiDiscHeadingsAndPositionsParseCorrectly() {
        let json = """
        {
          "id": 999001,
          "title": "The Wall",
          "artists_sort": "Pink Floyd",
          "year": 1979,
          "tracklist": [
            { "position": "", "type_": "heading", "title": "Disc 1" },
            { "position": "1", "type_": "track", "title": "In the Flesh?", "duration": "3:19" },
            { "position": "2", "type_": "track", "title": "The Thin Ice", "duration": "2:27" },
            { "position": "", "type_": "heading", "title": "Disc 2" },
            { "position": "1", "type_": "track", "title": "Hey You", "duration": "4:40" },
            { "position": "CD2-02", "type_": "track", "title": "Comfortably Numb", "duration": "6:22" }
          ]
        }
        """
        let rel = DiscogsProvider.parseReleaseDetail(data: Data(json.utf8))
        XCTAssertNotNil(rel)
        XCTAssertEqual(rel?.tracks.count, 4)
        XCTAssertEqual(rel?.tracks[0].discNumber, 1)
        XCTAssertEqual(rel?.tracks[0].trackNumber, 1)
        XCTAssertEqual(rel?.tracks[2].discNumber, 2)
        XCTAssertEqual(rel?.tracks[2].trackNumber, 1)
        XCTAssertEqual(rel?.tracks[3].discNumber, 2)
        XCTAssertEqual(rel?.tracks[3].trackNumber, 2)
    }
}
