import Foundation
import Observation

public enum LyricsDestination: String, CaseIterable, Identifiable, Sendable {
    case tags
    case sidecar
    case both

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .tags: return String(localized: "Embed in audio tags", comment: "Where to put fetched lyrics")
        case .sidecar: return String(localized: "Save .lrc next to file", comment: "Where to put fetched lyrics")
        case .both: return String(localized: "Both", comment: "Where to put fetched lyrics: tags and .lrc files")
        }
    }

    public var includesTags: Bool { self != .sidecar }
    public var includesSidecar: Bool { self != .tags }
}

/// State of the Fetch Lyrics sheet. Nothing here changes tags or files; the sheet hands the results to `AppStore`.
@Observable
@MainActor
public final class LyricsFetchModel {
    public enum Status: Equatable, Sendable {
        case waiting
        case searching
        case found(LyricsResult)
        case skipped
        case failed(String)
    }

    public struct Row: Identifiable, Sendable {
        public let id: UUID
        public let fileURL: URL
        public let query: LyricsQuery
        /// Lyrics in the tags when the search started
        public let existing: String
        public var status: Status = .waiting
        public var candidates: [LyricsCandidate] = []
        public var selectedID: String?
        /// Whether the tags / the `.lrc` file may still take the result
        public var wantsTags = false
        public var wantsSidecar = false
        /// What this sheet already put into the tags; another choice may replace it
        public var stagedText: String?
        public var isSidecarSaved = false
        public var isLoadingMore = false
        public var hasLoadedMore = false

        public var text: String? {
            if case .found(let result) = status { return result.text }
            return nil
        }

        /// Which service the shown result came from
        public var source: String? {
            guard case .found = status else { return nil }
            return candidates.first { $0.id == selectedID }?.source
        }
    }

    public private(set) var rows: [Row] = []
    public private(set) var isRunning = false
    public private(set) var preference: LyricsPreference = .preferSynced
    private var overwrite = false

    /// Replaces the sources of the settings, for tests
    private let fixedFinder: LyricsFinder?
    private var finder = LyricsFinder(providers: [])
    private var task: Task<Void, Never>?
    private var runID = UUID()

    public init(finder: LyricsFinder? = nil) {
        fixedFinder = finder
    }

    public var finishedCount: Int {
        rows.reduce(0) { $0 + ($1.status == .waiting || $1.status == .searching ? 0 : 1) }
    }

    public var foundCount: Int { rows.reduce(0) { $0 + ($1.text == nil ? 0 : 1) } }

    public var lyricsForTags: [UUID: String] {
        Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            row.wantsTags ? row.text.map { (row.id, $0) } : nil
        })
    }

    public var lyricsForSidecars: [UUID: String] {
        Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            row.wantsSidecar ? row.text.map { (row.id, $0) } : nil
        })
    }

    // MARK: - Search

    public func start(
        tracks: [AudioTrack], destination: LyricsDestination, preference: LyricsPreference, overwrite: Bool,
        sources: LyricsSources = LyricsSources()
    ) {
        finder = fixedFinder ?? LyricsFinder(providers: sources.providers())
        task?.cancel()
        let run = UUID()
        runID = run
        self.preference = preference
        self.overwrite = overwrite
        rows = tracks.map {
            Row(id: $0.id, fileURL: $0.url, query: LyricsQuery(track: $0), existing: $0.draft.lyrics)
        }
        guard !rows.isEmpty else { return }
        isRunning = true

        let jobs = rows
        let finder = finder
        task = Task {
            _ = await AppStore.runBounded(jobs, limit: 4) { job in
                guard !Task.isCancelled else { return }
                let wantsTags = destination.includesTags && (overwrite || job.existing.isEmpty)
                let wantsSidecar = destination.includesSidecar
                    && (overwrite || !LyricsSidecar.exists(for: job.fileURL))
                guard wantsTags || wantsSidecar else {
                    await self.update(job.id, run: run) { $0.status = .skipped }
                    return
                }
                await self.update(job.id, run: run) {
                    $0.status = .searching
                    $0.wantsTags = wantsTags
                    $0.wantsSidecar = wantsSidecar
                }
                do {
                    let match = try await finder.find(job.query, preference: preference)
                    await self.update(job.id, run: run) {
                        $0.status = .found(match.result)
                        $0.candidates = match.candidates
                        $0.selectedID = match.selectedID
                    }
                } catch {
                    let message = error.localizedDescription
                    guard !(error is CancellationError) else { return }
                    await self.update(job.id, run: run) { $0.status = .failed(message) }
                }
            }
            if self.runID == run { self.isRunning = false }
        }
    }

    /// Keeps what was found so far
    public func stop() {
        task?.cancel()
        task = nil
        runID = UUID()
        isRunning = false
        rows.removeAll { $0.status == .waiting || $0.status == .searching }
    }

    public func reset() {
        stop()
        rows = []
    }

    private func update(_ id: UUID, run: UUID, _ change: (inout Row) -> Void) {
        guard runID == run, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        change(&rows[index])
    }

    // MARK: - Choosing another result

    public func loadMore(for id: UUID) async {
        guard let row = rows.first(where: { $0.id == id }), !row.isLoadingMore else { return }
        let run = runID
        update(id, run: run) { $0.isLoadingMore = true }
        do {
            let found = try await finder.alternatives(for: row.query, preference: preference)
            update(id, run: run) {
                let known = Set($0.candidates.map(\.id))
                $0.candidates += found.filter { !known.contains($0.id) }
                $0.hasLoadedMore = true
                $0.isLoadingMore = false
            }
        } catch {
            update(id, run: run) {
                if $0.text == nil { $0.status = .failed(error.localizedDescription) }
                $0.isLoadingMore = false
            }
        }
    }

    public func choose(_ candidate: LyricsCandidate, for id: UUID) {
        update(id, run: runID) {
            $0.status = .found(LyricsResult(candidate, preference: preference))
            $0.selectedID = candidate.id
            if $0.stagedText != nil { $0.wantsTags = true }
            if $0.isSidecarSaved && overwrite { $0.wantsSidecar = true }
        }
    }

    // MARK: - After saving

    public var stagedTexts: [UUID: String] {
        Dictionary(uniqueKeysWithValues: rows.compactMap { row in row.stagedText.map { (row.id, $0) } })
    }

    public func markStaged(_ lyrics: [UUID: String]) {
        for index in rows.indices {
            guard let text = lyrics[rows[index].id] else { continue }
            rows[index].wantsTags = false
            rows[index].stagedText = text
        }
    }

    public func markSaved(_ ids: Set<UUID>) {
        for index in rows.indices where ids.contains(rows[index].id) {
            rows[index].wantsSidecar = false
            rows[index].isSidecarSaved = true
        }
    }
}
