import Foundation

public enum SearchMode: String, CaseIterable, Identifiable, Sendable {
    case albumFirst = "albumFirst"
    case trackByTrack = "trackByTrack"

    public var id: String { rawValue }
}

public struct AutoTagOptions: Equatable, Sendable {
    public var searchMode: SearchMode = .albumFirst
    public var overwriteExistingTags: Bool = true
    public var fetchArtwork: Bool = true
    public var useITunes: Bool = true
    public var useDeezer: Bool = true
    public var useMusicBrainzFallback: Bool = true
    public var useDiscogs: Bool = false
    public var useAcoustID: Bool = false
    public var discogsToken: String = ""
    public var acoustIDAPIKey: String = ""
    public var bypassCache: Bool = false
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
    /// Looks up a single track with 3-stage fallback search, optional Discogs & AcoustID, downloads HD cover art, and enriches metadata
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

        let hasEmptyTextTags = track.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && track.draft.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var all: [SearchCandidate] = []
        let stages = FilenameParser.fallbackQueries(for: query)

        // Multi-stage fallback text search:
        // Stage 1: Full query (artist + title + album)
        // Stage 2: Cleaned query (stripped track numbers, feat., (Original Mix), (Remastered), format junk)
        // Stage 2b (if inline _): '&' and ' ' variants
        // Stage 3: Artist + cleaned title only (no album) with ±5s duration verification
        // Final stage: Title-only query (only when previous stages returned 0 results)
        for (stageIdx, stageQuery) in stages.enumerated() {
            guard !Task.isCancelled else { break }
            let isTitleOnlyFallback = stageQuery.artist.isEmpty && !query.artist.isEmpty
            if isTitleOnlyFallback && !all.isEmpty {
                continue
            }
            let includeAlbum = (stageIdx == 0 && !stageQuery.albumHint.isEmpty)

            async let itunesResults: [SearchCandidate] = options.useITunes
                ? OnlineProviders.searchITunes(query: stageQuery, trackDuration: track.properties.duration, limit: 10, includeAlbumInTerm: includeAlbum, bypassCache: options.bypassCache)
                : []
            async let deezerResults: [SearchCandidate] = options.useDeezer
                ? OnlineProviders.searchDeezer(query: stageQuery, trackDuration: track.properties.duration, limit: 10, includeAlbumInTerm: includeAlbum, bypassCache: options.bypassCache)
                : []

            let stageHits = await (itunesResults + deezerResults)
            // Re-score against original query (preserving folder/album hints & track duration)
            let rescored = stageHits.map { cand -> SearchCandidate in
                let origScore = MetadataMatcher.score(candidate: cand, query: query, trackDuration: track.properties.duration)
                let bestScore = max(cand.score, origScore)
                return SearchCandidate(
                    id: cand.id,
                    source: cand.source,
                    metadata: cand.metadata,
                    artworkURL: cand.artworkURL,
                    thumbnailURL: cand.thumbnailURL,
                    duration: cand.duration,
                    score: bestScore,
                    releaseID: cand.releaseID,
                    isCompilation: cand.isCompilation
                )
            }
            all.append(contentsOf: rescored)
            all.sort { $0.score > $1.score }

            if let top = all.first, top.score >= 0.68 {
                break
            }
        }

        // Discogs lookup if enabled and token provided
        let topScoreAfterPrimary = all.first?.score ?? 0
        if options.useDiscogs && !options.discogsToken.isEmpty && topScoreAfterPrimary < 0.82 && !Task.isCancelled {
            let cleanStage = stages.last ?? query
            let discogsHits = await DiscogsProvider.searchTrack(
                query: cleanStage,
                trackDuration: track.properties.duration,
                token: options.discogsToken,
                bypassCache: options.bypassCache
            )
            all.append(contentsOf: discogsHits)
            all.sort { $0.score > $1.score }
        }

        // MusicBrainz fallback if no high-confidence hit yet
        let topScore = all.first?.score ?? 0
        if options.useMusicBrainzFallback && topScore < 0.72 && !Task.isCancelled {
            let mbQuery = stages.last ?? query
            let mbResults = await OnlineProviders.searchMusicBrainz(query: mbQuery, trackDuration: track.properties.duration, limit: 6, bypassCache: options.bypassCache)
            all.append(contentsOf: mbResults)
            all.sort { $0.score > $1.score }
        }

        // AcoustID fingerprint fallback for untagged rips or failed text search
        let scoreBeforeFP = all.first?.score ?? 0
        if options.useAcoustID
            && !options.acoustIDAPIKey.isEmpty
            && (hasEmptyTextTags || scoreBeforeFP < options.minimumConfidence)
            && !Task.isCancelled
        {
            if case .matched(let fpHits) = await AcoustIDService.lookupTrack(
                fileURL: track.url,
                trackDuration: track.properties.duration,
                query: query,
                apiKey: options.acoustIDAPIKey,
                bypassCache: options.bypassCache
            ) {
                all.append(contentsOf: fpHits)
                all.sort { $0.score > $1.score }
            }
        }

        if all.isEmpty && query.searchQuery.isEmpty {
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: String(localized: "Not enough data to search", comment: "Error when track has no tags or parseable filename")
            )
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

    /// Runs explicit AcoustID/Chromaprint fingerprint lookup for a single track
    public static func lookupFingerprint(
        track: AudioTrack,
        options: AutoTagOptions
    ) async -> TrackLookupResult {
        let query = FilenameParser.extractQuery(for: track)
        let outcome = await AcoustIDService.lookupTrack(
            fileURL: track.url,
            trackDuration: track.properties.duration,
            query: query,
            apiKey: options.acoustIDAPIKey,
            bypassCache: options.bypassCache
        )

        switch outcome {
        case .missingAPIKey:
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: String(localized: "AcoustID API Key is not configured in Settings", comment: "Error when fingerprint lookup is invoked without an AcoustID API key")
            )
        case .fpcalcNotFound:
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: String(localized: "fpcalc not found. Install Chromaprint: brew install chromaprint", comment: "Error when fpcalc binary is missing on macOS")
            )
        case .failed(let msg):
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: nil,
                allCandidates: [],
                enrichedMetadata: nil,
                errorMessage: msg
            )
        case .matched(let candidates):
            let deduped = Array(deduplicateCandidates(candidates).prefix(8))
            guard let best = deduped.first, best.score >= options.minimumConfidence else {
                return TrackLookupResult(
                    trackID: track.id,
                    bestCandidate: nil,
                    allCandidates: deduped,
                    enrichedMetadata: nil,
                    errorMessage: nil
                )
            }
            let enriched = await buildEnrichedMetadata(for: best, allCandidates: deduped, fetchArtwork: options.fetchArtwork)
            return TrackLookupResult(
                trackID: track.id,
                bestCandidate: best,
                allCandidates: deduped,
                enrichedMetadata: enriched,
                errorMessage: nil
            )
        }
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
            if meta.label.isEmpty && !alt.metadata.label.isEmpty { meta.label = alt.metadata.label }
            if meta.catalogNumber.isEmpty && !alt.metadata.catalogNumber.isEmpty { meta.catalogNumber = alt.metadata.catalogNumber }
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

    /// Runs Release-First album lookup (in `.albumFirst` mode) followed by high-speed parallel
    /// per-track 3-stage fallback lookup and album-level consensus post-processing.
    public static func lookupBatch(
        tracks: [AudioTrack],
        options: AutoTagOptions,
        onTrackStart: @escaping @Sendable (UUID) async -> Void,
        onTrackComplete: @escaping @Sendable (TrackLookupResult) async -> Void,
        onConsensusUpdate: (@Sendable (TrackLookupResult) async -> Void)? = nil
    ) async {
        guard !tracks.isEmpty else { return }
        var remainingTracks: [AudioTrack] = []
        var releaseMatchedIDs = Set<UUID>()

        // Phase 1: Release-First Album Lookup for non-generic album folders (>= 2 tracks), unifying multi-disc subfolders (CD1/Disc 2/Side A)
        if options.searchMode == .albumFirst {
            var groupsByDir: [String: [AudioTrack]] = [:]
            var dirOrder: [String] = []
            for track in tracks {
                let dirPath = FilenameParser.albumGroupDirectory(for: track.url).path
                if groupsByDir[dirPath] == nil { dirOrder.append(dirPath) }
                groupsByDir[dirPath, default: []].append(track)
            }

            for dirPath in dirOrder {
                guard !Task.isCancelled else { return }
                let group = groupsByDir[dirPath] ?? []
                guard group.count >= 2 else {
                    remainingTracks.append(contentsOf: group)
                    continue
                }

                let folderParsed = FilenameParser.parseParentFolders(url: group[0].url)
                let sharedTagAlbum = dominantNonEmptyTag(group.map { $0.draft.album })
                let sharedTagArtist = dominantNonEmptyTag(group.map { $0.draft.artist })
                let albumHint = !sharedTagAlbum.isEmpty ? sharedTagAlbum : folderParsed.album
                let artistHint = !sharedTagArtist.isEmpty ? sharedTagArtist : folderParsed.artist

                // Skip generic folders with no album hint (e.g. Downloads with random tracks)
                guard !albumHint.isEmpty else {
                    remainingTracks.append(contentsOf: group)
                    continue
                }

                for track in group {
                    await onTrackStart(track.id)
                }

                var perDiscCounts: [Int: Int] = [:]
                var hasMultiDisc = false
                for track in group {
                    let q = FilenameParser.extractQuery(for: track)
                    if let d = Int(q.discNumberHint), d > 0 {
                        perDiscCounts[d, default: 0] += 1
                        if d > 1 { hasMultiDisc = true }
                    }
                }
                let discCount = (perDiscCounts.keys.count > 1 || hasMultiDisc) ? max(perDiscCounts.keys.count, 2) : 1

                let releases = await ReleaseFirstMatcher.fetchReleasesForFolder(
                    artistHint: artistHint,
                    albumHint: albumHint,
                    trackCount: group.count,
                    options: options,
                    discCount: discCount,
                    perDiscTrackCounts: perDiscCounts
                )

                guard !Task.isCancelled else { return }

                if let folderMatch = ReleaseFirstMatcher.matchFolderToReleases(
                    tracks: group,
                    releases: releases,
                    folderAlbumHint: albumHint
                ) {
                    var sharedArtwork: ArtworkData? = nil
                    if options.fetchArtwork, let artURL = folderMatch.release.artworkURL {
                        sharedArtwork = await ArtworkImageCache.shared.fetchArtwork(from: artURL)
                    }

                    for res in folderMatch.matchedResults {
                        var finalMeta = res.enrichedMetadata
                        if let sharedArtwork {
                            finalMeta?.artwork = sharedArtwork
                        }
                        let finalRes = TrackLookupResult(
                            trackID: res.trackID,
                            bestCandidate: res.bestCandidate,
                            allCandidates: res.allCandidates,
                            enrichedMetadata: finalMeta,
                            errorMessage: nil
                        )
                        releaseMatchedIDs.insert(res.trackID)
                        await onTrackComplete(finalRes)
                    }

                    for track in group where !releaseMatchedIDs.contains(track.id) {
                        remainingTracks.append(track)
                    }
                } else {
                    remainingTracks.append(contentsOf: group)
                }
            }
        } else {
            remainingTracks = tracks
        }

        guard !Task.isCancelled, !remainingTracks.isEmpty else { return }

        // Phase 2: Parallel per-track 3-stage fallback lookup for remaining tracks
        let concurrency = max(1, min(options.maxConcurrency, 16))
        var collectedResults: [TrackLookupResult] = []
        collectedResults.reserveCapacity(remainingTracks.count)

        await withTaskGroup(of: TrackLookupResult?.self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < remainingTracks.count, !Task.isCancelled else { return }
                let track = remainingTracks[nextIndex]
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

            for _ in 0..<min(concurrency, remainingTracks.count) {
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

        // Phase 3: Album-Level Consensus post-processing (from v1.0.2)
        let beforeByID = Dictionary(uniqueKeysWithValues: collectedResults.map { ($0.trackID, $0) })
        let reconciled = await applyAlbumConsensus(
            tracks: remainingTracks,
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

    private static func dominantNonEmptyTag(_ values: [String]) -> String {
        var counts: [String: (raw: String, count: Int)] = [:]
        for raw in values {
            let cleaned = FilenameParser.cleanString(raw)
            guard !cleaned.isEmpty else { continue }
            let norm = MetadataMatcher.normalize(cleaned)
            guard !norm.isEmpty else { continue }
            let prev = counts[norm]
            counts[norm] = (prev?.raw ?? cleaned, (prev?.count ?? 0) + 1)
        }
        guard let top = counts.values.max(by: { $0.count < $1.count }), top.count * 2 >= values.count else {
            return ""
        }
        return top.raw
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

        // Group track IDs by album root directory (unifies CD1 / Disc 2 / Side A/B subfolders)
        var groupsByDir: [String: [UUID]] = [:]
        for res in results {
            guard let track = trackByID[res.trackID] else { continue }
            let dirPath = FilenameParser.albumGroupDirectory(for: track.url).path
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
                    let key = MetadataMatcher.albumConsensusKey(best.metadata.album)
                    if !key.isEmpty {
                        var st = statsByNorm[key] ?? AlbumStats()
                        st.winCount += 1
                        if !best.isCompilation { st.nonCompilationWins += 1 }
                        st.scoreSum += best.score
                        let prev = st.displayCounts[best.metadata.album] ?? (0, 0)
                        st.displayCounts[best.metadata.album] = (prev.count + 1, max(prev.maxScore, best.score))
                        statsByNorm[key] = st
                    }
                }

                // Track how many files in the folder have a valid candidate matching the folder album hint
                if !folderAlbumHint.isEmpty {
                    var matchedKeysForTrack = Set<String>()
                    for cand in res.allCandidates where cand.score >= minAcceptableScore {
                        let key = MetadataMatcher.albumConsensusKey(cand.metadata.album)
                        guard !key.isEmpty else { continue }
                        guard MetadataMatcher.areAlbumEditionsCompatible(cand.metadata.album, folderAlbumHint) else { continue }
                        if MetadataMatcher.stringSimilarity(cand.metadata.album, folderAlbumHint) >= 0.78 {
                            if matchedKeysForTrack.insert(key).inserted {
                                var st = statsByNorm[key] ?? AlbumStats()
                                st.folderCandidateTrackCount += 1
                                let prev = st.displayCounts[cand.metadata.album] ?? (0, 0)
                                st.displayCounts[cand.metadata.album] = (prev.count + 1, max(prev.maxScore, cand.score))
                                statsByNorm[key] = st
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
                let key = MetadataMatcher.albumConsensusKey(album)
                if !key.isEmpty && key == chosenNorm { return true }
                if !album.isEmpty && !consensusDisplayAlbum.isEmpty
                    && MetadataMatcher.areAlbumEditionsCompatible(album, consensusDisplayAlbum)
                    && MetadataMatcher.stringSimilarity(album, consensusDisplayAlbum) >= 0.85 {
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
                if !consensusDisplayAlbum.isEmpty && !MetadataMatcher.areAlbumEditionsCompatible(cand.metadata.album, consensusDisplayAlbum) {
                    return false
                }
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
                    if !consensusDisplayAlbum.isEmpty && MetadataMatcher.albumConsensusKey(meta.album) == chosenNorm && meta.album != consensusDisplayAlbum {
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
                    if meta.label.isEmpty && !alt.metadata.label.isEmpty { meta.label = alt.metadata.label }
                    if meta.catalogNumber.isEmpty && !alt.metadata.catalogNumber.isEmpty { meta.catalogNumber = alt.metadata.catalogNumber }
                }

                if allowNetworkEnrichment && promoted.source == .deezer && (meta.year.isEmpty || meta.genre.isEmpty || meta.bpm.isEmpty) {
                    let detail = await OnlineProviders.enrichDeezerTrack(trackID: promoted.id, albumID: promoted.releaseID)
                    if meta.year.isEmpty, let y = detail.year { meta.year = y }
                    if meta.genre.isEmpty, let g = detail.genre { meta.genre = g }
                    if meta.trackTotal.isEmpty, let t = detail.trackTotal { meta.trackTotal = t }
                    if meta.bpm.isEmpty, let b = detail.bpm { meta.bpm = b }
                    if meta.trackNumber.isEmpty, let p = detail.trackPos { meta.trackNumber = p }
                }

                if !consensusDisplayAlbum.isEmpty && (meta.album.isEmpty || MetadataMatcher.albumConsensusKey(meta.album) == chosenNorm) {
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
            let key = "\(MetadataMatcher.normalize(cand.metadata.artist))|\(MetadataMatcher.normalize(cand.metadata.title))|\(MetadataMatcher.albumConsensusKey(cand.metadata.album))|\(cand.source.rawValue)"
            if seen.insert(key).inserted {
                result.append(cand)
            }
        }
        return result
    }
}
