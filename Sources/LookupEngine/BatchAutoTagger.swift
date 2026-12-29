import Foundation

public struct AutoTagOptions: Equatable, Sendable {
    public var overwriteExistingTags: Bool = true
    public var fetchArtwork: Bool = true
    public var useITunes: Bool = true
    public var useDeezer: Bool = true
    public var useMusicBrainzFallback: Bool = true
    public var minimumConfidence: Double = 0.48
    public var maxConcurrency: Int = 10

    public init() {}
}

public struct TrackLookupResult: Sendable {
    public let trackID: UUID
    public let bestCandidate: SearchCandidate?
    public let allCandidates: [SearchCandidate]
    public let enrichedMetadata: AudioMetadata?
    public let errorMessage: String?
}

public enum BatchAutoTagger {
    /// Looks up a single track across configured providers, downloads HD cover art, and enriches metadata
    public static func lookupSingle(
        track: AudioTrack,
        options: AutoTagOptions,
        customQuery: String? = nil
    ) async -> TrackLookupResult {
        var query = FilenameParser.extractQuery(for: track)
        if let custom = customQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            if let split = FilenameParser.splitArtistTitle(custom) {
                query.artist = split.artist
                query.title = split.title
            } else {
                query.artist = ""
                query.title = custom
            }
        }

        guard !query.searchQuery.isEmpty else {
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: String(localized: "Not enough data to search", comment: "Error when track has no tags or parseable filename")
            )
        }

        let finalQuery = query

        // Fast parallel query: iTunes + Deezer simultaneously
        async let itunesResults: [SearchCandidate] = options.useITunes
            ? OnlineProviders.searchITunes(query: finalQuery, trackDuration: track.properties.duration, limit: 10)
            : []
        async let deezerResults: [SearchCandidate] = options.useDeezer
            ? OnlineProviders.searchDeezer(query: finalQuery, trackDuration: track.properties.duration, limit: 10)
            : []

        var all = await (itunesResults + deezerResults)

        // Sort by score descending
        all.sort { $0.score > $1.score }

        // MusicBrainz fallback if no high-confidence hit yet
        let topScore = all.first?.score ?? 0
        if options.useMusicBrainzFallback && topScore < 0.72 && !Task.isCancelled {
            let mbResults = await OnlineProviders.searchMusicBrainz(query: finalQuery, trackDuration: track.properties.duration, limit: 6)
            all.append(contentsOf: mbResults)
            all.sort { $0.score > $1.score }
        }

        // Deduplicate very similar candidates (same normalized title + artist + album)
        let deduped = deduplicateCandidates(all)
        let topCandidates = Array(deduped.prefix(8))

        guard let best = topCandidates.first, best.score >= options.minimumConfidence else {
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: topCandidates,
                enrichedMetadata: nil,
                errorMessage: nil
            )
        }

        let enriched = await buildEnrichedMetadata(for: best, allCandidates: topCandidates, fetchArtwork: options.fetchArtwork)

        return TrackLookupResult(
            trackID: track.id,
            bestCandidate: best,
            allCandidates: topCandidates,
            enrichedMetadata: enriched,
            errorMessage: nil
        )
    }

    /// Enriches a selected candidate with full artwork & cross-provider fields (e.g. BPM/Year/Genre)
    public static func buildEnrichedMetadata(
        for candidate: SearchCandidate,
        allCandidates: [SearchCandidate],
        fetchArtwork: Bool
    ) async -> AudioMetadata {
        var meta = candidate.metadata

        // Cross-enrich missing fields from other high-scoring candidates of the same song
        for alt in allCandidates where alt.id != candidate.id && alt.score >= candidate.score - 0.12 {
            if meta.year.isEmpty && !alt.metadata.year.isEmpty { meta.year = alt.metadata.year }
            if meta.genre.isEmpty && !alt.metadata.genre.isEmpty { meta.genre = alt.metadata.genre }
            if meta.bpm.isEmpty && !alt.metadata.bpm.isEmpty { meta.bpm = alt.metadata.bpm }
            if meta.isrc.isEmpty && !alt.metadata.isrc.isEmpty { meta.isrc = alt.metadata.isrc }
            if meta.trackNumber.isEmpty && !alt.metadata.trackNumber.isEmpty { meta.trackNumber = alt.metadata.trackNumber }
            if meta.trackTotal.isEmpty && !alt.metadata.trackTotal.isEmpty { meta.trackTotal = alt.metadata.trackTotal }
            if meta.albumArtist.isEmpty && !alt.metadata.albumArtist.isEmpty { meta.albumArtist = alt.metadata.albumArtist }
        }

        // If winner is Deezer and still missing year/genre/bpm, fetch Deezer detail
        if candidate.source == .deezer && (meta.year.isEmpty || meta.genre.isEmpty || meta.bpm.isEmpty) {
            let detail = await OnlineProviders.enrichDeezerTrack(trackID: candidate.id, albumID: candidate.releaseID)
            if meta.year.isEmpty, let y = detail.year { meta.year = y }
            if meta.genre.isEmpty, let g = detail.genre { meta.genre = g }
            if meta.trackTotal.isEmpty, let t = detail.trackTotal { meta.trackTotal = t }
            if meta.bpm.isEmpty, let b = detail.bpm { meta.bpm = b }
            if meta.trackNumber.isEmpty, let p = detail.trackPos { meta.trackNumber = p }
        }

        if fetchArtwork {
            let artworkURLs = ([candidate.artworkURL] + allCandidates.map(\.artworkURL)).compactMap { $0 }
            for artURL in artworkURLs {
                if let art = await ArtworkImageCache.shared.fetchArtwork(from: artURL) {
                    meta.artwork = art
                    break
                }
            }
        }

        return meta
    }

    /// Runs high-speed parallel auto-tagging across 100+ tracks with bounded concurrency,
    /// followed by album-level consensus post-processing grouped by parent directory.
    public static func lookupBatch(
        tracks: [AudioTrack],
        options: AutoTagOptions,
        onTrackStart: @escaping @Sendable (UUID) async -> Void,
        onTrackComplete: @escaping @Sendable (TrackLookupResult) async -> Void,
        onConsensusUpdate: (@Sendable (TrackLookupResult) async -> Void)? = nil
    ) async {
        guard !tracks.isEmpty else { return }
        let concurrency = max(1, min(options.maxConcurrency, 16))
        var collectedResults: [TrackLookupResult] = []
        collectedResults.reserveCapacity(tracks.count)

        await withTaskGroup(of: TrackLookupResult?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < tracks.count, !Task.isCancelled else { return }
                let track = tracks[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    await onTrackStart(track.id)
                    let result = await lookupSingle(track: track, options: options)
                    guard !Task.isCancelled else { return nil }
                    await onTrackComplete(result)
                    return result
                }
            }

            for _ in 0..<min(concurrency, tracks.count) {
                enqueueNext()
            }

            while let maybeResult = await group.next() {
                if let res = maybeResult {
                    collectedResults.append(res)
                }
                enqueueNext()
            }
        }

        guard !Task.isCancelled, collectedResults.count >= 2 else { return }

        let beforeByID = Dictionary(uniqueKeysWithValues: collectedResults.map { ($0.trackID, $0) })
        let reconciled = await applyAlbumConsensus(
            tracks: tracks,
            results: collectedResults,
            options: options
        )

        guard !Task.isCancelled else { return }
        for updated in reconciled {
            guard let original = beforeByID[updated.trackID] else { continue }
            let changed = updated.bestCandidate?.id != original.bestCandidate?.id
                || updated.allCandidates.map(\.id) != original.allCandidates.map(\.id)
                || updated.enrichedMetadata != original.enrichedMetadata
            if changed {
                await onConsensusUpdate?(updated)
            }
        }
    }

    /// Post-processes batch lookup results grouped by parent directory so tracks from the same album folder
    /// converge on the dominant album release and share the same cover art, while preserving all alternative candidates.
    public static func applyAlbumConsensus(
        tracks: [AudioTrack],
        results: [TrackLookupResult],
        options: AutoTagOptions,
        allowNetworkEnrichment: Bool = true
    ) async -> [TrackLookupResult] {
        guard results.count >= 2 else { return results }

        let trackByID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var updatedResults = results
        var indexByTrackID: [UUID: Int] = [:]
        indexByTrackID.reserveCapacity(results.count)
        for (idx, res) in results.enumerated() {
            indexByTrackID[res.trackID] = idx
        }

        // Group track IDs by parent directory
        var groupsByDir: [String: [UUID]] = [:]
        for res in results {
            guard let track = trackByID[res.trackID] else { continue }
            let dirPath = track.url.deletingLastPathComponent().standardizedFileURL.path
            groupsByDir[dirPath, default: []].append(res.trackID)
        }

        let minAcceptableScore = max(0.30, options.minimumConfidence - 0.15)

        for (dirPath, groupTrackIDs) in groupsByDir {
            guard groupTrackIDs.count >= 2 else { continue }

            let folderAlbumHint = FilenameParser.extractFolderAlbumHint(forDirectory: URL(fileURLWithPath: dirPath))

            struct AlbumStats {
                var winCount: Int = 0
                var nonCompilationWins: Int = 0
                var scoreSum: Double = 0
                var folderCandidateTrackCount: Int = 0
                var displayCounts: [String: (count: Int, maxScore: Double)] = [:]
            }

            var statsByNorm: [String: AlbumStats] = [:]

            for trackID in groupTrackIDs {
                guard let idx = indexByTrackID[trackID] else { continue }
                let res = updatedResults[idx]

                if let best = res.bestCandidate {
                    let norm = MetadataMatcher.normalize(best.metadata.album)
                    if !norm.isEmpty {
                        var st = statsByNorm[norm] ?? AlbumStats()
                        st.winCount += 1
                        if !best.isCompilation { st.nonCompilationWins += 1 }
                        st.scoreSum += best.score
                        let prev = st.displayCounts[best.metadata.album] ?? (0, 0)
                        st.displayCounts[best.metadata.album] = (prev.count + 1, max(prev.maxScore, best.score))
                        statsByNorm[norm] = st
                    }
                }

                // Track how many files in the folder have a valid candidate matching the folder album hint
                if !folderAlbumHint.isEmpty {
                    var matchedNormsForTrack = Set<String>()
                    for cand in res.allCandidates where cand.score >= minAcceptableScore {
                        let norm = MetadataMatcher.normalize(cand.metadata.album)
                        guard !norm.isEmpty else { continue }
                        if MetadataMatcher.stringSimilarity(cand.metadata.album, folderAlbumHint) >= 0.78 {
                            if matchedNormsForTrack.insert(norm).inserted {
                                var st = statsByNorm[norm] ?? AlbumStats()
                                st.folderCandidateTrackCount += 1
                                let prev = st.displayCounts[cand.metadata.album] ?? (0, 0)
                                st.displayCounts[cand.metadata.album] = (prev.count + 1, max(prev.maxScore, cand.score))
                                statsByNorm[norm] = st
                            }
                        }
                    }
                }
            }

            guard !statsByNorm.isEmpty else { continue }

            let rankedWinners = statsByNorm
                .filter { $0.value.winCount > 0 }
                .sorted { lhs, rhs in
                    if lhs.value.winCount != rhs.value.winCount { return lhs.value.winCount > rhs.value.winCount }
                    if lhs.value.nonCompilationWins != rhs.value.nonCompilationWins { return lhs.value.nonCompilationWins > rhs.value.nonCompilationWins }
                    return lhs.value.scoreSum > rhs.value.scoreSum
                }

            var consensusNorm: String? = nil

            // 1. Check folder-name matching album (at least 2 tracks in folder have it as a viable candidate)
            if !folderAlbumHint.isEmpty {
                let folderMatches = statsByNorm
                    .filter { $0.value.folderCandidateTrackCount >= 2 }
                    .sorted { lhs, rhs in
                        if lhs.value.winCount != rhs.value.winCount { return lhs.value.winCount > rhs.value.winCount }
                        if lhs.value.folderCandidateTrackCount != rhs.value.folderCandidateTrackCount {
                            return lhs.value.folderCandidateTrackCount > rhs.value.folderCandidateTrackCount
                        }
                        return lhs.value.scoreSum > rhs.value.scoreSum
                    }

                if let topFolderMatch = folderMatches.first {
                    let topOtherWinCount = rankedWinners.first(where: { $0.key != topFolderMatch.key })?.value.winCount ?? 0
                    // Allow folder match if it won at least 1 track OR no other album holds a strict majority (>50%)
                    if topFolderMatch.value.winCount >= 1 || topOtherWinCount * 2 <= groupTrackIDs.count {
                        consensusNorm = topFolderMatch.key
                    }
                }
            }

            // 2. Otherwise require plurality winner: >= 2 tracks AND >= 40% of folder AND strict plurality
            if consensusNorm == nil, let top = rankedWinners.first {
                let meetsMinTracks = top.value.winCount >= 2
                let meetsRatio = top.value.winCount * 5 >= groupTrackIDs.count * 2
                let secondWins = rankedWinners.count > 1 ? rankedWinners[1].value.winCount : 0
                let isStrictPlurality = top.value.winCount > secondWins
                if meetsMinTracks && meetsRatio && isStrictPlurality {
                    consensusNorm = top.key
                }
            }

            guard let chosenNorm = consensusNorm else { continue }

            let chosenStats = statsByNorm[chosenNorm]
            let consensusDisplayAlbum: String = chosenStats?.displayCounts.max { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
                return lhs.value.maxScore < rhs.value.maxScore
            }?.key ?? ""

            // Gather consensus artwork, artworkURL, year, and albumArtist from tracks matching the consensus album
            var artworkVotes: [String: (artwork: ArtworkData, count: Int, maxScore: Double)] = [:]
            var artworkURLVotes: [URL: (count: Int, maxScore: Double)] = [:]
            var yearVotes: [String: Int] = [:]
            var albumArtistVotes: [String: Int] = [:]

            func isAlbumMatch(_ album: String) -> Bool {
                let norm = MetadataMatcher.normalize(album)
                if !norm.isEmpty && norm == chosenNorm { return true }
                if !album.isEmpty && !consensusDisplayAlbum.isEmpty && MetadataMatcher.stringSimilarity(album, consensusDisplayAlbum) >= 0.85 {
                    return true
                }
                return false
            }

            for trackID in groupTrackIDs {
                guard let idx = indexByTrackID[trackID] else { continue }
                let res = updatedResults[idx]
                if let best = res.bestCandidate, isAlbumMatch(best.metadata.album) {
                    if let art = res.enrichedMetadata?.artwork {
                        let prev = artworkVotes[art.contentHash]
                        artworkVotes[art.contentHash] = (art, (prev?.count ?? 0) + 1, max(prev?.maxScore ?? 0, best.score))
                    }
                    if let artURL = best.artworkURL {
                        let prev = artworkURLVotes[artURL] ?? (0, 0)
                        artworkURLVotes[artURL] = (prev.count + 1, max(prev.maxScore, best.score))
                    }
                    let y = res.enrichedMetadata?.year.isEmpty == false ? res.enrichedMetadata!.year : best.metadata.year
                    if !y.isEmpty { yearVotes[y, default: 0] += 1 }
                    let aa = res.enrichedMetadata?.albumArtist.isEmpty == false ? res.enrichedMetadata!.albumArtist : best.metadata.albumArtist
                    if !aa.isEmpty { albumArtistVotes[aa, default: 0] += 1 }
                }
            }

            // Fallback to candidates if no track had it as bestCandidate (e.g. folder-name consensus)
            if artworkURLVotes.isEmpty {
                for trackID in groupTrackIDs {
                    guard let idx = indexByTrackID[trackID] else { continue }
                    for cand in updatedResults[idx].allCandidates where cand.score >= minAcceptableScore && isAlbumMatch(cand.metadata.album) {
                        if let artURL = cand.artworkURL {
                            let prev = artworkURLVotes[artURL] ?? (0, 0)
                            artworkURLVotes[artURL] = (prev.count + 1, max(prev.maxScore, cand.score))
                        }
                        if !cand.metadata.year.isEmpty { yearVotes[cand.metadata.year, default: 0] += 1 }
                        if !cand.metadata.albumArtist.isEmpty { albumArtistVotes[cand.metadata.albumArtist, default: 0] += 1 }
                    }
                }
            }

            var consensusArtwork: ArtworkData? = artworkVotes.values.max { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count < rhs.count }
                return lhs.maxScore < rhs.maxScore
            }?.artwork

            let consensusArtworkURL: URL? = artworkURLVotes.max { lhs, rhs in
                if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
                return lhs.value.maxScore < rhs.value.maxScore
            }?.key

            let consensusYear = yearVotes.max { $0.value < $1.value }?.key ?? ""
            let consensusAlbumArtist = albumArtistVotes.max { $0.value < $1.value }?.key ?? ""

            if options.fetchArtwork && consensusArtwork == nil && allowNetworkEnrichment, let artURL = consensusArtworkURL {
                consensusArtwork = await ArtworkImageCache.shared.fetchArtwork(from: artURL)
            }

            func matchesConsensus(_ cand: SearchCandidate) -> Bool {
                if isAlbumMatch(cand.metadata.album) { return true }
                if let cURL = consensusArtworkURL, let candURL = cand.artworkURL, cURL == candURL { return true }
                return false
            }

            // Reconcile every track in the folder
            for trackID in groupTrackIDs {
                guard let idx = indexByTrackID[trackID] else { continue }
                let res = updatedResults[idx]

                if let best = res.bestCandidate, matchesConsensus(best) {
                    // Already aligned to consensus album — ensure consistent cover art & canonical album title
                    guard var meta = res.enrichedMetadata else { continue }
                    var didModify = false
                    if options.fetchArtwork, let sharedArt = consensusArtwork, meta.artwork != sharedArt {
                        meta.artwork = sharedArt
                        didModify = true
                    }
                    if !consensusDisplayAlbum.isEmpty && MetadataMatcher.normalize(meta.album) == chosenNorm && meta.album != consensusDisplayAlbum {
                        meta.album = consensusDisplayAlbum
                        didModify = true
                    }
                    if didModify {
                        updatedResults[idx] = TrackLookupResult(
                            trackID: res.trackID,
                            bestCandidate: best,
                            allCandidates: res.allCandidates,
                            enrichedMetadata: meta,
                            errorMessage: res.errorMessage
                        )
                    }
                    continue
                }

                // Outlier track: search its candidate list for a consensus-matching candidate
                let matchingIndices = res.allCandidates.indices.filter { candIdx in
                    let cand = res.allCandidates[candIdx]
                    return cand.score >= minAcceptableScore && matchesConsensus(cand)
                }

                guard let chosenCandIdx = matchingIndices.max(by: { lhsIdx, rhsIdx in
                    let lhs = res.allCandidates[lhsIdx]
                    let rhs = res.allCandidates[rhsIdx]
                    let lhsArtMatch = (consensusArtworkURL != nil && lhs.artworkURL == consensusArtworkURL)
                    let rhsArtMatch = (consensusArtworkURL != nil && rhs.artworkURL == consensusArtworkURL)
                    if lhsArtMatch != rhsArtMatch { return !lhsArtMatch && rhsArtMatch }
                    return lhs.score < rhs.score
                }) else {
                    continue
                }

                // Promote matching candidate to #1 without deleting any other candidates
                var reordered = res.allCandidates
                let promoted = reordered.remove(at: chosenCandIdx)
                reordered.insert(promoted, at: 0)

                var meta = promoted.metadata
                for alt in reordered where alt.id != promoted.id && alt.score >= promoted.score - 0.12 {
                    if meta.year.isEmpty && !alt.metadata.year.isEmpty { meta.year = alt.metadata.year }
                    if meta.genre.isEmpty && !alt.metadata.genre.isEmpty { meta.genre = alt.metadata.genre }
                    if meta.bpm.isEmpty && !alt.metadata.bpm.isEmpty { meta.bpm = alt.metadata.bpm }
                    if meta.isrc.isEmpty && !alt.metadata.isrc.isEmpty { meta.isrc = alt.metadata.isrc }
                    if meta.trackNumber.isEmpty && !alt.metadata.trackNumber.isEmpty { meta.trackNumber = alt.metadata.trackNumber }
                    if meta.trackTotal.isEmpty && !alt.metadata.trackTotal.isEmpty { meta.trackTotal = alt.metadata.trackTotal }
                    if meta.albumArtist.isEmpty && !alt.metadata.albumArtist.isEmpty { meta.albumArtist = alt.metadata.albumArtist }
                }

                if allowNetworkEnrichment && promoted.source == .deezer && (meta.year.isEmpty || meta.genre.isEmpty || meta.bpm.isEmpty) {
                    let detail = await OnlineProviders.enrichDeezerTrack(trackID: promoted.id, albumID: promoted.releaseID)
                    if meta.year.isEmpty, let y = detail.year { meta.year = y }
                    if meta.genre.isEmpty, let g = detail.genre { meta.genre = g }
                    if meta.trackTotal.isEmpty, let t = detail.trackTotal { meta.trackTotal = t }
                    if meta.bpm.isEmpty, let b = detail.bpm { meta.bpm = b }
                    if meta.trackNumber.isEmpty, let p = detail.trackPos { meta.trackNumber = p }
                }

                if !consensusDisplayAlbum.isEmpty && (meta.album.isEmpty || MetadataMatcher.normalize(meta.album) == chosenNorm) {
                    meta.album = consensusDisplayAlbum
                }
                if meta.year.isEmpty && !consensusYear.isEmpty {
                    meta.year = consensusYear
                }
                if meta.albumArtist.isEmpty && !consensusAlbumArtist.isEmpty {
                    meta.albumArtist = consensusAlbumArtist
                }

                if options.fetchArtwork {
                    if let sharedArt = consensusArtwork {
                        meta.artwork = sharedArt
                    } else if allowNetworkEnrichment {
                        let artworkURLs = ([promoted.artworkURL] + reordered.map(\.artworkURL)).compactMap { $0 }
                        for artURL in artworkURLs {
                            if let art = await ArtworkImageCache.shared.fetchArtwork(from: artURL) {
                                meta.artwork = art
                                break
                            }
                        }
                    }
                }

                updatedResults[idx] = TrackLookupResult(
                    trackID: res.trackID,
                    bestCandidate: promoted,
                    allCandidates: reordered,
                    enrichedMetadata: meta,
                    errorMessage: nil
                )
            }
        }

        return updatedResults
    }

    private static func deduplicateCandidates(_ sorted: [SearchCandidate]) -> [SearchCandidate] {
        var seen = Set<String>()
        var result: [SearchCandidate] = []
        for cand in sorted {
            let key = "\(MetadataMatcher.normalize(cand.metadata.artist))|\(MetadataMatcher.normalize(cand.metadata.title))|\(MetadataMatcher.normalize(cand.metadata.album))|\(cand.source.rawValue)"
            if seen.insert(key).inserted {
                result.append(cand)
            }
        }
        return result
    }
}
