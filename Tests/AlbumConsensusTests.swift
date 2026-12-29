import Foundation
import XCTest

@testable import TagCraft

final class AlbumConsensusTests: XCTestCase {

    // MARK: - Helpers

    private func makeArtwork(_ marker: UInt8) -> ArtworkData {
        let data = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(repeating: marker, count: 128) + Data([0xFF, 0xD9])
        return ArtworkData(data: data, mimeType: "image/jpeg")
    }

    private func makeTrack(
        path: String,
        title: String = "",
        artist: String = "",
        album: String = "",
        duration: TimeInterval = 240
    ) -> AudioTrack {
        var meta = AudioMetadata()
        meta.title = title
        meta.artist = artist
        meta.album = album
        var props = AudioProperties()
        props.duration = duration
        return AudioTrack(
            url: URL(fileURLWithPath: path),
            format: .flac,
            properties: props,
            metadata: meta
        )
    }

    private func makeCandidate(
        id: String,
        source: MetadataSource = .itunes,
        title: String,
        artist: String,
        album: String,
        year: String = "2013",
        artworkURL: String? = nil,
        duration: TimeInterval? = 240,
        score: Double,
        isCompilation: Bool = false
    ) -> SearchCandidate {
        var meta = AudioMetadata()
        meta.title = title
        meta.artist = artist
        meta.album = album
        meta.albumArtist = artist
        meta.year = year
        return SearchCandidate(
            id: id,
            source: source,
            metadata: meta,
            artworkURL: artworkURL.flatMap(URL.init(string:)),
            thumbnailURL: artworkURL.flatMap(URL.init(string:)),
            duration: duration,
            score: score,
            isCompilation: isCompilation
        )
    }

    // MARK: - Folder & Album-Tag Hint Extraction + Scoring Weight

    func testFolderParsingCleansJunkAndIgnoresGenericFolders() {
        let albumURL = URL(fileURLWithPath: "/audio/Daft Punk - Random Access Memories (2013) [FLAC 24bit] 320kbps/01 - Give Life Back to Music.flac")
        let parsed = FilenameParser.parseParentFolders(url: albumURL)
        XCTAssertEqual(parsed.artist, "Daft Punk")
        XCTAssertEqual(parsed.album, "Random Access Memories")
        XCTAssertEqual(parsed.year, "2013")

        let artistYearAlbumURL = URL(fileURLWithPath: "/audio/Radiohead - 1997 - OK Computer (FLAC)/01.flac")
        let parsed2 = FilenameParser.parseParentFolders(url: artistYearAlbumURL)
        XCTAssertEqual(parsed2.artist, "Radiohead")
        XCTAssertEqual(parsed2.album, "OK Computer")
        XCTAssertEqual(parsed2.year, "1997")

        let discSubfolderURL = URL(fileURLWithPath: "/audio/Pink Floyd - The Wall (1979)/CD1/01.flac")
        let parsed3 = FilenameParser.parseParentFolders(url: discSubfolderURL)
        XCTAssertEqual(parsed3.artist, "Pink Floyd")
        XCTAssertEqual(parsed3.album, "The Wall")
        XCTAssertEqual(parsed3.year, "1979")

        // Generic folders must be ignored
        for generic in ["Downloads", "Desktop", "Music", "Temp", "New Folder"] {
            let url = URL(fileURLWithPath: "/root/\(generic)/01 - Track.mp3")
            let p = FilenameParser.parseParentFolders(url: url)
            XCTAssertTrue(p.album.isEmpty, "Generic folder '\(generic)' should not produce an album hint")
        }

        // Preserve real song titles containing "24k"
        XCTAssertEqual(FilenameParser.cleanString("Bruno Mars - 24k Magic [320kbps]"), "Bruno Mars - 24k Magic")
    }

    func testAlbumHintAndFolderBonusBoostsMatchingCandidate() {
        let trackFromFolder = makeTrack(
            path: "/library/Daft Punk - Random Access Memories (2013) [FLAC]/08 - Get Lucky.flac",
            title: "Get Lucky",
            artist: "Daft Punk",
            album: "",
            duration: 248
        )
        let query = FilenameParser.extractQuery(for: trackFromFolder)
        XCTAssertEqual(query.albumHint, "Random Access Memories")
        XCTAssertEqual(query.folderAlbumHint, "Random Access Memories")

        let albumCand = makeCandidate(
            id: "album-1",
            title: "Get Lucky",
            artist: "Daft Punk",
            album: "Random Access Memories",
            artworkURL: "https://example.com/ram.jpg",
            duration: 248,
            score: 0
        )
        let singleCand = makeCandidate(
            id: "single-1",
            title: "Get Lucky",
            artist: "Daft Punk",
            album: "Get Lucky - Single",
            artworkURL: "https://example.com/single.jpg",
            duration: 248,
            score: 0
        )

        let albumScore = MetadataMatcher.score(candidate: albumCand, query: query, trackDuration: 248)
        let singleScore = MetadataMatcher.score(candidate: singleCand, query: query, trackDuration: 248)

        XCTAssertGreaterThan(albumScore, singleScore, "Album candidate matching folder name must outscore identical single")
        XCTAssertGreaterThanOrEqual(albumScore - singleScore, 0.08)

        // Existing album tag should also boost even inside a generic Downloads folder
        let trackWithTag = makeTrack(
            path: "/root/Downloads/08 - Get Lucky.mp3",
            title: "Get Lucky",
            artist: "Daft Punk",
            album: "Random Access Memories",
            duration: 248
        )
        let tagQuery = FilenameParser.extractQuery(for: trackWithTag)
        XCTAssertEqual(tagQuery.albumHint, "Random Access Memories")
        XCTAssertEqual(tagQuery.folderAlbumHint, "")

        let tagAlbumScore = MetadataMatcher.score(candidate: albumCand, query: tagQuery, trackDuration: 248)
        let tagSingleScore = MetadataMatcher.score(candidate: singleCand, query: tagQuery, trackDuration: 248)
        XCTAssertGreaterThan(tagAlbumScore, tagSingleScore, "Album candidate matching existing album tag must outscore single")
    }

    // MARK: - Album-Level Consensus

    func testSixTrackAlbumFolderConsensusFixesTwoOutliersAndUnifiesArtwork() async {
        let folder = "/library/Daft Punk - Random Access Memories (2013) [FLAC]"
        let albumArt = makeArtwork(0xAA)
        let singleArt = makeArtwork(0xBB)
        let compArt = makeArtwork(0xCC)

        let albumArtURL = "https://example.com/ram-cover.jpg"
        let singleArtURL = "https://example.com/single-cover.jpg"
        let compArtURL = "https://example.com/hits-cover.jpg"

        let titles = [
            "Give Life Back to Music",
            "The Game of Love",
            "Giorgio by Moroder",
            "Within",
            "Instant Crush",
            "Get Lucky"
        ]

        let tracks = titles.enumerated().map { idx, title in
            makeTrack(path: "\(folder)/0\(idx + 1) - \(title).flac", title: title, artist: "Daft Punk")
        }

        var initialResults: [TrackLookupResult] = []

        // First 4 tracks matched the correct album "Random Access Memories"
        for i in 0..<4 {
            let albCand = makeCandidate(
                id: "ram-\(i)",
                title: titles[i],
                artist: "Daft Punk",
                album: "Random Access Memories",
                artworkURL: albumArtURL,
                score: 0.96
            )
            var enriched = albCand.metadata
            enriched.artwork = albumArt
            initialResults.append(
                TrackLookupResult(
                    trackID: tracks[i].id,
                    bestCandidate: albCand,
                    allCandidates: [albCand],
                    enrichedMetadata: enriched,
                    errorMessage: nil
                )
            )
        }

        // Track 5 matched a compilation first, with the real album as candidate #2
        let compCand5 = makeCandidate(
            id: "comp-5",
            title: titles[4],
            artist: "Daft Punk",
            album: "Summer Electronic Hits 2013",
            artworkURL: compArtURL,
            score: 0.90,
            isCompilation: true
        )
        let albCand5 = makeCandidate(
            id: "ram-5",
            title: titles[4],
            artist: "Daft Punk",
            album: "Random Access Memories",
            artworkURL: albumArtURL,
            score: 0.87
        )
        var enriched5 = compCand5.metadata
        enriched5.artwork = compArt
        initialResults.append(
            TrackLookupResult(
                trackID: tracks[4].id,
                bestCandidate: compCand5,
                allCandidates: [compCand5, albCand5],
                enrichedMetadata: enriched5,
                errorMessage: nil
            )
        )

        // Track 6 matched a single first, with the real album as candidate #2 and another single as #3
        let singleCand6 = makeCandidate(
            id: "single-6",
            title: titles[5],
            artist: "Daft Punk",
            album: "Get Lucky - Single",
            artworkURL: singleArtURL,
            score: 0.92
        )
        let albCand6 = makeCandidate(
            id: "ram-6",
            title: titles[5],
            artist: "Daft Punk",
            album: "Random Access Memories",
            artworkURL: albumArtURL,
            score: 0.88
        )
        let altCand6 = makeCandidate(
            id: "alt-6",
            source: .deezer,
            title: titles[5],
            artist: "Daft Punk",
            album: "Club Anthems",
            artworkURL: compArtURL,
            score: 0.72
        )
        var enriched6 = singleCand6.metadata
        enriched6.artwork = singleArt
        initialResults.append(
            TrackLookupResult(
                trackID: tracks[5].id,
                bestCandidate: singleCand6,
                allCandidates: [singleCand6, albCand6, altCand6],
                enrichedMetadata: enriched6,
                errorMessage: nil
            )
        )

        let reconciled = await BatchAutoTagger.applyAlbumConsensus(
            tracks: tracks,
            results: initialResults,
            options: AutoTagOptions(),
            allowNetworkEnrichment: false
        )

        XCTAssertEqual(reconciled.count, 6)

        // All 6 tracks must now have "Random Access Memories" and identical cover art
        for (idx, res) in reconciled.enumerated() {
            XCTAssertEqual(res.bestCandidate?.metadata.album, "Random Access Memories", "Track \(idx + 1) should converge on consensus album")
            XCTAssertEqual(res.enrichedMetadata?.album, "Random Access Memories", "Track \(idx + 1) enriched album should match consensus")
            XCTAssertEqual(res.enrichedMetadata?.artwork, albumArt, "Track \(idx + 1) must share the exact same album artwork")
            XCTAssertEqual(res.allCandidates.first?.id, res.bestCandidate?.id, "Promoted candidate must be first in allCandidates")
        }

        // Alternative candidates must NOT be deleted so the user can still switch in 1 click
        XCTAssertEqual(reconciled[4].allCandidates.map(\.id), ["ram-5", "comp-5"])
        XCTAssertEqual(reconciled[5].allCandidates.map(\.id), ["ram-6", "single-6", "alt-6"])
    }

    func testMixedArtistFolderWithoutConsensusLeavesPerTrackResultsUntouched() async {
        let folder = "/library/Road Trip Mix"
        let items: [(String, String, String, UInt8)] = [
            ("Artist A", "Song 1", "Album Alpha", 0x11),
            ("Artist B", "Song 2", "Album Beta", 0x22),
            ("Artist C", "Song 3", "Album Gamma", 0x33),
            ("Artist D", "Song 4", "Album Delta", 0x44),
            ("Artist E", "Song 5", "Album Epsilon", 0x55),
            ("Artist F", "Song 6", "Album Zeta", 0x66)
        ]

        let tracks = items.enumerated().map { idx, item in
            makeTrack(path: "\(folder)/0\(idx + 1) - \(item.0) - \(item.1).mp3", title: item.1, artist: item.0)
        }

        let initialResults = items.enumerated().map { idx, item -> TrackLookupResult in
            let cand = makeCandidate(
                id: "mix-\(idx)",
                title: item.1,
                artist: item.0,
                album: item.2,
                artworkURL: "https://example.com/\(idx).jpg",
                score: 0.93
            )
            var enriched = cand.metadata
            enriched.artwork = makeArtwork(item.3)
            return TrackLookupResult(
                trackID: tracks[idx].id,
                bestCandidate: cand,
                allCandidates: [cand],
                enrichedMetadata: enriched,
                errorMessage: nil
            )
        }

        let reconciled = await BatchAutoTagger.applyAlbumConsensus(
            tracks: tracks,
            results: initialResults,
            options: AutoTagOptions(),
            allowNetworkEnrichment: false
        )

        for idx in items.indices {
            XCTAssertEqual(reconciled[idx].bestCandidate?.id, "mix-\(idx)")
            XCTAssertEqual(reconciled[idx].enrichedMetadata?.album, items[idx].2)
            XCTAssertEqual(reconciled[idx].enrichedMetadata?.artwork, makeArtwork(items[idx].3))
        }
    }

    func testFolderNameBreaksTieInConsensus() async {
        let folder = "/library/Daft Punk - Discovery (2001) [FLAC]"
        let discoveryArt = makeArtwork(0x42)
        let hitsArt = makeArtwork(0x99)

        let tracks = (1...4).map { i in
            makeTrack(path: "\(folder)/0\(i) - Track \(i).flac", title: "Track \(i)", artist: "Daft Punk")
        }

        var initialResults: [TrackLookupResult] = []
        // 2 tracks matched Discovery
        for i in 0..<2 {
            let disc = makeCandidate(
                id: "disc-\(i)",
                title: "Track \(i + 1)",
                artist: "Daft Punk",
                album: "Discovery",
                year: "2001",
                artworkURL: "https://example.com/discovery.jpg",
                score: 0.92
            )
            var enriched = disc.metadata
            enriched.artwork = discoveryArt
            initialResults.append(
                TrackLookupResult(trackID: tracks[i].id, bestCandidate: disc, allCandidates: [disc], enrichedMetadata: enriched, errorMessage: nil)
            )
        }
        // 2 tracks matched Greatest Hits (tie 2 vs 2), with Discovery as candidate #2
        for i in 2..<4 {
            let hits = makeCandidate(
                id: "hits-\(i)",
                title: "Track \(i + 1)",
                artist: "Daft Punk",
                album: "Musique Vol. 1",
                year: "2006",
                artworkURL: "https://example.com/hits.jpg",
                score: 0.91
            )
            let disc = makeCandidate(
                id: "disc-\(i)",
                title: "Track \(i + 1)",
                artist: "Daft Punk",
                album: "Discovery",
                year: "2001",
                artworkURL: "https://example.com/discovery.jpg",
                score: 0.88
            )
            var enriched = hits.metadata
            enriched.artwork = hitsArt
            initialResults.append(
                TrackLookupResult(trackID: tracks[i].id, bestCandidate: hits, allCandidates: [hits, disc], enrichedMetadata: enriched, errorMessage: nil)
            )
        }

        let reconciled = await BatchAutoTagger.applyAlbumConsensus(
            tracks: tracks,
            results: initialResults,
            options: AutoTagOptions(),
            allowNetworkEnrichment: false
        )

        for (idx, res) in reconciled.enumerated() {
            XCTAssertEqual(res.bestCandidate?.metadata.album, "Discovery", "Track \(idx + 1) should resolve tie using folder name")
            XCTAssertEqual(res.enrichedMetadata?.artwork, discoveryArt)
        }
        XCTAssertEqual(reconciled[2].allCandidates.map(\.id), ["disc-2", "hits-2"])
        XCTAssertEqual(reconciled[3].allCandidates.map(\.id), ["disc-3", "hits-3"])
    }

    func testArchivalLiveVolumeSeriesPreservesVolumeNumberAndTrackCount() async {
        // 1. Token & scoring guard: Vol. 75 must not merge with Vol. 74 or studio release
        XCTAssertEqual(MetadataMatcher.extractVolumeDiscTokens("Live Trax, Vol. 75"), ["vol:75"])
        XCTAssertEqual(MetadataMatcher.extractVolumeDiscTokens("Live Trax, Vol. 75 (Disc 2)"), ["disc:2", "vol:75"])
        XCTAssertEqual(MetadataMatcher.extractVolumeDiscTokens("The Wall CD1"), ["disc:1"])
        XCTAssertFalse(MetadataMatcher.areAlbumEditionsCompatible("Live Trax, Vol. 75", "Live Trax, Vol. 74"))
        XCTAssertFalse(MetadataMatcher.areAlbumEditionsCompatible("Live Trax, Vol. 75", "Before These Crowded Streets"))

        let folder = "/library/Dave Matthews Band - Live Trax, Vol. 75 (2025) [FLAC]"
        let songTitles = ["Seek Up", "Crush", "Two Step", "Ants Marching"]
        let durations: [TimeInterval] = [482, 415, 510, 390]

        let tracks = songTitles.enumerated().map { idx, title in
            makeTrack(
                path: "\(folder)/0\(idx + 1) - \(title).flac",
                title: title,
                artist: "Dave Matthews Band",
                album: "Live Trax, Vol. 75",
                duration: durations[idx]
            )
        }

        // Scoring check on single track
        let q0 = FilenameParser.extractQuery(for: tracks[0])
        let vol75Cand = makeCandidate(id: "v75-0", title: "Seek Up", artist: "Dave Matthews Band", album: "Live Trax, Vol. 75", year: "2025", duration: 482, score: 0)
        let vol74Cand = makeCandidate(id: "v74-0", title: "Seek Up", artist: "Dave Matthews Band", album: "Live Trax, Vol. 74", year: "2024", duration: 482, score: 0)
        let studioCand = makeCandidate(id: "stu-0", title: "Seek Up", artist: "Dave Matthews Band", album: "Remember Two Things", year: "1993", duration: 482, score: 0)

        let s75 = MetadataMatcher.score(candidate: vol75Cand, query: q0, trackDuration: 482)
        let s74 = MetadataMatcher.score(candidate: vol74Cand, query: q0, trackDuration: 482)
        let sStu = MetadataMatcher.score(candidate: studioCand, query: q0, trackDuration: 482)
        XCTAssertGreaterThan(s75, s74 + 0.25, "Exact volume Vol. 75 must strongly outscore Vol. 74")
        XCTAssertGreaterThan(s75, sStu + 0.20, "Exact live volume must strongly outscore studio album")

        // Release-First matcher: Vol. 75 (4 tracks matching folder count) beats Vol. 74 (6 tracks) and studio (10 tracks)
        let rel75 = AlbumRelease(
            id: "rel-v75",
            source: .itunes,
            title: "Live Trax, Vol. 75",
            artist: "Dave Matthews Band",
            year: "2025",
            genre: "Rock",
            artworkURL: URL(string: "https://example.com/v75.jpg"),
            tracks: songTitles.enumerated().map { idx, t in
                AlbumReleaseTrack(trackNumber: idx + 1, title: t, artist: "Dave Matthews Band", duration: durations[idx])
            }
        )
        let rel74 = AlbumRelease(
            id: "rel-v74",
            source: .itunes,
            title: "Live Trax, Vol. 74",
            artist: "Dave Matthews Band",
            year: "2024",
            genre: "Rock",
            artworkURL: URL(string: "https://example.com/v74.jpg"),
            tracks: songTitles.enumerated().map { idx, t in
                AlbumReleaseTrack(trackNumber: idx + 1, title: t, artist: "Dave Matthews Band", duration: durations[idx])
            } + [
                AlbumReleaseTrack(trackNumber: 5, title: "Warehouse", artist: "Dave Matthews Band", duration: 460),
                AlbumReleaseTrack(trackNumber: 6, title: "Grey Street", artist: "Dave Matthews Band", duration: 350)
            ]
        )

        let art75 = makeArtwork(0x75)
        let folderMatch = ReleaseFirstMatcher.matchFolderToReleases(
            tracks: tracks,
            releases: [rel74, rel75],
            folderAlbumHint: "Live Trax, Vol. 75",
            sharedArtworkByReleaseID: ["rel-v75": art75]
        )
        XCTAssertNotNil(folderMatch)
        XCTAssertEqual(folderMatch?.release.id, "rel-v75")
        XCTAssertEqual(folderMatch?.matchedResults.count, 4)
        for res in folderMatch?.matchedResults ?? [] {
            XCTAssertEqual(res.bestCandidate?.metadata.album, "Live Trax, Vol. 75")
            XCTAssertEqual(res.enrichedMetadata?.artwork, art75)
            XCTAssertTrue(res.allCandidates.contains(where: { $0.metadata.album == "Live Trax, Vol. 74" }))
        }
    }

    func testAnniversaryDigitalDeluxeEditionConsensusPreventsStandardCoverDriftAndKeepsAlternatives() async {
        let deluxeAlbum = "Fever (XXV Anniversary Edition Digital Deluxe)"
        let standardAlbum = "Fever"
        let deluxeArt = makeArtwork(0xDD)
        let standardArt = makeArtwork(0x11)
        let deluxeArtURL = "https://example.com/fever-xxv-deluxe.jpg"
        let standardArtURL = "https://example.com/fever-standard.jpg"

        XCTAssertNotEqual(
            MetadataMatcher.albumConsensusKey(deluxeAlbum),
            MetadataMatcher.albumConsensusKey(standardAlbum),
            "Anniversary Digital Deluxe must have a distinct consensus key from Standard edition"
        )

        let folder = "/library/Kylie Minogue - Fever (XXV Anniversary Edition Digital Deluxe) (2026) [FLAC]"
        let titles = ["More More More", "Love at First Sight", "Can't Get You Out of My Head", "Fever", "In Your Eyes"]
        let tracks = titles.enumerated().map { idx, title in
            makeTrack(
                path: "\(folder)/0\(idx + 1) - \(title).flac",
                title: title,
                artist: "Kylie Minogue",
                album: deluxeAlbum,
                duration: 230
            )
        }

        // Scoring check: Deluxe edition must outscore Standard edition when query has edition markers
        let q = FilenameParser.extractQuery(for: tracks[2])
        let delCand = makeCandidate(id: "del-2", title: titles[2], artist: "Kylie Minogue", album: deluxeAlbum, year: "2026", artworkURL: deluxeArtURL, duration: 230, score: 0)
        let stdCand = makeCandidate(id: "std-2", title: titles[2], artist: "Kylie Minogue", album: standardAlbum, year: "2001", artworkURL: standardArtURL, duration: 230, score: 0)
        XCTAssertGreaterThan(
            MetadataMatcher.score(candidate: delCand, query: q, trackDuration: 230),
            MetadataMatcher.score(candidate: stdCand, query: q, trackDuration: 230) + 0.15
        )

        // Album consensus: 3 tracks matched XXV Deluxe, 2 outliers drifted to Standard "Fever" with standard cover
        var initialResults: [TrackLookupResult] = []
        for i in 0..<3 {
            let d = makeCandidate(id: "del-\(i)", title: titles[i], artist: "Kylie Minogue", album: deluxeAlbum, year: "2026", artworkURL: deluxeArtURL, score: 0.95)
            let s = makeCandidate(id: "std-\(i)", title: titles[i], artist: "Kylie Minogue", album: standardAlbum, year: "2001", artworkURL: standardArtURL, score: 0.85)
            var enr = d.metadata
            enr.artwork = deluxeArt
            initialResults.append(TrackLookupResult(trackID: tracks[i].id, bestCandidate: d, allCandidates: [d, s], enrichedMetadata: enr, errorMessage: nil))
        }
        for i in 3..<5 {
            let s = makeCandidate(id: "std-\(i)", title: titles[i], artist: "Kylie Minogue", album: standardAlbum, year: "2001", artworkURL: standardArtURL, score: 0.92)
            let d = makeCandidate(id: "del-\(i)", title: titles[i], artist: "Kylie Minogue", album: deluxeAlbum, year: "2026", artworkURL: deluxeArtURL, score: 0.88)
            var enr = s.metadata
            enr.artwork = standardArt
            initialResults.append(TrackLookupResult(trackID: tracks[i].id, bestCandidate: s, allCandidates: [s, d], enrichedMetadata: enr, errorMessage: nil))
        }

        let reconciled = await BatchAutoTagger.applyAlbumConsensus(
            tracks: tracks,
            results: initialResults,
            options: AutoTagOptions(),
            allowNetworkEnrichment: false
        )

        for (idx, res) in reconciled.enumerated() {
            XCTAssertEqual(res.bestCandidate?.metadata.album, deluxeAlbum, "Track \(idx + 1) must align to XXV Deluxe edition")
            XCTAssertEqual(res.enrichedMetadata?.artwork, deluxeArt, "Track \(idx + 1) must share unified Deluxe cover")
            XCTAssertTrue(
                res.allCandidates.contains(where: { $0.metadata.album == standardAlbum }),
                "Track \(idx + 1) must keep Standard edition as 1-click alternative"
            )
        }
    }
}
