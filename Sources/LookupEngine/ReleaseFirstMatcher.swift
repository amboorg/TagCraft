import Foundation

public struct FolderReleaseMatch: Sendable {
    public let release: AlbumRelease
    public let matchedResults: [TrackLookupResult]
    public let unmatchedTrackIDs: Set<UUID>
    public let coverage: Double
}

public enum ReleaseFirstMatcher {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 14
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: config)
    }()

    /// Searches enabled providers for full album releases matching folder hints, track count `N`, and multi-disc layout
    public static func fetchReleasesForFolder(
        artistHint: String,
        albumHint: String,
        trackCount: Int,
        options: AutoTagOptions,
        discCount: Int = 1,
        perDiscTrackCounts: [Int: Int] = [:]
    ) async -> [AlbumRelease] {
        let queryText = [artistHint, albumHint]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !queryText.isEmpty else { return [] }

        async let itunesReleases: [AlbumRelease] = options.useITunes
            ? fetchITunesReleases(term: queryText, trackCount: trackCount, bypassCache: options.bypassCache)
            : []
        async let deezerReleases: [AlbumRelease] = options.useDeezer
            ? fetchDeezerReleases(term: queryText, trackCount: trackCount, bypassCache: options.bypassCache)
            : []
        async let discogsReleases: [AlbumRelease] = (options.useDiscogs && !options.discogsToken.isEmpty)
            ? DiscogsProvider.searchReleases(artist: artistHint, album: albumHint, token: options.discogsToken, maxDetails: 2, bypassCache: options.bypassCache)
            : []
        async let mbReleases: [AlbumRelease] = options.useMusicBrainzFallback
            ? fetchMusicBrainzReleases(
                artist: artistHint,
                album: albumHint,
                trackCount: trackCount,
                discCount: discCount,
                perDiscTrackCounts: perDiscTrackCounts,
                bypassCache: options.bypassCache
            )
            : []

        let combined = await (itunesReleases + deezerReleases + discogsReleases + mbReleases)
        return combined.filter { !$0.tracks.isEmpty }
    }

    /// Pure offline matcher: aligns local tracks in an album folder to candidate releases by
    /// track number, normalized title, and duration (±5s). Succeeds when >= 60% of folder tracks match.
    /// Keeps alternative release candidates in each track's `allCandidates` for 1-click switching.
    public static func matchFolderToReleases(
        tracks: [AudioTrack],
        releases: [AlbumRelease],
        folderAlbumHint: String = "",
        sharedArtworkByReleaseID: [String: ArtworkData] = [:]
    ) -> FolderReleaseMatch? {
        guard tracks.count >= 2, !releases.isEmpty else { return nil }

        let queries = tracks.map { FilenameParser.extractQuery(for: $0) }
        var localDiscCounts: [Int: Int] = [:]
        var hasExplicitMultiDisc = false
        for q in queries {
            if let d = Int(q.discNumberHint), d > 0 {
                localDiscCounts[d, default: 0] += 1
                if d > 1 { hasExplicitMultiDisc = true }
            }
        }
        let localDiscCount = (localDiscCounts.keys.count > 1 || hasExplicitMultiDisc) ? max(localDiscCounts.keys.count, 2) : 1

        struct ReleaseEvaluation {
            let release: AlbumRelease
            let assignments: [Int: (releaseTrack: AlbumReleaseTrack, score: Double)]
            let coverage: Double
            let overallScore: Double
        }

        var evaluations: [ReleaseEvaluation] = []

        for release in releases where !release.tracks.isEmpty {
            var releaseDiscCounts: [Int: Int] = [:]
            for rt in release.tracks {
                releaseDiscCounts[max(1, rt.discNumber), default: 0] += 1
            }
            let releaseDiscCount = max(1, releaseDiscCounts.keys.count)
            let isMultiDiscContext = localDiscCount > 1 || releaseDiscCount > 1

            // Compute all (localIdx, relIdx, pairScore) candidates
            var pairs: [(localIdx: Int, relIdx: Int, score: Double)] = []
            for (localIdx, track) in tracks.enumerated() {
                let q = queries[localIdx]
                let localTrackNum = Int(q.trackNumberHint)
                let localDiscNum = Int(q.discNumberHint)
                let localDur = track.properties.duration

                for (relIdx, relTrack) in release.tracks.enumerated() {
                    let s = pairMatchScore(
                        localTitle: q.title,
                        localTrackNum: localTrackNum,
                        localDiscNum: localDiscNum,
                        isMultiDiscContext: isMultiDiscContext,
                        localDuration: localDur,
                        releaseTrack: relTrack,
                        trackCountMatches: release.tracks.count == tracks.count
                    )
                    if s >= 0.58 {
                        pairs.append((localIdx, relIdx, s))
                    }
                }
            }

            // Greedy 1-to-1 optimal assignment
            pairs.sort { $0.score > $1.score }
            var usedLocal = Set<Int>()
            var usedRel = Set<Int>()
            var assignments: [Int: (AlbumReleaseTrack, Double)] = [:]

            for p in pairs {
                if usedLocal.contains(p.localIdx) || usedRel.contains(p.relIdx) { continue }
                usedLocal.insert(p.localIdx)
                usedRel.insert(p.relIdx)
                assignments[p.localIdx] = (release.tracks[p.relIdx], p.score)
            }

            let matchedCount = assignments.count
            let coverage = Double(matchedCount) / Double(tracks.count)
            // Require >= 60% of folder tracks matched (integer check: matched * 5 >= total * 3)
            guard matchedCount >= 2 && matchedCount * 5 >= tracks.count * 3 else { continue }

            let avgPairScore = assignments.values.map(\.1).reduce(0, +) / Double(matchedCount)
            let albumSim: Double = {
                if !folderAlbumHint.isEmpty {
                    return MetadataMatcher.stringSimilarity(folderAlbumHint, release.title)
                }
                return 0.75
            }()
            let countDiff = abs(release.tracks.count - tracks.count)
            let countScore = max(0.0, 1.0 - Double(countDiff) / Double(max(tracks.count, 1)))
            let versionAdj = MetadataMatcher.albumVersionAdjustment(
                queryAlbum: folderAlbumHint,
                candidateAlbum: release.title
            )

            var overall = coverage * 0.42 + avgPairScore * 0.31 + albumSim * 0.12 + countScore * 0.15
            if release.tracks.count == tracks.count { overall += 0.05 }
            if localDiscCount > 1 {
                if releaseDiscCount == localDiscCount {
                    overall += 0.08
                    if releaseDiscCounts == localDiscCounts {
                        overall += 0.06
                    }
                } else if releaseDiscCount == 1 {
                    overall -= 0.12
                }
            }
            overall += versionAdj
            if release.artworkURL != nil { overall += 0.02 }
            if !release.label.isEmpty { overall += 0.01 }
            if release.isCompilation { overall -= 0.06 }

            evaluations.append(
                ReleaseEvaluation(
                    release: release,
                    assignments: assignments,
                    coverage: coverage,
                    overallScore: overall
                )
            )
        }

        evaluations.sort { $0.overallScore > $1.overallScore }
        guard let winner = evaluations.first else { return nil }

        // Build TrackLookupResult for each matched track, preserving alternative releases as candidates
        let winnerArt = sharedArtworkByReleaseID[winner.release.id]
        var results: [TrackLookupResult] = []
        var unmatchedIDs = Set<UUID>()

        for (localIdx, track) in tracks.enumerated() {
            guard let match = winner.assignments[localIdx] else {
                unmatchedIDs.insert(track.id)
                continue
            }

            let primaryCand = makeCandidate(from: winner.release, track: match.releaseTrack, score: match.score)
            var allCands = [primaryCand]

            // Add alternative release candidates so user can switch releases in 1 click
            for altEval in evaluations.dropFirst().prefix(5) {
                if let altMatch = altEval.assignments[localIdx] {
                    let altCand = makeCandidate(from: altEval.release, track: altMatch.releaseTrack, score: altMatch.score)
                    allCands.append(altCand)
                }
            }

            var enriched = primaryCand.metadata
            if let winnerArt {
                enriched.artwork = winnerArt
            }

            results.append(
                TrackLookupResult(
                    trackID: track.id,
                    bestCandidate: primaryCand,
                    allCandidates: allCands,
                    enrichedMetadata: enriched,
                    errorMessage: nil
                )
            )
        }

        return FolderReleaseMatch(
            release: winner.release,
            matchedResults: results,
            unmatchedTrackIDs: unmatchedIDs,
            coverage: winner.coverage
        )
    }

    private static func pairMatchScore(
        localTitle: String,
        localTrackNum: Int?,
        localDiscNum: Int?,
        isMultiDiscContext: Bool,
        localDuration: TimeInterval,
        releaseTrack: AlbumReleaseTrack,
        trackCountMatches: Bool
    ) -> Double {
        let titleSim = MetadataMatcher.stringSimilarity(localTitle, releaseTrack.title)
        var score = titleSim * 0.56

        let trackNumMatches = (localTrackNum != nil && localTrackNum == releaseTrack.trackNumber)
        if let localNum = localTrackNum {
            if localNum == releaseTrack.trackNumber {
                score += 0.24
            } else {
                score -= 0.08
            }
        } else {
            score += 0.06
        }

        let discMismatches: Bool
        if isMultiDiscContext, let localDisc = localDiscNum {
            if localDisc == releaseTrack.discNumber {
                score += 0.14
                discMismatches = false
            } else {
                score -= 0.28
                discMismatches = true
            }
        } else {
            discMismatches = false
        }

        var durationMatchesTightly = false
        if localDuration > 10, let relDur = releaseTrack.duration, relDur > 10 {
            let diff = abs(localDuration - relDur)
            if diff <= 2.5 {
                score += 0.22
                durationMatchesTightly = true
            } else if diff <= 5.0 {
                score += 0.18
                durationMatchesTightly = true
            } else if diff <= 12.0 {
                score += 0.07
            } else if diff > 25.0 {
                score -= 0.25
            }
        } else {
            score += 0.06
        }

        // Messy/garbled filename rescue: matching track number + duration within ±5s (never override disc mismatch)
        if !discMismatches {
            if trackNumMatches && durationMatchesTightly {
                score = max(score, 0.80)
            } else if trackNumMatches && trackCountMatches && releaseTrack.duration == nil && score < 0.62 {
                // If release has no durations but track count matches 1:1 and track number aligns
                if titleSim >= 0.35 {
                    score = max(score, 0.68)
                }
            }
        }

        return min(max(score, 0.0), 1.0)
    }

    private static func makeCandidate(
        from release: AlbumRelease,
        track: AlbumReleaseTrack,
        score: Double
    ) -> SearchCandidate {
        let discNumbers = Set(release.tracks.map { max(1, $0.discNumber) })
        let discTotal = max(1, discNumbers.count)
        let perDiscTotal = release.tracks.filter { max(1, $0.discNumber) == max(1, track.discNumber) }.count

        var meta = AudioMetadata()
        meta.title = track.title
        meta.artist = track.artist.isEmpty ? release.artist : track.artist
        meta.album = release.title
        meta.albumArtist = release.artist
        meta.year = release.year
        meta.genre = release.genre
        meta.label = release.label
        meta.catalogNumber = release.catalogNumber
        meta.trackNumber = "\(track.trackNumber)"
        if perDiscTotal > 0 {
            meta.trackTotal = "\(perDiscTotal)"
        } else if !release.tracks.isEmpty {
            meta.trackTotal = "\(release.tracks.count)"
        }
        if discTotal > 1 {
            meta.discNumber = "\(max(1, track.discNumber))"
            meta.discTotal = "\(discTotal)"
        } else if track.discNumber > 1 {
            meta.discNumber = "\(track.discNumber)"
        }

        return SearchCandidate(
            id: "\(release.id)-t\(track.discNumber)-\(track.trackNumber)",
            source: release.source,
            metadata: meta,
            artworkURL: release.artworkURL,
            thumbnailURL: release.thumbnailURL,
            duration: track.duration,
            score: score,
            releaseID: release.id,
            isCompilation: release.isCompilation
        )
    }

    // MARK: - Provider Album Fetchers

    private static func fetchITunesReleases(term: String, trackCount: Int, bypassCache: Bool = false) async -> [AlbumRelease] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: "6")
        ]
        guard let url = comps?.url else { return [] }

        let searchKey = LookupCache.makeKey(provider: "itunes", kind: "album-search", parts: [term])
        let data: Data
        if !bypassCache, let cached = await LookupCache.shared.get(key: searchKey) {
            data = cached
        } else if let (fetched, _) = try? await session.data(from: url) {
            await LookupCache.shared.set(key: searchKey, payload: fetched)
            data = fetched
        } else {
            return []
        }
        guard let resp = try? JSONDecoder().decode(ITunesAlbumSearchDTO.self, from: data) else { return [] }

        let sorted = resp.results
            .filter { $0.collectionId != nil }
            .sorted { lhs, rhs in
                let dl = abs((lhs.trackCount ?? trackCount) - trackCount)
                let dr = abs((rhs.trackCount ?? trackCount) - trackCount)
                return dl < dr
            }

        var releases: [AlbumRelease] = []
        for item in sorted.prefix(2) {
            guard let colID = item.collectionId,
                  let lookupURL = URL(string: "https://itunes.apple.com/lookup?id=\(colID)&entity=song")
            else { continue }

            let lookupKey = LookupCache.makeKey(provider: "itunes", kind: "album-lookup", parts: ["\(colID)"])
            let lData: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: lookupKey) {
                lData = cached
            } else if let (fetched, _) = try? await session.data(from: lookupURL) {
                await LookupCache.shared.set(key: lookupKey, payload: fetched)
                lData = fetched
            } else {
                continue
            }
            guard let lResp = try? JSONDecoder().decode(ITunesLookupDTO.self, from: lData) else { continue }

            let songs = lResp.results.filter { $0.wrapperType == "track" && ($0.trackName?.isEmpty == false) }
            guard !songs.isEmpty else { continue }

            let tracks = songs.enumerated().map { idx, s in
                AlbumReleaseTrack(
                    trackNumber: s.trackNumber ?? (idx + 1),
                    discNumber: s.discNumber ?? 1,
                    title: s.trackName ?? "",
                    artist: s.artistName ?? item.artistName ?? "",
                    duration: s.trackTimeMillis.map { Double($0) / 1000.0 }
                )
            }

            let hdURL = item.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) }
            let thumbURL = item.artworkUrl100.flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "300x300bb")) }
            let year = item.releaseDate.map { ID3Codec.extractYear($0) } ?? ""
            let isComp = (item.collectionName?.lowercased().contains("various") ?? false)
                || (item.artistName?.lowercased().contains("various") ?? false)

            releases.append(
                AlbumRelease(
                    id: "itunes-alb-\(colID)",
                    source: .itunes,
                    title: item.collectionName ?? "",
                    artist: item.artistName ?? "",
                    year: year,
                    genre: item.primaryGenreName ?? "",
                    label: "",
                    catalogNumber: "",
                    artworkURL: hdURL,
                    thumbnailURL: thumbURL,
                    tracks: tracks,
                    isCompilation: isComp
                )
            )
        }
        return releases
    }

    private static func fetchDeezerReleases(term: String, trackCount: Int, bypassCache: Bool = false) async -> [AlbumRelease] {
        var comps = URLComponents(string: "https://api.deezer.com/search/album")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "limit", value: "6")
        ]
        guard let url = comps?.url else { return [] }

        let searchKey = LookupCache.makeKey(provider: "deezer", kind: "album-search", parts: [term])
        let data: Data
        if !bypassCache, let cached = await LookupCache.shared.get(key: searchKey) {
            data = cached
        } else if let (fetched, _) = try? await session.data(from: url) {
            await LookupCache.shared.set(key: searchKey, payload: fetched)
            data = fetched
        } else {
            return []
        }
        guard let resp = try? JSONDecoder().decode(DeezerAlbumListDTO.self, from: data) else { return [] }

        let sorted = resp.data.sorted { lhs, rhs in
            let dl = abs((lhs.nb_tracks ?? trackCount) - trackCount)
            let dr = abs((rhs.nb_tracks ?? trackCount) - trackCount)
            return dl < dr
        }

        var releases: [AlbumRelease] = []
        for item in sorted.prefix(2) {
            guard let detailURL = URL(string: "https://api.deezer.com/album/\(item.id)") else { continue }
            let detailKey = LookupCache.makeKey(provider: "deezer", kind: "album-detail", parts: ["\(item.id)"])
            let dData: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: detailKey) {
                dData = cached
            } else if let (fetched, _) = try? await session.data(from: detailURL) {
                await LookupCache.shared.set(key: detailKey, payload: fetched)
                dData = fetched
            } else {
                continue
            }
            guard let detail = try? JSONDecoder().decode(DeezerFullAlbumDTO.self, from: dData) else { continue }

            let rawTracks = detail.tracks?.data ?? []
            guard !rawTracks.isEmpty else { continue }

            let tracks = rawTracks.enumerated().map { idx, t in
                AlbumReleaseTrack(
                    trackNumber: t.track_position ?? (idx + 1),
                    discNumber: t.disk_number ?? 1,
                    title: t.title,
                    artist: t.artist?.name ?? detail.artist?.name ?? "",
                    duration: t.duration.map { Double($0) }
                )
            }

            let hdURL = (detail.cover_xl ?? detail.cover_big ?? detail.cover_medium).flatMap(URL.init(string:))
            let thumbURL = (detail.cover_medium ?? detail.cover_big).flatMap(URL.init(string:))
            let year = detail.release_date.map { ID3Codec.extractYear($0) } ?? ""
            let genre = detail.genres?.data.first?.name ?? ""
            let isComp = detail.title.lowercased().contains("various")
                || (detail.artist?.name.lowercased().contains("various") ?? false)

            releases.append(
                AlbumRelease(
                    id: "deezer-alb-\(detail.id)",
                    source: .deezer,
                    title: detail.title,
                    artist: detail.artist?.name ?? "",
                    year: year,
                    genre: genre,
                    label: detail.label ?? "",
                    catalogNumber: "",
                    artworkURL: hdURL,
                    thumbnailURL: thumbURL,
                    tracks: tracks,
                    isCompilation: isComp
                )
            )
        }
        return releases
    }

    private static func fetchMusicBrainzReleases(
        artist: String,
        album: String,
        trackCount: Int,
        discCount: Int = 1,
        perDiscTrackCounts: [Int: Int] = [:],
        bypassCache: Bool = false
    ) async -> [AlbumRelease] {
        guard !album.isEmpty else { return [] }

        let escAlbum = album.replacingOccurrences(of: "\"", with: "")
        var parts = ["release:\"\(escAlbum)\""]
        if !artist.isEmpty {
            let escArtist = artist.replacingOccurrences(of: "\"", with: "")
            parts.append("artist:\"\(escArtist)\"")
        }
        if trackCount > 0 && discCount <= 1 {
            parts.append("tracks:\(trackCount)")
        }
        let lucene = parts.joined(separator: " AND ")

        let searchKey = LookupCache.makeKey(provider: "musicbrainz", kind: "release-search", parts: [lucene])
        let data: Data
        if !bypassCache, let cached = await LookupCache.shared.get(key: searchKey) {
            data = cached
        } else {
            do { try await MusicBrainzRateLimiter.shared.waitTurn() } catch { return [] }
            var comps = URLComponents(string: "https://musicbrainz.org/ws/2/release/")
            comps?.queryItems = [
                URLQueryItem(name: "query", value: lucene),
                URLQueryItem(name: "fmt", value: "json"),
                URLQueryItem(name: "limit", value: "6")
            ]
            guard let url = comps?.url else { return [] }
            var req = URLRequest(url: url)
            req.setValue("TagCraft/1.2.0 (+https://github.com/amboorg/TagCraft)", forHTTPHeaderField: "User-Agent")
            guard let (fetched, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode)
            else { return [] }
            await LookupCache.shared.set(key: searchKey, payload: fetched)
            data = fetched
        }

        guard let searchResp = try? JSONDecoder().decode(MBReleaseSearchDTO.self, from: data),
              !searchResp.releases.isEmpty
        else { return [] }

        // Rank MusicBrainz release hits by Official status, medium-count, per-disc track-count, and total tracks
        let ranked = searchResp.releases.sorted { lhs, rhs in
            func rankScore(_ item: MBReleaseSearchDTO.Item) -> Int {
                var s = 0
                if item.status == "Official" { s += 20 }
                let mCount = item.media?.count ?? 1
                if discCount > 1 {
                    if mCount == discCount { s += 30 }
                    else { s -= abs(mCount - discCount) * 12 }
                    if let media = item.media, !perDiscTrackCounts.isEmpty {
                        var exactDiscs = 0
                        for (idx, m) in media.enumerated() {
                            let pos = m.position ?? (idx + 1)
                            if let tc = m.trackCount, perDiscTrackCounts[pos] == tc {
                                exactDiscs += 1
                            }
                        }
                        s += exactDiscs * 10
                    }
                }
                if let total = item.trackCount, trackCount > 0 {
                    s -= abs(total - trackCount) * 2
                }
                return s
            }
            return rankScore(lhs) > rankScore(rhs)
        }

        var results: [AlbumRelease] = []
        let maxDetails = discCount > 1 ? 2 : 1
        for candidate in ranked.prefix(maxDetails) {
            guard !Task.isCancelled else { break }
            let detailKey = LookupCache.makeKey(provider: "musicbrainz", kind: "release-detail", parts: [candidate.id])
            let dData: Data
            if !bypassCache, let cached = await LookupCache.shared.get(key: detailKey) {
                dData = cached
            } else {
                do { try await MusicBrainzRateLimiter.shared.waitTurn() } catch { break }
                guard let detailURL = URL(string: "https://musicbrainz.org/ws/2/release/\(candidate.id)?inc=recordings+artist-credits+labels&fmt=json") else {
                    continue
                }
                var dReq = URLRequest(url: detailURL)
                dReq.setValue("TagCraft/1.2.0 (+https://github.com/amboorg/TagCraft)", forHTTPHeaderField: "User-Agent")
                guard let (fetched, dResp) = try? await session.data(for: dReq),
                      let dHttp = dResp as? HTTPURLResponse, (200...299).contains(dHttp.statusCode)
                else { continue }
                await LookupCache.shared.set(key: detailKey, payload: fetched)
                dData = fetched
            }

            guard let detail = try? JSONDecoder().decode(MBReleaseDetailDTO.self, from: dData) else { continue }
            let relArtist = detail.artistCredit?.map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined() ?? ""
            let labelInfo = detail.labelInfo?.first
            let label = labelInfo?.label?.name ?? ""
            let catno = labelInfo?.catalogNumber ?? ""
            let year = detail.date.map { ID3Codec.extractYear($0) } ?? ""
            let caaURL = URL(string: "https://coverartarchive.org/release/\(detail.id)/front-500")

            var tracks: [AlbumReleaseTrack] = []
            for medium in (detail.media ?? []) {
                let discNum = medium.position ?? 1
                for (idx, trk) in (medium.tracks ?? []).enumerated() {
                    let tTitle = trk.title ?? trk.recording?.title ?? ""
                    guard !tTitle.isEmpty else { continue }
                    let tArtist = trk.artistCredit?.map { ($0.name ?? $0.artist?.name ?? "") + ($0.joinphrase ?? "") }.joined() ?? relArtist
                    let dur = (trk.length ?? trk.recording?.length).map { Double($0) / 1000.0 }
                    tracks.append(
                        AlbumReleaseTrack(
                            trackNumber: trk.position ?? (idx + 1),
                            discNumber: discNum,
                            title: tTitle,
                            artist: tArtist,
                            duration: dur
                        )
                    )
                }
            }

            if !tracks.isEmpty {
                results.append(
                    AlbumRelease(
                        id: "mb-rel-\(detail.id)",
                        source: .musicBrainz,
                        title: detail.title,
                        artist: relArtist,
                        year: year,
                        genre: "",
                        label: label,
                        catalogNumber: catno,
                        artworkURL: caaURL,
                        thumbnailURL: caaURL,
                        tracks: tracks,
                        isCompilation: relArtist.lowercased().contains("various")
                    )
                )
            }
        }
        return results
    }
}

// MARK: - Release Fetcher DTOs

private struct ITunesAlbumSearchDTO: Decodable {
    struct Item: Decodable {
        let collectionId: Int?
        let collectionName: String?
        let artistName: String?
        let primaryGenreName: String?
        let releaseDate: String?
        let trackCount: Int?
        let artworkUrl100: String?
    }
    let results: [Item]
}

private struct ITunesLookupDTO: Decodable {
    struct Item: Decodable {
        let wrapperType: String?
        let trackName: String?
        let artistName: String?
        let trackNumber: Int?
        let discNumber: Int?
        let trackTimeMillis: Int?
    }
    let results: [Item]
}

private struct DeezerAlbumListDTO: Decodable {
    struct Item: Decodable {
        let id: Int
        let nb_tracks: Int?
    }
    let data: [Item]
}

private struct DeezerFullAlbumDTO: Decodable {
    struct Artist: Decodable { let name: String }
    struct GenreItem: Decodable { let name: String }
    struct GenresWrap: Decodable { let data: [GenreItem] }
    struct TrackItem: Decodable {
        let title: String
        let duration: Int?
        let track_position: Int?
        let disk_number: Int?
        let artist: Artist?
    }
    struct TracksWrap: Decodable { let data: [TrackItem] }

    let id: Int
    let title: String
    let label: String?
    let release_date: String?
    let cover_medium: String?
    let cover_big: String?
    let cover_xl: String?
    let artist: Artist?
    let genres: GenresWrap?
    let tracks: TracksWrap?
}

private struct MBReleaseSearchDTO: Decodable {
    struct MediumSummary: Decodable {
        let position: Int?
        let trackCount: Int?
        enum CodingKeys: String, CodingKey {
            case position
            case trackCount = "track-count"
        }
    }
    struct Item: Decodable {
        let id: String
        let status: String?
        let trackCount: Int?
        let media: [MediumSummary]?
        enum CodingKeys: String, CodingKey {
            case id, status, media
            case trackCount = "track-count"
        }
    }
    let releases: [Item]
}

private struct MBReleaseDetailDTO: Decodable {
    struct ArtistCredit: Decodable {
        struct Artist: Decodable { let name: String }
        let name: String?
        let joinphrase: String?
        let artist: Artist?
    }
    struct LabelInfo: Decodable {
        struct Label: Decodable { let name: String }
        let catalogNumber: String?
        let label: Label?
        enum CodingKeys: String, CodingKey {
            case catalogNumber = "catalog-number"
            case label
        }
    }
    struct Recording: Decodable {
        let title: String?
        let length: Int?
    }
    struct Track: Decodable {
        let position: Int?
        let title: String?
        let length: Int?
        let recording: Recording?
        let artistCredit: [ArtistCredit]?
        enum CodingKeys: String, CodingKey {
            case position, title, length, recording
            case artistCredit = "artist-credit"
        }
    }
    struct Media: Decodable {
        let position: Int?
        let tracks: [Track]?
    }

    let id: String
    let title: String
    let date: String?
    let artistCredit: [ArtistCredit]?
    let labelInfo: [LabelInfo]?
    let media: [Media]?

    enum CodingKeys: String, CodingKey {
        case id, title, date, media
        case artistCredit = "artist-credit"
        case labelInfo = "label-info"
    }
}
