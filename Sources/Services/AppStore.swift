import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

public enum TrackFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case modified = "Modified"
    case missingArtwork = "No Cover"
    case notFound = "Not Found"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .all:
            return String(localized: "All", comment: "Filter chip showing all tracks")
        case .modified:
            return String(localized: "Modified", comment: "Filter chip showing tracks with unsaved changes")
        case .missingArtwork:
            return String(localized: "No Cover", comment: "Filter chip showing tracks without cover art")
        case .notFound:
            return String(localized: "Not Found", comment: "Filter chip showing tracks with no online match")
        }
    }
}

public struct ToastMessage: Equatable, Identifiable {
    public let id = UUID()
    public let text: String
    public let isError: Bool
}

@MainActor
@Observable
public final class AppStore {
    public var tracks: [AudioTrack] = []
    public var selectedIDs: Set<UUID> = []
    public var lastClickedID: UUID? = nil

    public var searchQuery: String = ""
    public var activeFilter: TrackFilter = .all
    public var autoTagOptions = AutoTagOptions()

    // Batch auto-tag progress
    public var isAutoTagging: Bool = false
    public var autoTagCompleted: Int = 0
    public var autoTagTotal: Int = 0
    public var autoTagFound: Int = 0
    private var autoTagTask: Task<Void, Never>? = nil

    // Import / Save state
    public var isImporting: Bool = false
    public var isSaving: Bool = false
    public var toast: ToastMessage? = nil
    private var toastDismissTask: Task<Void, Never>? = nil

    // Sheet toggles
    public var showInspector: Bool = true
    public var showCoverGallery: Bool = false
    public var showFilenameToTagsSheet: Bool = false
    public var showRenameFilesSheet: Bool = false
    public var showFindReplaceSheet: Bool = false
    public var showOrganizeFilesSheet: Bool = false
    public var showExportTracklistSheet: Bool = false
    public var showSearchOptionsPopover: Bool = false

    public let player = AudioPlayerService()
    public let updater = UpdateChecker()

    // Track list scroll & highlight bridge (e.g. clicking track info in Audition Bar)
    public var scrollToTrackID: UUID? = nil
    public var scrollToTrackNonce: Int = 0
    public var highlightedTrackID: UUID? = nil
    private var highlightClearTask: Task<Void, Never>? = nil

    // Provider credentials (stored in Keychain) & fpcalc detection
    public var discogsToken: String = ""
    public var acoustIDAPIKey: String = ""
    public var fpcalcStatus: FpcalcStatus = .notFound
    public var isTestingDiscogs: Bool = false
    public var discogsTestMessage: String? = nil
    public var discogsTestSuccess: Bool = false
    public var cacheStats: LookupCacheStats = LookupCacheStats(entryCount: 0, totalBytes: 0)

    public init() {
        let savedDiscogs = CredentialStore.load(.discogsToken)
        let savedAcoustID = CredentialStore.load(.acoustIDAPIKey)
        self.discogsToken = savedDiscogs
        self.acoustIDAPIKey = savedAcoustID
        if !savedDiscogs.isEmpty {
            self.autoTagOptions.useDiscogs = true
        }
        self.fpcalcStatus = AcoustIDService.detectFpcalc()
        if !savedAcoustID.isEmpty && self.fpcalcStatus.isAvailable {
            self.autoTagOptions.useAcoustID = true
        }
    }

    public func saveDiscogsToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        discogsToken = trimmed
        discogsTestMessage = nil
        CredentialStore.save(trimmed, for: .discogsToken)
    }

    public func saveAcoustIDAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        acoustIDAPIKey = trimmed
        CredentialStore.save(trimmed, for: .acoustIDAPIKey)
    }

    public func refreshFpcalcStatus() {
        fpcalcStatus = AcoustIDService.detectFpcalc()
    }

    public func refreshCacheStats() {
        Task {
            let stats = await LookupCache.shared.stats()
            await MainActor.run {
                self.cacheStats = stats
            }
        }
    }

    public func clearLookupCache() {
        Task {
            let removed = await LookupCache.shared.clear()
            await ArtworkImageCache.shared.clear()
            let stats = await LookupCache.shared.stats()
            await MainActor.run {
                self.cacheStats = stats
                self.showToast(String(localized: "Cleared \(removed) cached release entries", comment: "Toast after clearing the local release cache"))
            }
        }
    }

    public func testDiscogsConnection() {
        guard !isTestingDiscogs else { return }
        let token = discogsToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            discogsTestSuccess = false
            discogsTestMessage = String(localized: "Enter a Discogs token first", comment: "Error shown when testing an empty Discogs token")
            return
        }
        isTestingDiscogs = true
        discogsTestMessage = nil
        Task {
            let result = await DiscogsProvider.testToken(token)
            await MainActor.run {
                self.isTestingDiscogs = false
                switch result {
                case .success(let username):
                    self.discogsTestSuccess = true
                    self.discogsTestMessage = String(localized: "Connected as \(username)", comment: "Success status after testing Discogs token")
                case .failure(let err):
                    self.discogsTestSuccess = false
                    self.discogsTestMessage = err.localizedDescription
                }
            }
        }
    }

    private func effectiveAutoTagOptions() -> AutoTagOptions {
        var opts = autoTagOptions
        opts.discogsToken = discogsToken
        opts.acoustIDAPIKey = acoustIDAPIKey
        return opts
    }

    // MARK: - Computed Views & Counters

    public var filteredTracks: [AudioTrack] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return tracks.filter { track in
            switch activeFilter {
            case .all: break
            case .modified: if !track.hasChanges { return false }
            case .missingArtwork: if track.draft.artwork != nil { return false }
            case .notFound: if !track.status.isNotFound { return false }
            }

            if q.isEmpty { return true }
            return track.draft.title.lowercased().contains(q)
                || track.draft.artist.lowercased().contains(q)
                || track.draft.album.lowercased().contains(q)
                || track.draft.genre.lowercased().contains(q)
                || track.fileName.lowercased().contains(q)
        }
    }

    public var selectedTracks: [AudioTrack] {
        tracks.filter { selectedIDs.contains($0.id) }
    }

    public var singleSelectedTrack: AudioTrack? {
        guard selectedIDs.count == 1, let id = selectedIDs.first else { return nil }
        return tracks.first { $0.id == id }
    }

    public var modifiedCount: Int {
        tracks.reduce(0) { $0 + ($1.hasChanges ? 1 : 0) }
    }

    public var missingArtworkCount: Int {
        tracks.reduce(0) { $0 + ($1.draft.artwork == nil ? 1 : 0) }
    }

    public var notFoundCount: Int {
        tracks.reduce(0) { $0 + ($1.status.isNotFound ? 1 : 0) }
    }

    public var playingTrack: AudioTrack? {
        guard let id = player.currentTrackID else { return nil }
        return tracks.first { $0.id == id }
    }

    public var activeAuditionTrack: AudioTrack? {
        playingTrack ?? singleSelectedTrack ?? tracks.first
    }

    private var navigationTrackList: [AudioTrack] {
        let visible = filteredTracks
        if let active = activeAuditionTrack, visible.contains(where: { $0.id == active.id }) {
            return visible
        }
        return tracks
    }

    public var canPlayPrevious: Bool {
        let list = navigationTrackList
        guard !list.isEmpty else { return false }
        guard let active = activeAuditionTrack,
              let idx = list.firstIndex(where: { $0.id == active.id }) else {
            return false
        }
        return idx > 0 || (player.currentTrackID == active.id && player.currentTime > 1.5)
    }

    public var canPlayNext: Bool {
        let list = navigationTrackList
        guard !list.isEmpty else { return false }
        guard let active = activeAuditionTrack,
              let idx = list.firstIndex(where: { $0.id == active.id }) else {
            return false
        }
        return idx + 1 < list.count
    }

    public func playAdjacentTrack(delta: Int) {
        let list = navigationTrackList
        guard !list.isEmpty else { return }
        let currentID = activeAuditionTrack?.id
        let currentIdx = currentID.flatMap { id in list.firstIndex(where: { $0.id == id }) } ?? 0

        if delta < 0 && currentIdx == 0 {
            if player.currentTrackID == list[0].id {
                player.seek(to: 0)
            } else {
                player.play(track: list[0])
            }
            return
        }

        let targetIdx = currentIdx + delta
        guard list.indices.contains(targetIdx) else { return }
        let target = list[targetIdx]
        selectedIDs = [target.id]
        lastClickedID = target.id
        scrollToTrackID = target.id
        scrollToTrackNonce += 1
        player.play(track: target)
    }

    public func revealTrackInList(_ trackID: UUID) {
        guard tracks.contains(where: { $0.id == trackID }) else { return }
        if !filteredTracks.contains(where: { $0.id == trackID }) {
            activeFilter = .all
            searchQuery = ""
        }
        selectedIDs = [trackID]
        lastClickedID = trackID
        scrollToTrackID = trackID
        scrollToTrackNonce += 1
        highlightedTrackID = trackID

        highlightClearTask?.cancel()
        highlightClearTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled && highlightedTrackID == trackID {
                highlightedTrackID = nil
            }
        }
    }

    // MARK: - Toast Notification

    public func showToast(_ text: String, isError: Bool = false) {
        toastDismissTask?.cancel()
        toast = ToastMessage(text: text, isError: isError)
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_600_000_000)
            if !Task.isCancelled {
                toast = nil
            }
        }
    }

    // MARK: - File Import (Files & Recursive Folders)

    public func presentOpenPanel(foldersOnly: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = !foldersOnly
        panel.message = foldersOnly
            ? String(localized: "Select folders with audio files", comment: "Open panel message when selecting folders")
            : String(localized: "Select audio files or music folders", comment: "Open panel message when selecting files or folders")
        panel.prompt = String(localized: "Add", comment: "Confirm button in file open panel")
        if !foldersOnly {
            panel.allowedContentTypes = [
                .audio,
                UTType(filenameExtension: "flac") ?? .audio,
                UTType(filenameExtension: "ogg") ?? .audio,
                UTType(filenameExtension: "opus") ?? .audio
            ]
        }

        if panel.runModal() == .OK {
            Task {
                await importURLs(panel.urls)
            }
        }
    }

    public func importURLs(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        let existingPaths = Set(tracks.map { $0.url.standardizedFileURL.path })
        let discovered: [URL] = await Task.detached(priority: .userInitiated) {
            Self.collectAudioFiles(from: urls)
        }.value

        let newURLs = discovered.filter { !existingPaths.contains($0.standardizedFileURL.path) }
        guard !newURLs.isEmpty else {
            if !discovered.isEmpty {
                showToast(String(localized: "These files are already in the list", comment: "Toast when imported files are duplicates"))
            } else {
                showToast(String(localized: "No supported audio files found", comment: "Toast when no supported audio files were found"), isError: true)
            }
            return
        }

        // Load tags concurrently in batches for instant 100+ track loading
        let loaded: [AudioTrack] = await withTaskGroup(of: (Int, AudioTrack?).self) { group in
            for (idx, url) in newURLs.enumerated() {
                group.addTask {
                    let track = try? await AudioTagEngine.loadTrack(from: url)
                    return (idx, track)
                }
            }
            var indexed: [(Int, AudioTrack)] = []
            for await (idx, track) in group {
                if let track { indexed.append((idx, track)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }

        tracks.append(contentsOf: loaded)
        if selectedIDs.isEmpty, let first = loaded.first {
            selectedIDs = [first.id]
            lastClickedID = first.id
        }

        showToast(String(localized: "Added \(loaded.count) tracks", comment: "Toast after importing audio tracks"))
    }

    private nonisolated static func collectAudioFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) {
                    var folderFiles: [URL] = []
                    for case let fileURL as URL in enumerator {
                        if AudioFormat.supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                            folderFiles.append(fileURL)
                        }
                    }
                    folderFiles.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                    result.append(contentsOf: folderFiles)
                }
            } else if AudioFormat.supportedExtensions.contains(url.pathExtension.lowercased()) {
                result.append(url)
            }
        }
        return result
    }

    // MARK: - Selection Helpers

    public func handleRowClick(trackID: UUID, isCommandPressed: Bool, isShiftPressed: Bool) {
        let visible = filteredTracks
        if isShiftPressed, let anchorID = lastClickedID,
           let startIdx = visible.firstIndex(where: { $0.id == anchorID }),
           let endIdx = visible.firstIndex(where: { $0.id == trackID }) {
            let low = min(startIdx, endIdx)
            let high = max(startIdx, endIdx)
            let rangeIDs = visible[low...high].map(\.id)
            if isCommandPressed {
                selectedIDs.formUnion(rangeIDs)
            } else {
                selectedIDs = Set(rangeIDs)
            }
        } else if isCommandPressed {
            if selectedIDs.contains(trackID) {
                selectedIDs.remove(trackID)
            } else {
                selectedIDs.insert(trackID)
            }
            lastClickedID = trackID
        } else {
            selectedIDs = [trackID]
            lastClickedID = trackID
        }
    }

    public func selectAll() {
        selectedIDs = Set(filteredTracks.map(\.id))
    }

    public func selectAdjacent(delta: Int) {
        let visible = filteredTracks
        guard !visible.isEmpty else { return }
        if let currentID = lastClickedID ?? selectedIDs.first,
           let idx = visible.firstIndex(where: { $0.id == currentID }) {
            let nextIdx = max(0, min(visible.count - 1, idx + delta))
            let nextID = visible[nextIdx].id
            selectedIDs = [nextID]
            lastClickedID = nextID
        } else {
            let first = visible[0].id
            selectedIDs = [first]
            lastClickedID = first
        }
    }

    public func removeSelectedFromList() {
        guard !selectedIDs.isEmpty else { return }
        if let playing = player.currentTrackID, selectedIDs.contains(playing) {
            player.stop()
        }
        tracks.removeAll { selectedIDs.contains($0.id) }
        selectedIDs.removeAll()
    }

    public func clearAllTracks() {
        cancelAutoTagging()
        player.stop()
        tracks.removeAll()
        selectedIDs.removeAll()
        lastClickedID = nil
    }

    // MARK: - Auto-Tagging (Batch & Single)

    public func startAutoTagging(onlySelected: Bool = false) {
        cancelAutoTagging()

        let targets: [AudioTrack]
        if onlySelected && !selectedIDs.isEmpty {
            targets = selectedTracks
        } else {
            targets = tracks
        }
        guard !targets.isEmpty else { return }

        isAutoTagging = true
        autoTagCompleted = 0
        autoTagTotal = targets.count
        autoTagFound = 0

        let options = effectiveAutoTagOptions()
        let originalDrafts = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.draft) })
        let startTime = Date()

        autoTagTask = Task {
            await BatchAutoTagger.lookupBatch(
                tracks: targets,
                options: options,
                onTrackStart: { [weak self] id in
                    await MainActor.run {
                        guard let self, let idx = self.tracks.firstIndex(where: { $0.id == id }) else { return }
                        self.tracks[idx].status = .searching
                    }
                },
                onTrackComplete: { [weak self] result in
                    await MainActor.run {
                        self?.applyLookupResult(result, options: options)
                    }
                },
                onConsensusUpdate: { [weak self] result in
                    await MainActor.run {
                        self?.applyConsensusUpdate(result, originalDrafts: originalDrafts, options: options)
                    }
                }
            )

            await MainActor.run {
                let elapsed = Date().timeIntervalSince(startTime)
                let wasCancelled = Task.isCancelled
                self.isAutoTagging = false
                self.autoTagTask = nil
                if !wasCancelled {
                    let elapsedText = String(format: "%.1f", elapsed)
                    self.showToast(
                        String(localized: "Found \(self.autoTagFound) of \(self.autoTagTotal) tracks in \(elapsedText) s", comment: "Toast summary after batch auto-tagging completes")
                    )
                }
            }
        }
    }

    public func cancelAutoTagging() {
        autoTagTask?.cancel()
        autoTagTask = nil
        if isAutoTagging {
            isAutoTagging = false
            for idx in tracks.indices where tracks[idx].status.isSearching {
                tracks[idx].status = .idle
            }
            showToast(String(localized: "Search stopped", comment: "Toast when user cancels batch search"))
        }
    }

    public func lookupSingleTrack(id: UUID, customQuery: String? = nil) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let track = tracks[idx]
        let options = effectiveAutoTagOptions()
        tracks[idx].status = .searching

        Task {
            let result = await BatchAutoTagger.lookupSingle(track: track, options: options, customQuery: customQuery)
            await MainActor.run {
                self.applyLookupResult(result, options: options, incrementCounters: false)
                if result.bestCandidate != nil {
                    self.showToast(String(localized: "Tags and cover art updated", comment: "Toast after single track lookup succeeds"))
                } else {
                    self.showToast(String(localized: "No matches found — try refining the query", comment: "Toast when single track lookup finds nothing"), isError: true)
                }
            }
        }
    }

    public func lookupFingerprintTrack(id: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let track = tracks[idx]
        let options = effectiveAutoTagOptions()
        tracks[idx].status = .searching

        Task {
            let result = await BatchAutoTagger.lookupFingerprint(track: track, options: options)
            await MainActor.run {
                self.applyLookupResult(result, options: options, incrementCounters: false)
                if result.bestCandidate != nil {
                    self.showToast(String(localized: "Fingerprint match applied", comment: "Toast after AcoustID fingerprint lookup succeeds"))
                } else if let err = result.errorMessage {
                    self.showToast(err, isError: true)
                } else {
                    self.showToast(String(localized: "No AcoustID fingerprint match found", comment: "Toast when AcoustID lookup finds no matching recording"), isError: true)
                }
            }
        }
    }

    private func applyLookupResult(_ result: TrackLookupResult, options: AutoTagOptions, incrementCounters: Bool = true) {
        guard let idx = tracks.firstIndex(where: { $0.id == result.trackID }) else { return }
        if incrementCounters {
            autoTagCompleted += 1
        }
        tracks[idx].candidates = result.allCandidates

        if let best = result.bestCandidate, let enriched = result.enrichedMetadata {
            tracks[idx].draft = tracks[idx].draft.merged(
                with: enriched,
                overwriteExisting: options.overwriteExistingTags,
                includeArtwork: options.fetchArtwork
            )
            tracks[idx].selectedCandidateID = best.id
            tracks[idx].status = .matched(confidence: best.score, source: best.source)
            if incrementCounters {
                autoTagFound += 1
            }
        } else if let err = result.errorMessage {
            tracks[idx].status = .error(err)
        } else {
            tracks[idx].status = .notFound
        }
    }

    private func applyConsensusUpdate(
        _ result: TrackLookupResult,
        originalDrafts: [UUID: AudioMetadata],
        options: AutoTagOptions
    ) {
        guard let idx = tracks.firstIndex(where: { $0.id == result.trackID }) else { return }
        let wasMatched = tracks[idx].status.isMatched
        tracks[idx].candidates = result.allCandidates

        if let best = result.bestCandidate, let enriched = result.enrichedMetadata {
            let baseDraft = originalDrafts[result.trackID] ?? tracks[idx].draft
            tracks[idx].draft = baseDraft.merged(
                with: enriched,
                overwriteExisting: options.overwriteExistingTags,
                includeArtwork: options.fetchArtwork
            )
            tracks[idx].selectedCandidateID = best.id
            tracks[idx].status = .matched(confidence: best.score, source: best.source)
            if !wasMatched {
                autoTagFound += 1
            }
        }
    }

    /// Switches a track to one of its alternative search candidates in 1 click
    public func selectCandidate(_ candidate: SearchCandidate, for trackID: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        let allCandidates = tracks[idx].candidates
        tracks[idx].selectedCandidateID = candidate.id
        tracks[idx].status = .matched(confidence: candidate.score, source: candidate.source)

        Task {
            let enriched = await BatchAutoTagger.buildEnrichedMetadata(
                for: candidate,
                allCandidates: allCandidates,
                fetchArtwork: true
            )
            await MainActor.run {
                guard let currentIdx = self.tracks.firstIndex(where: { $0.id == trackID }) else { return }
                self.tracks[currentIdx].draft = self.tracks[currentIdx].draft.merged(
                    with: enriched,
                    overwriteExisting: true,
                    includeArtwork: true
                )
            }
        }
    }

    // MARK: - Manual & Batch Editing

    public func updateField(_ field: TagField, value: String, for trackID: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        tracks[idx].draft.setValue(value, for: field)
    }

    public func updateFieldForSelected(_ field: TagField, value: String) {
        for idx in tracks.indices where selectedIDs.contains(tracks[idx].id) {
            tracks[idx].draft.setValue(value, for: field)
        }
    }

    public func setArtwork(_ artwork: ArtworkData?, for trackIDs: Set<UUID>) {
        let normalized = artwork?.normalizedForEmbedding(maxDimension: 1200)
        for idx in tracks.indices where trackIDs.contains(tracks[idx].id) {
            tracks[idx].draft.artwork = normalized
        }
    }

    public func setArtworkFromURL(_ url: URL, for trackIDs: Set<UUID>) {
        if url.isFileURL {
            if let data = try? Data(contentsOf: url), data.count > 32 {
                setArtwork(ArtworkData(data: data), for: trackIDs)
                showToast(String(localized: "Cover art applied", comment: "Toast after applying local cover image"))
            }
        } else {
            Task {
                if let art = await ArtworkImageCache.shared.fetchArtwork(from: url) {
                    await MainActor.run {
                        self.setArtwork(art, for: trackIDs)
                        self.showToast(String(localized: "HD cover art applied (\(art.resolutionText))", comment: "Toast after applying remote HD cover art"))
                    }
                }
            }
        }
    }

    public func revertTracks(ids: Set<UUID>? = nil) {
        let targetIDs = ids ?? Set(tracks.map(\.id))
        var count = 0
        for idx in tracks.indices where targetIDs.contains(tracks[idx].id) {
            if tracks[idx].hasChanges {
                tracks[idx].draft = tracks[idx].original
                tracks[idx].status = .idle
                tracks[idx].selectedCandidateID = nil
                count += 1
            }
        }
        if count > 0 {
            showToast(String(localized: "Reverted changes for \(count) tracks", comment: "Toast after reverting unsaved tag changes"))
        }
    }

    public func numberSelectedTracks() {
        let targetIndices = tracks.indices.filter { selectedIDs.isEmpty || selectedIDs.contains(tracks[$0].id) }
        let total = targetIndices.count
        guard total > 0 else { return }
        for (order, idx) in targetIndices.enumerated() {
            tracks[idx].draft.trackNumber = "\(order + 1)"
            tracks[idx].draft.trackTotal = "\(total)"
        }
        showToast(String(localized: "Numbered \(total) tracks", comment: "Toast after auto-numbering tracks"))
    }

    public func cleanJunkFromTracks(onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        for idx in targets {
            tracks[idx].draft = FilenameParser.cleanMetadata(tracks[idx].draft)
        }
        showToast(String(localized: "Cleaned junk from \(targets.count) tracks", comment: "Toast after cleaning junk strings and URLs from tags"))
    }

    public func applyFilenamePattern(_ pattern: FilenameParser.FilenamePattern, overwrite: Bool, onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        for idx in targets {
            tracks[idx].draft = FilenameParser.applyPattern(pattern, to: tracks[idx], overwrite: overwrite)
        }
        showToast(String(localized: "Extracted tags from \(targets.count) filenames", comment: "Toast after parsing tags from filenames"))
    }

    public func applyFilenameTagPattern(_ pattern: String, overwrite: Bool, onlySelected: Bool) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        let items = FilenameTagPatternParser.preview(
            tracks: targetTracks,
            pattern: pattern,
            overwriteExisting: overwrite
        )
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var updated = 0
        var unmatched = 0

        for idx in tracks.indices {
            guard let item = byID[tracks[idx].id] else { continue }
            if !item.matched {
                unmatched += 1
                continue
            }
            if item.hasApplicableChanges {
                tracks[idx].draft = item.resultingMetadata
                updated += 1
            }
        }

        if updated > 0 && unmatched > 0 {
            showToast(String(localized: "Staged tags for \(updated) tracks (\(unmatched) unmatched)", comment: "Toast after parsing tags from filename/path with some unmatched files"))
        } else if updated > 0 {
            showToast(String(localized: "Staged tags for \(updated) tracks", comment: "Toast after parsing tags from filename/path"))
        } else if unmatched > 0 {
            showToast(String(localized: "No files matched the pattern", comment: "Toast when no files matched filename pattern"), isError: true)
        } else {
            showToast(String(localized: "No fields changed", comment: "Toast when filename pattern produced no tag changes"))
        }
    }

    public func applyBatchFindReplace(_ options: BatchFindReplaceOptions, onlySelected: Bool) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        let preview = BatchFindReplaceEngine.preview(tracks: targetTracks, options: options)
        if let regexErr = preview.regexError {
            showToast(regexErr, isError: true)
            return
        }

        let byID = Dictionary(uniqueKeysWithValues: preview.affectedTracks.map { ($0.id, $0) })
        var updatedTracks = 0
        for idx in tracks.indices {
            guard let diff = byID[tracks[idx].id] else { continue }
            tracks[idx].draft = diff.resultingMetadata
            updatedTracks += 1
        }

        if updatedTracks > 0 {
            showToast(String(localized: "Updated \(updatedTracks) tracks (\(preview.totalMatches) matches staged)", comment: "Toast after staging batch find and replace edits"))
        } else {
            showToast(String(localized: "No matching fields found", comment: "Toast when batch find and replace matched nothing"))
        }
    }

    public func organizeFiles(
        destinationRoot: URL,
        template: String,
        mode: OrganizeMode,
        collisionPolicy: CollisionPolicy,
        removeEmptySourceFolders: Bool,
        onlySelected: Bool
    ) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        guard !targetTracks.isEmpty else { return }

        if mode == .move, let playingID = player.currentTrackID,
           targetTracks.contains(where: { $0.id == playingID }) {
            player.stop()
        }

        Task {
            let summary = await Task.detached(priority: .userInitiated) {
                FileOrganizerEngine.execute(
                    tracks: targetTracks,
                    destinationRoot: destinationRoot,
                    template: template,
                    mode: mode,
                    collisionPolicy: collisionPolicy,
                    removeEmptySourceFolders: removeEmptySourceFolders
                )
            }.value

            await MainActor.run {
                if mode == .move {
                    let movedByID = Dictionary(
                        uniqueKeysWithValues: summary.outcomes
                            .filter { $0.ok && $0.movedOrCopied }
                            .map { ($0.id, $0.destinationURL) }
                    )
                    for idx in self.tracks.indices {
                        if let newURL = movedByID[self.tracks[idx].id] {
                            self.tracks[idx].url = newURL
                        }
                    }
                }

                let actionWord = mode == .move
                    ? String(localized: "Moved", comment: "Past tense verb for moved files")
                    : String(localized: "Copied", comment: "Past tense verb for copied files")
                if summary.failedCount > 0 {
                    self.showToast(
                        String(localized: "\(actionWord) \(summary.succeededCount), skipped \(summary.skippedCount), failed \(summary.failedCount)", comment: "Toast after organizing files with some failures"),
                        isError: true
                    )
                } else if summary.succeededCount > 0 {
                    if summary.removedEmptyFolders > 0 {
                        self.showToast(
                            String(localized: "\(actionWord) \(summary.succeededCount) files · removed \(summary.removedEmptyFolders) empty folders", comment: "Toast after organizing files and pruning empty folders")
                        )
                    } else {
                        self.showToast(
                            String(localized: "\(actionWord) \(summary.succeededCount) files", comment: "Toast after organizing files into folders")
                        )
                    }
                } else {
                    self.showToast(String(localized: "All files are already organized or skipped", comment: "Toast when file organize had nothing to move or copy"))
                }
            }
        }
    }

    public func presentExportTracklistPanel(format: TracklistExportFormat, onlySelected: Bool) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        guard !targetTracks.isEmpty else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = format.defaultFileName
        panel.canCreateDirectories = true
        if let utType = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [utType]
        }

        if panel.runModal() == .OK, let url = panel.url {
            let content = TracklistExporter.export(tracks: targetTracks, format: format)
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                showToast(String(localized: "Exported \(targetTracks.count) tracks to \(url.lastPathComponent)", comment: "Toast after exporting tracklist file"))
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func copyTracklistToClipboard(format: TracklistExportFormat, onlySelected: Bool) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        guard !targetTracks.isEmpty else { return }
        let content = TracklistExporter.export(tracks: targetTracks, format: format)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        showToast(String(localized: "Copied \(targetTracks.count) tracks (\(format.fileExtension.uppercased()))", comment: "Toast after copying tracklist to clipboard"))
    }

    public func renameFiles(template: String, onlySelected: Bool) {
        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        let fm = FileManager.default
        var renamed = 0
        var failed = 0

        for idx in targets {
            let oldURL = tracks[idx].url
            let newName = FilenameParser.proposedFileName(for: tracks[idx], template: template)
            guard newName != oldURL.lastPathComponent else { continue }
            var destURL = oldURL.deletingLastPathComponent().appendingPathComponent(newName)

            // Handle collision cleanly
            if fm.fileExists(atPath: destURL.path) && destURL.standardizedFileURL != oldURL.standardizedFileURL {
                let base = destURL.deletingPathExtension().lastPathComponent
                let ext = destURL.pathExtension
                var suffix = 2
                while fm.fileExists(atPath: destURL.path) {
                    destURL = oldURL.deletingLastPathComponent().appendingPathComponent("\(base) (\(suffix)).\(ext)")
                    suffix += 1
                }
            }

            do {
                try fm.moveItem(at: oldURL, to: destURL)
                tracks[idx].url = destURL
                renamed += 1
            } catch {
                failed += 1
            }
        }

        if failed > 0 {
            showToast(String(localized: "Renamed: \(renamed), failed: \(failed)", comment: "Toast when some files failed to rename"), isError: true)
        } else if renamed > 0 {
            showToast(String(localized: "Renamed \(renamed) files", comment: "Toast after renaming files on disk"))
        } else {
            showToast(String(localized: "Filenames already match the pattern", comment: "Toast when rename pattern produced no filename changes"))
        }
    }

    // MARK: - Save All Modified Tracks

    public func saveAllModified() {
        let dirtyTracks = tracks.filter(\.hasChanges)
        guard !dirtyTracks.isEmpty else {
            showToast(String(localized: "No unsaved changes", comment: "Toast when user triggers Save with nothing modified"))
            return
        }

        isSaving = true
        let startTime = Date()

        // Pause playback if playing a file we're about to overwrite
        let wasPlayingID = player.currentTrackID
        if let playingID = wasPlayingID, dirtyTracks.contains(where: { $0.id == playingID }) {
            player.stop()
        }

        Task {
            let results: [(UUID, Error?)] = await withTaskGroup(of: (UUID, Error?).self) { group in
                for track in dirtyTracks {
                    group.addTask {
                        do {
                            try AudioTagEngine.saveTrack(
                                metadata: track.draft,
                                changedFields: track.modifiedFields,
                                format: track.format,
                                to: track.url
                            )
                            return (track.id, nil)
                        } catch {
                            return (track.id, error)
                        }
                    }
                }
                var collected: [(UUID, Error?)] = []
                for await item in group {
                    collected.append(item)
                }
                return collected
            }

            await MainActor.run {
                var savedCount = 0
                var errorCount = 0
                let now = Date()

                for (id, error) in results {
                    guard let idx = self.tracks.firstIndex(where: { $0.id == id }) else { continue }
                    if let error {
                        self.tracks[idx].saveError = error.localizedDescription
                        errorCount += 1
                    } else {
                        self.tracks[idx].original = self.tracks[idx].draft
                        self.tracks[idx].saveError = nil
                        self.tracks[idx].lastSavedDate = now
                        savedCount += 1
                    }
                }

                self.isSaving = false
                let elapsed = Date().timeIntervalSince(startTime)
                if errorCount > 0 {
                    self.showToast(String(localized: "Saved: \(savedCount), errors: \(errorCount)", comment: "Toast when saving completed with some errors"), isError: true)
                } else {
                    let elapsedText = String(format: "%.2f", elapsed)
                    self.showToast(String(localized: "Saved \(savedCount) tracks in \(elapsedText) s", comment: "Toast after saving modified tracks"))
                }
            }
        }
    }
}
