import Foundation
import XCTest

@testable import TagCraft

final class ReleaseLookupAndProvidersTests: XCTestCase {

    private func makeArtwork(_ marker: UInt8) -> ArtworkData {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: marker, count: 128) + Data([0xFF, 0xD9])
        return ArtworkData(data: data, mimeType: "image/jpeg")
    }

    private func makeTaglessTrack(path: String, duration: TimeInterval) -> AudioTrack {
        var props = AudioProperties()
        props.duration = duration
        return AudioTrack(
            url: URL(fileURLWithPath: path),
            format: .flac,
            properties: props,
            metadata: AudioMetadata()
        )
    }

    // MARK: - 1. Tagless Path Parsing & 3-Stage Fallback Query Cleaning

    func testTaglessFilePathParsingAndFallbackQueryStages() {
        // Case A: Artist - Album/01 - Track (Original Mix).flac (zero tags)
        let trackA = makeTaglessTrack(
            path: "/audio/Bicep - Isles (2021) [FLAC] WEB/01 - Atlas (Original Mix).flac",
            duration: 352
        )
        let queryA = FilenameParser.extractQuery(for: trackA)
        XCTAssertEqual(queryA.trackNumberHint, "1")
        XCTAssertEqual(queryA.artist, "Bicep")
        XCTAssertEqual(queryA.title, "Atlas (Original Mix)")
        XCTAssertEqual(queryA.albumHint, "Isles")
        XCTAssertEqual(queryA.yearHint, "2021")

        let stagesA = FilenameParser.fallbackQueries(for: queryA)
        XCTAssertEqual(stagesA.count, 4)
        XCTAssertEqual(stagesA[0].searchQueryWithAlbum, "Bicep Atlas (Original Mix) Isles")
        XCTAssertEqual(stagesA[1].title, "Atlas")
        XCTAssertEqual(stagesA[1].searchQueryWithAlbum, "Bicep Atlas Isles")
        XCTAssertEqual(stagesA[2].searchQuery, "Bicep Atlas")
        XCTAssertTrue(stagesA[2].albumHint.isEmpty)
        XCTAssertTrue(stagesA[3].artist.isEmpty)
        XCTAssertEqual(stagesA[3].searchQuery, "Atlas")

        // Case B: Artist/Album/01. Track.flac (zero tags)
        let trackB = makeTaglessTrack(
            path: "/library/Burial/Untrue (2007) Vinyl/01. Archangel (Remastered 2020) feat. Guest [FLAC].flac",
            duration: 238
        )
        let queryB = FilenameParser.extractQuery(for: trackB)
        XCTAssertEqual(queryB.trackNumberHint, "1")
        XCTAssertEqual(queryB.artist, "Burial")
        XCTAssertEqual(queryB.albumHint, "Untrue")
        XCTAssertEqual(queryB.yearHint, "2007")

        let cleanedTitleB = FilenameParser.cleanForFallbackSearch(queryB.title)
        XCTAssertEqual(cleanedTitleB, "Archangel")

        // Case C: Underscores and 01 - Artist - Title format in generic Downloads folder
        let trackC = makeTaglessTrack(
            path: "/root/Downloads/03_-_Four_Tet_-_Two_Thousand_and_Seventeen_320kbps.mp3",
            duration: 252
        )
        // Case D: Downloader-sanitized filename with 3-digit track number & inline underscore (005. R_I - The Wave.flac)
        let trackD = makeTaglessTrack(
            path: "/root/Downloads/005. R_I - The Wave.flac",
            duration: 215
        )
        let queryD = FilenameParser.extractQuery(for: trackD)
        XCTAssertEqual(queryD.trackNumberHint, "5")
        XCTAssertEqual(queryD.artist, "R_I")
        XCTAssertEqual(queryD.title, "The Wave")

        let stagesD = FilenameParser.fallbackQueries(for: queryD)
        let termsD = stagesD.map(\.searchQuery)
        XCTAssertTrue(termsD.contains("R&I The Wave"), "Fallback must try '&' variant for R_I: \(termsD)")
        XCTAssertTrue(termsD.contains("R I The Wave"), "Fallback must try space variant for R_I: \(termsD)")
        XCTAssertEqual(stagesD.last?.artist, "")
        XCTAssertEqual(stagesD.last?.title, "The Wave")

        // Verify fuzzy artist & duration scoring matches R_I -> R&I and AC_DC -> AC/DC
        var metaD = AudioMetadata()
        metaD.title = "The Wave"
        metaD.artist = "R&I"
        metaD.album = "The Wave"
        let candD = SearchCandidate(
            id: "cand-ri",
            source: .itunes,
            metadata: metaD,
            artworkURL: URL(string: "https://example.com/wave.jpg"),
            duration: 216,
            score: 0
        )
        let scoreD = MetadataMatcher.score(candidate: candD, query: queryD, trackDuration: 215)
        XCTAssertGreaterThan(scoreD, 0.85, "005. R_I - The Wave.flac must strongly match R&I - The Wave")

        // Leading 1_ track number
        let parsed1 = FilenameParser.parseFilename("1_AC_DC - Back In Black")
        XCTAssertEqual(parsed1.trackNumber, "1")
        XCTAssertEqual(parsed1.artist, "AC_DC")
        XCTAssertEqual(parsed1.title, "Back In Black")
        XCTAssertEqual(MetadataMatcher.stringSimilarity("AC_DC", "AC/DC"), 1.0)
    }

    // MARK: - 2. Release-First Album Mapping (6 tracks including messy filenames)

    func testReleaseFirstSixTrackAlbumMappingWithMessyFilenames() {
        let folder = "/library/Boards of Canada - Geogaddi (2002) [FLAC]"
        let tracks = [
            makeTaglessTrack(path: "\(folder)/01 - Ready Lets Go.flac", duration: 59),
            makeTaglessTrack(path: "\(folder)/02 - Music Is Math.flac", duration: 321),
            makeTaglessTrack(path: "\(folder)/03 - Beware the Friendly Stranger.flac", duration: 37),
            makeTaglessTrack(path: "\(folder)/04 - Gyroscope.flac", duration: 214),
            // Messy filenames with track numbers + durations matching within ±5s
            makeTaglessTrack(path: "\(folder)/05_unknown_vinyl_rip_sideB.flac", duration: 229),
            makeTaglessTrack(path: "\(folder)/06_rip_track_06_final.flac", duration: 277)
        ]

        let warpRelease = AlbumRelease(
            id: "discogs-12345",
            source: .discogs,
            title: "Geogaddi",
            artist: "Boards of Canada",
            year: "2002",
            genre: "Electronic, IDM",
            label: "Warp Records",
            catalogNumber: "WARP LP 101",
            artworkURL: URL(string: "https://example.com/geogaddi-hires.jpg"),
            thumbnailURL: URL(string: "https://example.com/geogaddi-thumb.jpg"),
            tracks: [
                AlbumReleaseTrack(trackNumber: 1, title: "Ready Lets Go", duration: 59),
                AlbumReleaseTrack(trackNumber: 2, title: "Music Is Math", duration: 321),
                AlbumReleaseTrack(trackNumber: 3, title: "Beware the Friendly Stranger", duration: 37),
                AlbumReleaseTrack(trackNumber: 4, title: "Gyroscope", duration: 214),
                AlbumReleaseTrack(trackNumber: 5, title: "Sunshine Recorder", duration: 231),
                AlbumReleaseTrack(trackNumber: 6, title: "Julie and Candy", duration: 275)
            ]
        )

        let altRelease = AlbumRelease(
            id: "itunes-alb-999",
            source: .itunes,
            title: "Geogaddi (Japan Edition)",
            artist: "Boards of Canada",
            year: "2002",
            genre: "Electronic",
            artworkURL: URL(string: "https://example.com/geogaddi-jp.jpg"),
            tracks: warpRelease.tracks
        )

        let sharedCover = makeArtwork(0x77)
        let match = ReleaseFirstMatcher.matchFolderToReleases(
            tracks: tracks,
            releases: [warpRelease, altRelease],
            folderAlbumHint: "Geogaddi",
            sharedArtworkByReleaseID: [warpRelease.id: sharedCover]
        )

        XCTAssertNotNil(match)
        guard let match else { return }
        XCTAssertEqual(match.release.id, warpRelease.id)
        XCTAssertEqual(match.matchedResults.count, 6)
        XCTAssertTrue(match.unmatchedTrackIDs.isEmpty)
        XCTAssertEqual(match.coverage, 1.0, accuracy: 0.001)

        // Verify all 6 tracks — including the 2 messy filenames — got exact release metadata, label, catno, and same artwork
        let expectedTitles = [
            "Ready Lets Go",
            "Music Is Math",
            "Beware the Friendly Stranger",
            "Gyroscope",
            "Sunshine Recorder",
            "Julie and Candy"
        ]
        for (idx, res) in match.matchedResults.enumerated() {
            XCTAssertEqual(res.enrichedMetadata?.title, expectedTitles[idx])
            XCTAssertEqual(res.enrichedMetadata?.album, "Geogaddi")
            XCTAssertEqual(res.enrichedMetadata?.label, "Warp Records")
            XCTAssertEqual(res.enrichedMetadata?.catalogNumber, "WARP LP 101")
            XCTAssertEqual(res.enrichedMetadata?.artwork, sharedCover)
            // Alternative release must be preserved so user can switch in 1 click
            XCTAssertEqual(res.allCandidates.count, 2)
            XCTAssertEqual(res.allCandidates.first?.releaseID, warpRelease.id)
            XCTAssertEqual(res.allCandidates.last?.releaseID, altRelease.id)
        }
    }

    // MARK: - 3. Discogs Response Parsing & Rate-Limit Handling

    func testDiscogsReleaseParsingAndRateLimitHeaders() throws {
        let sampleJSON = """
        {
          "id": 456789,
          "title": "Selected Ambient Works 85-92",
          "artists_sort": "Aphex Twin (2)",
          "year": 1992,
          "labels": [
            { "name": "Apollo (4)", "catno": "AMB 3922" }
          ],
          "genres": ["Electronic"],
          "styles": ["Ambient", "IDM"],
          "formats": [
            { "name": "Vinyl", "descriptions": ["LP", "Album"] }
          ],
          "images": [
            { "type": "secondary", "uri": "https://img.discogs.com/back.jpg", "uri150": "https://img.discogs.com/back-150.jpg" },
            { "type": "primary", "uri": "https://img.discogs.com/front.jpg", "uri150": "https://img.discogs.com/front-150.jpg" }
          ],
          "tracklist": [
            { "position": "", "type_": "heading", "title": "Side A" },
            { "position": "A1", "type_": "track", "title": "Xtal", "duration": "4:54" },
            { "position": "A2", "type_": "track", "title": "Tha", "duration": "9:06" },
            { "position": "B1", "type_": "track", "title": "Pulsewidth", "duration": "3:46" }
          ]
        }
        """

        let release = try XCTUnwrap(DiscogsProvider.parseReleaseDetail(data: Data(sampleJSON.utf8)))
        XCTAssertEqual(release.id, "discogs-456789")
        XCTAssertEqual(release.title, "Selected Ambient Works 85-92")
        XCTAssertEqual(release.artist, "Aphex Twin")
        XCTAssertEqual(release.year, "1992")
        XCTAssertEqual(release.label, "Apollo")
        XCTAssertEqual(release.catalogNumber, "AMB 3922")
        XCTAssertEqual(release.genre, "Electronic, Ambient")
        XCTAssertEqual(release.artworkURL?.absoluteString, "https://img.discogs.com/front.jpg")
        XCTAssertEqual(release.tracks.count, 3)
        XCTAssertEqual(release.tracks[0].title, "Xtal")
        XCTAssertEqual(release.tracks[0].trackNumber, 1)
        XCTAssertEqual(release.tracks[0].duration ?? 0, 294, accuracy: 0.1)
        XCTAssertEqual(release.tracks[2].trackNumber, 3)

        // Rate limit: HTTP 429 with Retry-After
        let rate429 = DiscogsRateLimiter.evaluateHeaders(
            statusCode: 429,
            headers: ["X-Discogs-Ratelimit-Remaining": "0", "Retry-After": "8"]
        )
        XCTAssertTrue(rate429.shouldRetry)
        XCTAssertEqual(rate429.retryAfterSeconds, 8)
        XCTAssertEqual(rate429.suggestedDelaySeconds, 8)

        // Rate limit: low remaining quota triggers proactive slowdown
        let lowRem = DiscogsRateLimiter.evaluateHeaders(
            statusCode: 200,
            headers: ["X-Discogs-Ratelimit-Remaining": "1"]
        )
        XCTAssertFalse(lowRem.shouldRetry)
        XCTAssertEqual(lowRem.remaining, 1)
        XCTAssertGreaterThanOrEqual(lowRem.suggestedDelaySeconds, 5.0)
    }

    // MARK: - 4. AcoustID Parsing & Safe Fallback When fpcalc Is Missing

    func testAcoustIDParsingAndSafeFallbackWithoutFpcalc() async {
        let fpJSON = #"{"duration": 248.4, "fingerprint": "AQAA_TEST_FINGERPRINT"}"#
        let parsedFP = AcoustIDService.parseFpcalcOutput(Data(fpJSON.utf8))
        XCTAssertEqual(parsedFP?.duration ?? 0, 248.4, accuracy: 0.01)
        XCTAssertEqual(parsedFP?.fingerprint, "AQAA_TEST_FINGERPRINT")

        let acoustIDJSON = """
        {
          "status": "ok",
          "results": [
            {
              "id": "aid-1",
              "score": 0.97,
              "recordings": [
                {
                  "id": "rec-123",
                  "title": "Windowlicker",
                  "duration": 367.0,
                  "artists": [{ "name": "Aphex Twin" }],
                  "releasegroups": [
                    {
                      "id": "rg-comp",
                      "title": "Warp 10+3 Compilation",
                      "type": "Album",
                      "secondarytypes": ["Compilation"],
                      "releases": [{ "id": "rel-comp", "title": "Warp 10+3 Compilation" }]
                    },
                    {
                      "id": "rg-alb",
                      "title": "Windowlicker",
                      "type": "Album",
                      "secondarytypes": [],
                      "releases": [
                        {
                          "id": "rel-main-uuid",
                          "title": "Windowlicker",
                          "date": { "year": 1999 },
                          "mediums": [
                            { "position": 1, "track_count": 3, "tracks": [{ "position": 1 }] }
                          ]
                        }
                      ]
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        let q = ParsedTrackQuery(artist: "", title: "unknown", albumHint: "")
        let hits = AcoustIDService.parseAcoustIDResponse(data: Data(acoustIDJSON.utf8), trackDuration: 367, query: q)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].source, .acoustID)
        XCTAssertEqual(hits[0].metadata.title, "Windowlicker")
        XCTAssertEqual(hits[0].metadata.artist, "Aphex Twin")
        XCTAssertEqual(hits[0].metadata.album, "Windowlicker")
        XCTAssertEqual(hits[0].metadata.year, "1999")
        XCTAssertEqual(hits[0].metadata.trackNumber, "1")
        XCTAssertEqual(hits[0].metadata.trackTotal, "3")
        XCTAssertEqual(hits[0].artworkURL?.absoluteString, "https://coverartarchive.org/release/rel-main-uuid/front-500")
        XCTAssertGreaterThan(hits[0].score, 0.85)

        // Safe fallback when fpcalc binary does not exist
        let outcome = await AcoustIDService.lookupTrack(
            fileURL: URL(fileURLWithPath: "/tmp/nonexistent-track.flac"),
            trackDuration: 240,
            query: q,
            apiKey: "test-key",
            fpcalcPath: "/tmp/definitely-missing-fpcalc-binary"
        )
        if case .fpcalcNotFound = outcome {
            // Expected safe fallback
        } else {
            XCTFail("Expected .fpcalcNotFound when fpcalc binary is missing")
        }
    }

    // MARK: - 5. SemVer Comparison & GitHub Releases JSON Parsing

    func testUpdateCheckerSemVerAndGitHubReleaseParsing() throws {
        XCTAssertTrue(UpdateChecker.isVersion("v1.1.0", newerThan: "1.0.2"))
        XCTAssertTrue(UpdateChecker.isVersion("1.10.0", newerThan: "v1.2.9"))
        XCTAssertTrue(UpdateChecker.isVersion("2.0.0", newerThan: "1.99.99"))
        XCTAssertFalse(UpdateChecker.isVersion("v1.1.0", newerThan: "1.1.0"))
        XCTAssertFalse(UpdateChecker.isVersion("v1.0.9", newerThan: "1.1.0"))
        XCTAssertFalse(UpdateChecker.isVersion("invalid", newerThan: "1.1.0"))
        XCTAssertFalse(UpdateChecker.isVersion("1.1", newerThan: "1.0.0"))

        let ghJSON = """
        {
          "tag_name": "v1.2.0",
          "html_url": "https://github.com/amboorg/TagCraft/releases/tag/v1.2.0",
          "body": "- Release-First Album Lookup\\n- Discogs & AcoustID",
          "assets": [
            {
              "name": "TagCraft-1.2.0-macOS.zip",
              "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft-1.2.0-macOS.zip"
            },
            {
              "name": "TagCraft_1.2.0_x64-setup.exe",
              "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft_1.2.0_x64-setup.exe"
            }
          ]
        }
        """

        let info = try XCTUnwrap(UpdateChecker.parseReleaseJSON(Data(ghJSON.utf8)))
        XCTAssertEqual(info.version, "v1.2.0")
        XCTAssertEqual(info.releaseURL.absoluteString, "https://github.com/amboorg/TagCraft/releases/tag/v1.2.0")
        XCTAssertEqual(info.downloadURL.absoluteString, "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft-1.2.0-macOS.zip")
        XCTAssertTrue(info.notes.contains("Release-First Album Lookup"))
    }

    // MARK: - 6. Label (TPUB) & Catalog Number (TXXX:CATALOGNUMBER) Round-Trip Without Losing Foreign Frames

    func testID3LabelAndCatalogNumberRoundTripPreservesForeignTXXX() throws {
        // Build minimal ID3v2.3 tag with foreign TXXX (MusicBrainz Album Id)
        func frame(_ id: String, _ body: Data) -> Data {
            let len = body.count
            let sizeBytes = Data([UInt8((len >> 24) & 0xFF), UInt8((len >> 16) & 0xFF), UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
            return Data(id.utf8) + sizeBytes + Data([0, 0]) + body
        }
        let foreignTXXX = frame("TXXX", Data([0x00]) + Data("MusicBrainz Album Id\0b84ee12a-0000-4000-8000-000000000002".utf8))
        let titleFrame = frame("TIT2", Data([0x00]) + Data("Xtal".utf8))
        let body = titleFrame + foreignTXXX
        let n = body.count
        let syncsafe = Data([UInt8((n >> 21) & 0x7F), UInt8((n >> 14) & 0x7F), UInt8((n >> 7) & 0x7F), UInt8(n & 0x7F)])
        let existingTag = Data("ID3".utf8) + Data([3, 0, 0]) + syncsafe + body

        var meta = try XCTUnwrap(ID3Codec.parseID3v2(from: existingTag))
        meta.label = "Warp Records"
        meta.catalogNumber = "WARP LP 101"

        let updated = try ID3Codec.updatedTag(existing: existingTag, metadata: meta, changedFields: [.label, .catalogNumber])
        XCTAssertNotNil(updated.range(of: foreignTXXX), "Foreign TXXX frame must be preserved byte-for-byte")

        let reparsed = try XCTUnwrap(ID3Codec.parseID3v2(from: updated))
        XCTAssertEqual(reparsed.title, "Xtal")
        XCTAssertEqual(reparsed.label, "Warp Records")
        XCTAssertEqual(reparsed.catalogNumber, "WARP LP 101")
    }

    // MARK: - 7. Stage 2b Audit Fixes (#9 Rate Limiters)

    func testRateLimitersReserveSlotsBeforeSleepingForConcurrentCallers() async throws {
        @Sendable func measureSpan(count: Int, wait: @Sendable @escaping () async throws -> Void) async throws -> [TimeInterval] {
            let start = Date()
            return try await withThrowingTaskGroup(of: TimeInterval.self) { group in
                for _ in 0..<count {
                    group.addTask {
                        try await wait()
                        return Date().timeIntervalSince(start)
                    }
                }
                var times: [TimeInterval] = []
                for try await t in group {
                    times.append(t)
                }
                return times.sorted()
            }
        }

        let acoustLimiter = AcoustIDRateLimiter()
        let mbLimiter = MusicBrainzRateLimiter()
        let discogsLimiter = DiscogsRateLimiter()

        async let acoustTimes = measureSpan(count: 3) { try await acoustLimiter.waitTurn() }
        async let mbTimes = measureSpan(count: 3) { try await mbLimiter.waitTurn() }
        async let discogsTimes = measureSpan(count: 3) { try await discogsLimiter.waitTurn() }

        let (at, mt, dt) = try await (acoustTimes, mbTimes, discogsTimes)

        // 3 concurrent requests must reserve sequential slots: ~0, ~1*interval, ~2*interval
        XCTAssertGreaterThanOrEqual(at[2] - at[1], 0.25, "AcoustID concurrent callers overlapped: \(at)")
        XCTAssertGreaterThanOrEqual(at[2] - at[0], 0.60, "AcoustID total span too short: \(at)")

        XCTAssertGreaterThanOrEqual(mt[2] - mt[1], 0.80, "MusicBrainz concurrent callers overlapped: \(mt)")
        XCTAssertGreaterThanOrEqual(mt[2] - mt[0], 1.85, "MusicBrainz total span too short: \(mt)")

        XCTAssertGreaterThanOrEqual(dt[2] - dt[1], 0.80, "Discogs concurrent callers overlapped: \(dt)")
        XCTAssertGreaterThanOrEqual(dt[2] - dt[0], 1.85, "Discogs total span too short: \(dt)")
    }
}
