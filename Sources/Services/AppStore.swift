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

public enum FileOperationKind: Equatable, Sendable {
    case importing
    case saving
    case organizing
    case renaming
    case savingLyrics

    public var blocksClose: Bool {
        switch self {
        case .importing: return false
        case .saving, .organizing, .renaming, .savingLyrics: return true
        }
    }
}

public enum OrganizeTab: Equatable, Sendable {
    case files
    case folders
}

public enum CloseGuardAction: Equatable, Sendable {
    case allow
    case blockBusy
    case promptUnsaved(Int)
}

public enum PostSaveAction: Equatable, Sendable {
    case proceed
    case reprompt(Int)
    case blockBusy
    case abort
}

public enum UnsavedChangesChoice: Equatable, Sendable {
    case save
    case discard
    case cancel
}

public enum UnsavedPromptContext: Equatable, Sendable {
    case closeWindow
    case quitApp
    case clearList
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
    private var autoTagRunID: UUID? = nil

    /// Newest search or candidate choice of every track. An answer of an older one, or one that
    /// arrives after Stop, is ignored.
    private var lookupRuns: [UUID: UUID] = [:]
    /// Tags before the search and the tags the search has set; everything else was typed by the user
    private var lookupSnapshots: [UUID: (initial: AudioMetadata, lastApplied: AudioMetadata)] = [:]

    /// Files read or written at the same time
    nonisolated private static let fileJobs = 6
    /// Tracks added to the list at once during an import
    nonisolated private static let importPortion = 40

    // Shared file-operation lock (Save, Move/Organize, Rename, Import)
    public private(set) var activeFileOperation: FileOperationKind? = nil
    public var isFileOperationInProgress: Bool { activeFileOperation != nil }
    public var isImporting: Bool { activeFileOperation == .importing }
    public var isSaving: Bool { activeFileOperation == .saving }
    public var isOrganizing: Bool { activeFileOperation == .organizing }
    public var isRenaming: Bool { activeFileOperation == .renaming }
    private var pendingImportURLs: [URL] = []
    private var importWaiters: [CheckedContinuation<Void, Never>] = []

    // Folders explicitly opened by the user (protected from empty-folder pruning)
    public private(set) var openedFolders: [URL] = []

    public var toast: ToastMessage? = nil
    private var toastDismissTask: Task<Void, Never>? = nil

    // Sheet toggles
    public var showInspector: Bool = true
    public var showCoverGallery: Bool = false
    public var showFilenameToTagsSheet: Bool = false
    public var showRenameFilesSheet: Bool = false
    public var showFindReplaceSheet: Bool = false
    public var showOrganizeFilesSheet: Bool = false
    public var organizeTab: OrganizeTab = .files
    public var showExportTracklistSheet: Bool = false
    public var showFetchLyricsSheet: Bool = false
    public var showImportURLSheet: Bool = false
    public var lyricsSources = LyricsSources.load() {
        didSet { lyricsSources.save() }
    }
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

    // MARK: - Shared File Operation Lock & Close Guard

    @discardableResult
    public func beginFileOperation(_ kind: FileOperationKind) -> Bool {
        guard activeFileOperation == nil else { return false }
        activeFileOperation = kind
        return true
    }

    public func endFileOperation(_ kind: FileOperationKind) {
        if activeFileOperation == kind {
            activeFileOperation = nil
        }
    }

    public func evaluateCloseGuard() -> CloseGuardAction {
        if let op = activeFileOperation, op.blocksClose { return .blockBusy }
        let count = modifiedCount
        if count > 0 { return .promptUnsaved(count) }
        return .allow
    }

    public func evaluatePostSaveAction(saveSucceeded: Bool) -> PostSaveAction {
        guard saveSucceeded else { return .abort }
        switch evaluateCloseGuard() {
        case .allow: return .proceed
        case .blockBusy: return .blockBusy
        case .promptUnsaved(let count): return .reprompt(count)
        }
    }

    public func discardUnsavedChangesSilently() {
        for idx in tracks.indices where tracks[idx].hasChanges {
            tracks[idx].draft = tracks[idx].original
            tracks[idx].status = .idle
            tracks[idx].selectedCandidateID = nil
        }
    }

    public func presentUnsavedChangesAlert(
        count: Int,
        context: UnsavedPromptContext
    ) -> UnsavedChangesChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch context {
        case .closeWindow:
            alert.messageText = String(localized: "Save changes before closing?", comment: "Alert title when closing window with unsaved tag edits")
        case .quitApp:
            alert.messageText = String(localized: "Save changes before quitting?", comment: "Alert title when quitting TagCraft with unsaved tag edits")
        case .clearList:
            alert.messageText = String(localized: "Save changes before clearing the list?", comment: "Alert title when clearing track list with unsaved tag edits")
        }
        alert.informativeText = count == 1
            ? String(localized: "You have unsaved tag changes in 1 track. If you discard them, those edits will be lost.", comment: "Alert body for 1 unsaved track")
            : String(localized: "You have unsaved tag changes in \(count) tracks. If you discard them, those edits will be lost.", comment: "Alert body for multiple unsaved tracks")
        alert.addButton(withTitle: String(localized: "Save", comment: "Save button in unsaved changes confirmation alert"))
        let discardButton = alert.addButton(withTitle: String(localized: "Discard", comment: "Discard button in unsaved changes confirmation alert"))
        discardButton.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Cancel button in unsaved changes confirmation alert"))

        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    public func presentBusyFileOperationAlert() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(localized: "File operation in progress", comment: "Alert title when trying to close while saving or moving files")
        alert.informativeText = String(localized: "Wait for the current file operation to finish before closing TagCraft.", comment: "Alert body when closing is blocked by active file operation")
        alert.addButton(withTitle: String(localized: "OK", comment: "Dismiss button"))
        alert.runModal()
    }

    public func requestClearAllTracks() {
        switch evaluateCloseGuard() {
        case .blockBusy:
            showToast(String(localized: "Wait for the current file operation to finish first", comment: "Toast when clear list is blocked by active file operation"), isError: true)
        case .allow:
            clearAllTracks()
        case .promptUnsaved(let count):
            switch presentUnsavedChangesAlert(count: count, context: .clearList) {
            case .cancel:
                break
            case .discard:
                clearAllTracks()
            case .save:
                Task {
                    while true {
                        let ok = await self.saveAllModifiedAsync()
                        switch self.evaluatePostSaveAction(saveSucceeded: ok) {
                        case .proceed:
                            self.clearAllTracks()
                            return
                        case .abort:
                            return
                        case .blockBusy:
                            self.showToast(String(localized: "Wait for the current file operation to finish first", comment: "Toast when clear list is blocked by active file operation"), isError: true)
                            return
                        case .reprompt(let remaining):
                            switch self.presentUnsavedChangesAlert(count: remaining, context: .clearList) {
                            case .cancel:
                                return
                            case .discard:
                                self.clearAllTracks()
                                return
                            case .save:
                                continue
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - File Import (Files & Recursive Folders)

    public func presentOpenPanel(foldersOnly: Bool = false) {
        guard !isFileOperationInProgress else { return }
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
        if activeFileOperation == .importing {
            pendingImportURLs.append(contentsOf: urls)
            await withCheckedContinuation { continuation in
                importWaiters.append(continuation)
            }
            return
        }
        guard beginFileOperation(.importing) else {
            showToast(String(localized: "Another file operation is already in progress", comment: "Toast when file operation is blocked by another active operation"), isError: true)
            return
        }
        defer {
            endFileOperation(.importing)
            let waiters = importWaiters
            importWaiters.removeAll()
            for waiter in waiters {
                waiter.resume()
            }
        }

        let fm = FileManager.default
        var batch = urls
        var totalLoaded = 0
        var totalUnreadable = 0
        var hadDuplicates = false
        var hadNoSupported = false

        while !batch.isEmpty {
            var knownFolderKeys = Set(openedFolders.map { $0.standardizedFileURL.path.lowercased() })
            for url in batch {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let normalized = url.standardizedFileURL
                    let key = normalized.path.lowercased()
                    if knownFolderKeys.insert(key).inserted {
                        openedFolders.append(normalized)
                    }
                }
            }

            let existingURLs = tracks.map(\.url)
            let currentBatch = batch
            let (foundAny, newURLs): (Bool, [URL]) = await Task.detached(priority: .userInitiated) {
                let discovered = Self.collectAudioFiles(from: currentBatch)
                // The same file can come twice: as itself, inside a dropped folder or through a link
                var seen = Set(existingURLs.map(Self.fileKey))
                return (!discovered.isEmpty, discovered.filter { seen.insert(Self.fileKey($0)).inserted })
            }.value

            if newURLs.isEmpty {
                if foundAny {
                    hadDuplicates = true
                } else {
                    hadNoSupported = true
                }
            } else {
                for start in stride(from: 0, to: newURLs.count, by: Self.importPortion) {
                    let portion = Array(newURLs[start..<min(start + Self.importPortion, newURLs.count)])
                    let loaded = await Self.runBounded(portion) { url in
                        try? await AudioTagEngine.loadTrack(from: url)
                    }.compactMap { $0 }
                    totalUnreadable += portion.count - loaded.count
                    tracks.append(contentsOf: loaded)
                    totalLoaded += loaded.count
                    if selectedIDs.isEmpty, let first = loaded.first {
                        selectedIDs = [first.id]
                        lastClickedID = first.id
                    }
                }
            }

            if pendingImportURLs.isEmpty {
                break
            }
            batch = pendingImportURLs
            pendingImportURLs.removeAll()
        }

        if totalUnreadable > 0 {
            showToast(String(localized: "Added: \(totalLoaded), could not read: \(totalUnreadable)", comment: "Toast after an import in which some files could not be read"), isError: true)
        } else if totalLoaded > 0 {
            showToast(String(localized: "Added \(totalLoaded) tracks", comment: "Toast after importing audio tracks"))
        } else if hadDuplicates {
            showToast(String(localized: "These files are already in the list", comment: "Toast when imported files are duplicates"))
        } else if hadNoSupported {
            showToast(String(localized: "No supported audio files found", comment: "Toast when no supported audio files were found"), isError: true)
        }
    }

    private nonisolated static func fileKey(_ url: URL) -> String {
        // `canonicalPath` has the real letter case but does not follow a link at the end
        let target = url.resolvingSymlinksInPath()
        return (try? target.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? target.path
    }

    /// Runs `work` on all items with at most `fileJobs` at once and keeps the order of the items
    nonisolated static func runBounded<T: Sendable, R: Sendable>(
        _ items: [T],
        limit: Int = fileJobs,
        work: @escaping @Sendable (T) async -> R
    ) async -> [R] {
        await withTaskGroup(of: (Int, R).self) { group in
            var results = [R?](repeating: nil, count: items.count)
            var next = 0
            func addNext() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                next += 1
                group.addTask { (index, await work(item)) }
            }
            for _ in 0..<limit { addNext() }
            while let (index, result) = await group.next() {
                results[index] = result
                addNext()
            }
            return results.compactMap { $0 }
        }
    }

    nonisolated static func collectAudioFiles(from urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
                    options: [.skipsPackageDescendants]
                ) {
                    var folderFiles: [URL] = []
                    for case let fileURL as URL in enumerator {
                        if (try? fileURL.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true {
                            AtomicFileWriter.removeStaleTempFile(at: fileURL)
                            enumerator.skipDescendants()
                            continue
                        }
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
        for id in selectedIDs { forgetLookup(of: id) }
        selectedIDs.removeAll()
    }

    public func clearAllTracks() {
        cancelAutoTagging()
        player.stop()
        tracks.removeAll()
        lookupRuns.removeAll()
        lookupSnapshots.removeAll()
        selectedIDs.removeAll()
        lastClickedID = nil
        openedFolders.removeAll()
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
        let runID = UUID()
        autoTagRunID = runID
        beginBatchLookupSnapshots(for: targets)
        for track in targets { lookupRuns[track.id] = runID }
        let startTime = Date()

        autoTagTask = Task {
            await BatchAutoTagger.lookupBatch(
                tracks: targets,
                options: options,
                onTrackStart: { [weak self] id in
                    await MainActor.run {
                        guard let self, self.isCurrentLookup(runID, for: id),
                              let idx = self.tracks.firstIndex(where: { $0.id == id }) else { return }
                        self.tracks[idx].status = .searching
                    }
                },
                onTrackComplete: { [weak self] result in
                    await MainActor.run {
                        guard let self, self.autoTagRunID == runID else { return }
                        guard self.isCurrentLookup(runID, for: result.trackID) else {
                            self.autoTagCompleted += 1
                            return
                        }
                        self.applyLookupResult(result, options: options, preserveUserEditsFromBatch: true)
                    }
                },
                onConsensusUpdate: { [weak self] result in
                    await MainActor.run {
                        guard let self, self.isCurrentLookup(runID, for: result.trackID) else { return }
                        self.applyConsensusUpdate(result, options: options)
                    }
                }
            )

            await MainActor.run {
                // Stopped, or replaced by a newer run that owns the progress now
                guard self.autoTagRunID == runID else { return }
                self.finishAutoTagRun(runID)
                let elapsedText = String(format: "%.1f", Date().timeIntervalSince(startTime))
                self.showToast(
                    String(localized: "Found \(self.autoTagFound) of \(self.autoTagTotal) tracks in \(elapsedText) s", comment: "Toast summary after batch auto-tagging completes")
                )
            }
        }
    }

    public func cancelAutoTagging() {
        guard let runID = autoTagRunID else { return }
        autoTagTask?.cancel()
        finishAutoTagRun(runID)
        showToast(String(localized: "Search stopped", comment: "Toast when user cancels batch search"))
    }

    private func finishAutoTagRun(_ runID: UUID) {
        autoTagRunID = nil
        autoTagTask = nil
        isAutoTagging = false
        for (trackID, run) in lookupRuns where run == runID { endLookup(runID, for: trackID) }
    }

    internal func isCurrentLookup(_ runID: UUID, for trackID: UUID) -> Bool {
        lookupRuns[trackID] == runID
    }

    /// Starts a search or a candidate choice for one track; answers of earlier ones are ignored from now on
    internal func beginLookup(for trackID: UUID) -> UUID {
        let runID = UUID()
        lookupRuns[trackID] = runID
        return runID
    }

    /// Nothing may stay "searching" when its search is over
    private func endLookup(_ runID: UUID, for trackID: UUID) {
        guard isCurrentLookup(runID, for: trackID) else { return }
        lookupRuns[trackID] = nil
        if let idx = tracks.firstIndex(where: { $0.id == trackID }), tracks[idx].status.isSearching {
            tracks[idx].status = .idle
        }
    }

    private func forgetLookup(of trackID: UUID) {
        lookupRuns[trackID] = nil
        lookupSnapshots[trackID] = nil
    }

    public func lookupSingleTrack(id: UUID, customQuery: String? = nil) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let track = tracks[idx]
        let options = effectiveAutoTagOptions()
        let runID = beginLookup(for: id)
        beginBatchLookupSnapshots(for: [track])
        tracks[idx].status = .searching

        Task {
            let result = await BatchAutoTagger.lookupSingle(track: track, options: options, customQuery: customQuery)
            guard self.isCurrentLookup(runID, for: id) else { return }
            self.applyLookupResult(result, options: options, incrementCounters: false, preserveUserEditsFromBatch: true)
            self.endLookup(runID, for: id)
            if result.bestCandidate != nil {
                self.showToast(String(localized: "Tags and cover art updated", comment: "Toast after single track lookup succeeds"))
            } else {
                self.showToast(String(localized: "No matches found — try refining the query", comment: "Toast when single track lookup finds nothing"), isError: true)
            }
        }
    }

    public func lookupFingerprintTrack(id: UUID) {
        guard let idx = tracks.firstIndex(where: { $0.id == id }) else { return }
        let track = tracks[idx]
        let options = effectiveAutoTagOptions()
        let runID = beginLookup(for: id)
        beginBatchLookupSnapshots(for: [track])
        tracks[idx].status = .searching

        Task {
            let result = await BatchAutoTagger.lookupFingerprint(track: track, options: options)
            guard self.isCurrentLookup(runID, for: id) else { return }
            self.applyLookupResult(result, options: options, incrementCounters: false, preserveUserEditsFromBatch: true)
            self.endLookup(runID, for: id)
            if result.bestCandidate != nil {
                self.showToast(String(localized: "Fingerprint match applied", comment: "Toast after AcoustID fingerprint lookup succeeds"))
            } else if let err = result.errorMessage {
                self.showToast(err, isError: true)
            } else {
                self.showToast(String(localized: "No AcoustID fingerprint match found", comment: "Toast when AcoustID lookup finds no matching recording"), isError: true)
            }
        }
    }

    internal func beginBatchLookupSnapshots(for targetTracks: [AudioTrack]) {
        for track in targetTracks { lookupSnapshots[track.id] = (track.draft, track.draft) }
    }

    internal func applyLookupResult(
        _ result: TrackLookupResult,
        options: AutoTagOptions,
        incrementCounters: Bool = true,
        preserveUserEditsFromBatch: Bool = false
    ) {
        guard let idx = tracks.firstIndex(where: { $0.id == result.trackID }) else { return }
        if incrementCounters {
            autoTagCompleted += 1
        }
        tracks[idx].candidates = result.allCandidates

        if let best = result.bestCandidate, let enriched = result.enrichedMetadata {
            if preserveUserEditsFromBatch,
               let (initial, lastApplied) = lookupSnapshots[result.trackID] {
                let merged = AudioMetadata.mergedPreservingUserEdits(
                    initial: initial,
                    lastApplied: lastApplied,
                    current: tracks[idx].draft,
                    incoming: enriched,
                    overwriteExisting: options.overwriteExistingTags,
                    includeArtwork: options.fetchArtwork
                )
                tracks[idx].draft = merged.merged
                lookupSnapshots[result.trackID] = (initial, merged.nextLastApplied)
            } else {
                tracks[idx].draft = tracks[idx].draft.merged(
                    with: enriched,
                    overwriteExisting: options.overwriteExistingTags,
                    includeArtwork: options.fetchArtwork
                )
            }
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

    internal func applyConsensusUpdate(
        _ result: TrackLookupResult,
        options: AutoTagOptions
    ) {
        guard let idx = tracks.firstIndex(where: { $0.id == result.trackID }) else { return }
        let wasMatched = tracks[idx].status.isMatched
        tracks[idx].candidates = result.allCandidates

        if let best = result.bestCandidate, let enriched = result.enrichedMetadata {
            let draft = tracks[idx].draft
            let (initial, lastApplied) = lookupSnapshots[result.trackID] ?? (draft, draft)
            let merged = AudioMetadata.mergedPreservingUserEdits(
                initial: initial,
                lastApplied: lastApplied,
                current: tracks[idx].draft,
                incoming: enriched,
                overwriteExisting: options.overwriteExistingTags,
                includeArtwork: options.fetchArtwork
            )
            tracks[idx].draft = merged.merged
            lookupSnapshots[result.trackID] = (initial, merged.nextLastApplied)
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
        let runID = beginLookup(for: trackID)
        tracks[idx].selectedCandidateID = candidate.id
        tracks[idx].status = .matched(confidence: candidate.score, source: candidate.source)

        Task {
            let enriched = await BatchAutoTagger.buildEnrichedMetadata(
                for: candidate,
                allCandidates: allCandidates,
                fetchArtwork: true
            )
            self.applyCandidate(enriched, run: runID, to: trackID)
        }
    }

    /// Replaces the tags of the previous candidate; values from before the search and manual edits stay
    internal func applyCandidate(_ enriched: AudioMetadata, run runID: UUID, to trackID: UUID) {
        guard isCurrentLookup(runID, for: trackID),
              let idx = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        let draft = tracks[idx].draft
        let (initial, lastApplied) = lookupSnapshots[trackID] ?? (draft, draft)
        let merged = AudioMetadata.mergedPreservingUserEdits(
            initial: initial,
            lastApplied: lastApplied,
            current: draft,
            incoming: enriched,
            overwriteExisting: true,
            includeArtwork: true
        )
        tracks[idx].draft = merged.merged
        lookupSnapshots[trackID] = (initial, merged.nextLastApplied)
        lookupRuns[trackID] = nil
    }

    /// Puts an imported release into the drafts, like a search result; Save writes it
    public func stageImport(
        _ release: BandcampRelease, matches: [UUID: Int], artwork: ArtworkData?, overwrite: Bool
    ) {
        var applied = 0
        for (trackID, index) in matches where release.tracks.indices.contains(index) {
            guard let idx = tracks.firstIndex(where: { $0.id == trackID }) else { continue }
            var metadata = BandcampImport.metadata(of: release, track: index)
            metadata.artwork = artwork?.normalizedForEmbedding(maxDimension: 1200)
            let draft = tracks[idx].draft
            let (initial, lastApplied) = lookupSnapshots[trackID] ?? (draft, draft)
            let merged = AudioMetadata.mergedPreservingUserEdits(
                initial: initial,
                lastApplied: lastApplied,
                current: draft,
                incoming: metadata,
                overwriteExisting: overwrite,
                includeArtwork: metadata.artwork != nil
            )
            tracks[idx].draft = merged.merged
            lookupSnapshots[trackID] = (initial, merged.nextLastApplied)
            // A search that is still running must not replace what the user chose here
            lookupRuns[trackID] = nil
            let candidate = SearchCandidate(
                id: "bandcamp-\(release.pageURL.absoluteString)-\(index)",
                source: .bandcamp,
                metadata: metadata,
                artworkURL: release.imageURL,
                thumbnailURL: release.imageURL,
                duration: release.tracks[index].duration,
                score: 1
            )
            tracks[idx].candidates = [candidate] + tracks[idx].candidates.filter { $0.source != .bandcamp }
            tracks[idx].selectedCandidateID = candidate.id
            tracks[idx].status = .matched(confidence: 1, source: .bandcamp)
            applied += 1
        }
        showToast(String(localized: "Tracks with imported tags: \(applied)", comment: "Toast after applying tags from a link"))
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
                // Otherwise a late answer would bring the reverted values back
                forgetLookup(of: tracks[idx].id)
                count += 1
            }
        }
        if count > 0 {
            showToast(String(localized: "Reverted changes for \(count) tracks", comment: "Toast after reverting unsaved tag changes"))
        }
    }

    public func requestRevertAllTracks() {
        let count = modifiedCount
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Revert all unsaved changes?", comment: "Alert title before discarding all unsaved tag edits")
        alert.informativeText = String(localized: "All unsaved tag changes will be lost. Tracks: \(count)", comment: "Alert body before discarding all unsaved tag edits; the number is the count of affected tracks")
        let revertButton = alert.addButton(withTitle: String(localized: "Revert All Changes", comment: "Tools menu item to revert all unsaved edits"))
        revertButton.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Button to dismiss sheet without applying"))
        if alert.runModal() == .alertFirstButtonReturn {
            revertTracks()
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

    public func applyBatchFindReplace(
        _ options: BatchFindReplaceOptions,
        onlySelected: Bool,
        precomputed: BatchFindReplacePreview? = nil
    ) {
        let targetTracks = onlySelected && !selectedIDs.isEmpty ? selectedTracks : tracks
        let preview = precomputed ?? BatchFindReplaceEngine.preview(tracks: targetTracks, options: options)
        if let regexErr = preview.regexError {
            showToast(regexErr, isError: true)
            return
        }

        let byID = Dictionary(uniqueKeysWithValues: preview.affectedTracks.map { ($0.id, $0) })
        var updatedTracks = 0
        var skippedTracks = 0
        for idx in tracks.indices {
            guard let diff = byID[tracks[idx].id] else { continue }
            // The draft may have changed since the preview (Auto-Tag results, new cover art), so only
            // the previewed fields are written, and only while they still hold the previewed value
            let current = diff.fieldDiffs.filter { tracks[idx].draft.value(for: $0.field) == $0.before }
            let isComplete = current.count == diff.fieldDiffs.count
            if !isComplete { skippedTracks += 1 }
            // Half of an artist/title swap would leave the same text in both fields
            guard !current.isEmpty, isComplete || options.transform != .swapArtistTitle else { continue }
            for change in current {
                tracks[idx].draft.setValue(change.after, for: change.field)
            }
            updatedTracks += 1
        }

        if skippedTracks > 0 {
            showToast(String(localized: "Updated \(updatedTracks) tracks. \(skippedTracks) changed after the preview, so some fields were left as they are", comment: "Toast after staging find and replace when some tracks changed after the preview"), isError: true)
        } else if updatedTracks > 0 {
            showToast(String(localized: "Updated \(updatedTracks) tracks (\(preview.totalMatches) matches staged)", comment: "Toast after staging batch find and replace edits"))
        } else {
            showToast(String(localized: "No matching fields found", comment: "Toast when batch find and replace matched nothing"))
        }
    }

    // MARK: - Lyrics

    /// Puts lyrics into the drafts. Without `overwrite`, tracks that have lyrics by now are left alone,
    /// unless these are the ones in `replaceable`.
    @discardableResult
    public func stageLyrics(
        _ lyrics: [UUID: String], overwrite: Bool, replaceable: [UUID: String] = [:]
    ) -> Int {
        var staged = 0
        for idx in tracks.indices {
            guard let text = lyrics[tracks[idx].id], tracks[idx].draft.lyrics != text,
                  overwrite || tracks[idx].draft.lyrics.isEmpty
                    || tracks[idx].draft.lyrics == replaceable[tracks[idx].id]
            else { continue }
            tracks[idx].draft.lyrics = text
            staged += 1
        }
        showToast(String(localized: "Tracks with staged lyrics: \(staged)", comment: "Toast after adding fetched lyrics to the unsaved tag changes"))
        return staged
    }

    /// Writes `.lrc` files next to the tracks. Returns the tracks whose file was written.
    public func saveLyricsFiles(_ lyrics: [UUID: String], overwrite: Bool) async -> Set<UUID> {
        guard beginFileOperation(.savingLyrics) else { return [] }
        defer { endFileOperation(.savingLyrics) }

        let jobs = tracks.compactMap { track in lyrics[track.id].map { (id: track.id, url: track.url, text: $0) } }
        // One after another: "song.mp3" and "song.flac" share one "song.lrc"
        let (saved, skipped, failed) = await Task.detached {
            var saved = Set<UUID>()
            var skipped = 0
            var failed = 0
            for job in jobs {
                do {
                    switch try LyricsSidecar.write(job.text, for: job.url, overwrite: overwrite) {
                    case .saved: saved.insert(job.id)
                    case .skipped: skipped += 1
                    }
                } catch {
                    failed += 1
                }
            }
            return (saved, skipped, failed)
        }.value
        showToast(
            String(localized: "Saved .lrc files: \(saved.count), skipped: \(skipped), errors: \(failed)", comment: "Toast after saving lyrics files next to the tracks"),
            isError: failed > 0
        )
        return saved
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
        guard beginFileOperation(.organizing) else {
            showToast(String(localized: "Another file operation is already in progress", comment: "Toast when file operation is blocked by another active operation"), isError: true)
            return
        }

        if mode == .move, let playingID = player.currentTrackID,
           targetTracks.contains(where: { $0.id == playingID }) {
            player.stop()
        }

        let protectedOpenedFolders = openedFolders

        Task {
            let summary = await Task.detached(priority: .userInitiated) {
                FileOrganizerEngine.execute(
                    tracks: targetTracks,
                    destinationRoot: destinationRoot,
                    template: template,
                    mode: mode,
                    collisionPolicy: collisionPolicy,
                    removeEmptySourceFolders: removeEmptySourceFolders,
                    openedFolders: protectedOpenedFolders
                )
            }.value

            await MainActor.run {
                defer { self.endFileOperation(.organizing) }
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

    public func presentOrganizeSheet(_ tab: OrganizeTab) {
        organizeTab = tab
        showOrganizeFilesSheet = true
    }

    /// Renames the parent folders of the selected (or all) tracks where they are
    @discardableResult
    public func renameFolders(
        template: String,
        collisionPolicy: CollisionPolicy,
        onlySelected: Bool,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Task<Void, Never>? {
        guard !tracks.isEmpty else { return nil }
        guard beginFileOperation(.renaming) else {
            showToast(String(localized: "Another file operation is already in progress", comment: "Toast when file operation is blocked by another active operation"), isError: true)
            return nil
        }

        let allTracks = tracks
        let scope = onlySelected && !selectedIDs.isEmpty ? selectedIDs : nil
        let opened = openedFolders

        return Task {
            // The player must let go of its file before the folder around it gets another name
            let plan = await Task.detached(priority: .userInitiated) {
                FolderRenameEngine.preview(
                    tracks: allTracks, selectedIDs: scope, template: template,
                    collisionPolicy: collisionPolicy, homeDirectory: homeDirectory)
            }.value
            if let playingID = self.player.currentTrackID,
               let playing = allTracks.first(where: { $0.id == playingID }),
               plan.contains(where: { $0.status.willRename && FolderRenameEngine.isPath(playing.url, inside: $0.sourceURL) }) {
                self.player.stop()
            }

            let summary = await Task.detached(priority: .userInitiated) {
                FolderRenameEngine.execute(
                    tracks: allTracks,
                    selectedIDs: scope,
                    template: template,
                    collisionPolicy: collisionPolicy,
                    openedFolders: opened,
                    homeDirectory: homeDirectory
                )
            }.value

            defer { self.endFileOperation(.renaming) }
            for idx in self.tracks.indices {
                if let url = summary.trackURLs[self.tracks[idx].id] {
                    self.tracks[idx].url = url
                }
            }
            self.openedFolders = summary.openedFolders

            if summary.failedCount > 0 {
                let reason = summary.outcomes.first(where: { !$0.ok })?.error ?? ""
                self.showToast(
                    String(localized: "Renamed folders: \(summary.renamedCount), skipped: \(summary.skippedCount), failed: \(summary.failedCount)", comment: "Toast after renaming folders with some failures") + " — " + reason,
                    isError: true
                )
            } else if summary.renamedCount > 0 {
                self.showToast(String(localized: "Renamed folders: \(summary.renamedCount)", comment: "Toast after renaming folders on disk"))
            } else {
                self.showToast(String(localized: "No folders to rename", comment: "Toast when folder rename had nothing to do"))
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
            do {
                try Self.writeExportTracklist(targetTracks, format: format, to: url)
                showToast(String(localized: "Exported \(targetTracks.count) tracks to \(url.lastPathComponent)", comment: "Toast after exporting tracklist file"))
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    nonisolated public static func writeExportTracklist(_ tracks: [AudioTrack], format: TracklistExportFormat, to url: URL) throws {
        let content = TracklistExporter.exportFileContent(tracks: tracks, format: format)
        try content.write(to: url, atomically: true, encoding: .utf8)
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
        guard beginFileOperation(.renaming) else {
            showToast(String(localized: "Another file operation is already in progress", comment: "Toast when file operation is blocked by another active operation"), isError: true)
            return
        }
        defer { endFileOperation(.renaming) }

        let targets = tracks.indices.filter { !onlySelected || selectedIDs.contains(tracks[$0].id) }
        let fm = FileManager.default
        var renamed = 0
        var failed = 0

        for idx in targets {
            let oldURL = tracks[idx].url
            let newName = FilenameParser.proposedFileName(for: tracks[idx], template: template)
            guard newName != oldURL.lastPathComponent else { continue }
            var destURL = oldURL.deletingLastPathComponent().appendingPathComponent(newName)

            // Handle collision cleanly (allow case-only rename of the same file without appending "(2)")
            if fm.fileExists(atPath: destURL.path)
                && destURL.standardizedFileURL != oldURL.standardizedFileURL
                && !FileOrganizerEngine.isCaseRename(from: oldURL, to: destURL)
            {
                let base = destURL.deletingPathExtension().lastPathComponent
                let ext = destURL.pathExtension
                var suffix = 2
                while fm.fileExists(atPath: destURL.path)
                    && destURL.standardizedFileURL != oldURL.standardizedFileURL
                    && !FileOrganizerEngine.isCaseRename(from: oldURL, to: destURL)
                {
                    let candidateName = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
                    destURL = oldURL.deletingLastPathComponent().appendingPathComponent(candidateName)
                    suffix += 1
                }
            }

            if destURL.standardizedFileURL == oldURL.standardizedFileURL {
                continue
            }

            do {
                try FileOrganizerEngine.moveFile(from: oldURL, to: destURL, fileManager: fm)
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

    public static func applySaveOutcomes(
        to tracks: inout [AudioTrack],
        savedSnapshots: [UUID: AudioMetadata],
        results: [(UUID, String?)],
        now: Date = Date()
    ) -> (savedCount: Int, errorCount: Int) {
        var savedCount = 0
        var errorCount = 0

        for (id, errorMessage) in results {
            guard let idx = tracks.firstIndex(where: { $0.id == id }) else { continue }
            if let errorMessage {
                tracks[idx].saveError = errorMessage
                errorCount += 1
            } else {
                if let written = savedSnapshots[id] {
                    tracks[idx].original = written
                }
                tracks[idx].saveError = nil
                tracks[idx].lastSavedDate = now
                savedCount += 1
            }
        }
        return (savedCount, errorCount)
    }

    public func saveAllModified() {
        Task {
            _ = await saveAllModifiedAsync()
        }
    }

    @discardableResult
    public func saveAllModifiedAsync() async -> Bool {
        let dirtyTracks = tracks.filter(\.hasChanges)
        guard !dirtyTracks.isEmpty else {
            showToast(String(localized: "No unsaved changes", comment: "Toast when user triggers Save with nothing modified"))
            return true
        }
        guard beginFileOperation(.saving) else {
            showToast(String(localized: "Another file operation is already in progress", comment: "Toast when file operation is blocked by another active operation"), isError: true)
            return false
        }
        defer { endFileOperation(.saving) }

        let startTime = Date()
        let savedSnapshots = Dictionary(uniqueKeysWithValues: dirtyTracks.map { ($0.id, $0.draft) })

        // Pause playback if playing a file we're about to overwrite
        let wasPlayingID = player.currentTrackID
        if let playingID = wasPlayingID, dirtyTracks.contains(where: { $0.id == playingID }) {
            player.stop()
        }

        let results: [(UUID, String?)] = await Self.runBounded(dirtyTracks) { track in
            let snapshot = savedSnapshots[track.id] ?? track.draft
            do {
                try AudioTagEngine.saveTrack(
                    metadata: snapshot,
                    changedFields: snapshot.modifiedFields(comparedTo: track.original),
                    format: track.format,
                    to: track.url
                )
                return (track.id, nil)
            } catch {
                return (track.id, error.localizedDescription)
            }
        }

        let (savedCount, errorCount) = Self.applySaveOutcomes(
            to: &tracks,
            savedSnapshots: savedSnapshots,
            results: results,
            now: Date()
        )

        let elapsed = Date().timeIntervalSince(startTime)
        if errorCount > 0 {
            showToast(String(localized: "Saved: \(savedCount), errors: \(errorCount)", comment: "Toast when saving completed with some errors"), isError: true)
            return false
        } else {
            let elapsedText = String(format: "%.2f", elapsed)
            showToast(String(localized: "Saved \(savedCount) tracks in \(elapsedText) s", comment: "Toast after saving modified tracks"))
            return true
        }
    }
}
