import SwiftUI

public struct FetchLyricsSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("tagcraft.lyrics.destination") private var destination: LyricsDestination = .tags
    @AppStorage("tagcraft.lyrics.preference") private var preference: LyricsPreference = .preferSynced
    @State private var overwrite = false
    @State private var onlySelected = false
    @State private var model = LyricsFetchModel()
    @State private var openRowID: UUID?
    @State private var showEndpoint = false

    public var body: some View {
        let hasSelection = !store.selectedIDs.isEmpty
        let targets = onlySelected && hasSelection ? store.selectedTracks : store.tracks

        VStack(alignment: .leading, spacing: 12) {
            header(hasSelection: hasSelection)
            options
            Divider().opacity(0.5)
            results
            footer(targets: targets)
        }
        .padding(18)
        .frame(minWidth: 720)
        .onAppear { onlySelected = store.selectedIDs.count > 1 }
        .onDisappear { model.stop() }
        // Results belong to the options they were found with
        .onChange(of: destination) { model.reset() }
        .onChange(of: preference) { model.reset() }
        .onChange(of: overwrite) { model.reset() }
        .onChange(of: onlySelected) { model.reset() }
        .onChange(of: store.lyricsSources.signature) { model.reset() }
    }

    // MARK: - Header and options

    private func header(hasSelection: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Fetch Lyrics", comment: "Sheet title for finding lyrics")
                    .font(.system(size: 16, weight: .semibold))
                Text("Search lyrics services and check the results. Tags change on disk only after you Save.", comment: "Subtitle in Fetch Lyrics sheet")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if hasSelection {
                Picker("", selection: $onlySelected) {
                    Text(String(localized: "Selected (\(store.selectedIDs.count))", comment: "Scope option for selected tracks")).tag(true)
                    Text(String(localized: "All (\(store.tracks.count))", comment: "Scope option for all tracks")).tag(false)
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                .disabled(model.isRunning)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $destination) {
                ForEach(LyricsDestination.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            HStack(spacing: 16) {
                Picker(String(localized: "Format:", comment: "Export format picker label"), selection: $preference) {
                    ForEach(LyricsPreference.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize()
                Toggle(isOn: $overwrite) {
                    Text("Overwrite existing lyrics / .lrc", comment: "Option in Fetch Lyrics sheet")
                }
                .toggleStyle(.checkbox)
            }
            .font(.system(size: 12))

            HStack(spacing: 14) {
                Text("Sources:", comment: "Label before the switches of lyrics services")
                    .foregroundStyle(.secondary)
                LyricsSourceToggles(sources: $store.lyricsSources)
                Spacer()
                Button(String(localized: "Custom URL…", comment: "Button that opens the address field of a lyrics server")) {
                    showEndpoint = true
                }
                .popover(isPresented: $showEndpoint, arrowEdge: .bottom) {
                    LyricsEndpointField(text: $store.lyricsSources.customURL)
                        .frame(width: 320)
                        .padding(14)
                }
            }
            .font(.system(size: 12))
        }
        .disabled(model.isRunning)
    }

    // MARK: - Results

    private var results: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(model.rows) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        rowHeader(row)
                        if openRowID == row.id { details(row) }
                    }
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                }
            }
        }
        .frame(height: 330)
        .overlay {
            if model.rows.isEmpty {
                Text("Click a track in the results to read its lyrics or pick another version.", comment: "Hint in the empty Fetch Lyrics sheet")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func rowHeader(_ row: LyricsFetchModel.Row) -> some View {
        Button {
            openRowID = openRowID == row.id ? nil : row.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: openRowID == row.id ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.query.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(row.query.artist).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let source = row.source { sourceBadge(source) }
                statusBadge(row.status)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusBadge(_ status: LyricsFetchModel.Status) -> some View {
        switch status {
        case .waiting:
            EmptyView()
        case .searching:
            ProgressView().controlSize(.small)
        case .found(.synced):
            badge(syncedLabel, color: TC.success, background: TC.successSoft)
        case .found(.plain):
            badge(plainLabel, color: TC.accent, background: TC.accentSoft)
        case .found(.instrumental):
            badge(instrumentalLabel, color: .secondary, background: TC.surfaceSubtle)
        case .found(.notFound):
            badge(String(localized: "Not Found", comment: "Row status when online lookup found no match"), color: TC.warning, background: TC.warningSoft)
        case .skipped:
            badge(String(localized: "Skipped", comment: "Lyrics status: the track already has lyrics"), color: .secondary, background: TC.surfaceSubtle)
        case .failed:
            badge(String(localized: "Error", comment: "Row status when an error occurred"), color: TC.danger, background: TC.danger.opacity(0.11))
        }
    }

    private func sourceBadge(_ source: String) -> some View {
        badge(LyricsSources.displayName(source), color: .secondary, background: TC.surfaceSubtle)
    }

    private var syncedLabel: String { String(localized: "Synced", comment: "Lyrics status: text with timestamps") }
    private var plainLabel: String { String(localized: "Plain", comment: "Lyrics status: text without timestamps") }
    private var instrumentalLabel: String { String(localized: "Instrumental", comment: "Lyrics status: music without lyrics") }

    private func badge(_ text: String, color: Color, background: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
    }

    @ViewBuilder
    private func details(_ row: LyricsFetchModel.Row) -> some View {
        switch row.status {
        case .waiting, .searching:
            EmptyView()
        case .skipped:
            note(String(localized: "This track already has lyrics", comment: "Explains why a track was skipped in Fetch Lyrics sheet"))
            if !row.existing.isEmpty { lyricsText(row.existing) }
        case .failed(let message):
            note(message)
            alternatives(row)
        case .found(let result):
            if let text = result.text {
                lyricsText(text)
            } else if result == .instrumental {
                note(String(localized: "Instrumental — no lyrics", comment: "Shown for music without lyrics"))
            }
            alternatives(row)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
    }

    private func lyricsText(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(size: 11.5))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(height: 150)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))
    }

    @ViewBuilder
    private func alternatives(_ row: LyricsFetchModel.Row) -> some View {
        if row.candidates.count > 1 || row.hasLoadedMore {
            if row.candidates.isEmpty {
                note(String(localized: "No other results", comment: "Fetch Lyrics sheet: the search returned nothing else"))
            }
            ForEach(row.candidates) { candidateButton($0, row: row) }
        }
        if !row.hasLoadedMore {
            Button(String(localized: "Show Other Results", comment: "Button in Fetch Lyrics sheet to list other versions")) {
                Task { await model.loadMore(for: row.id) }
            }
            .buttonStyle(PillButtonStyle(prominent: false))
            .disabled(row.isLoadingMore)
        }
    }

    private func candidateButton(_ candidate: LyricsCandidate, row: LyricsFetchModel.Row) -> some View {
        let result = LyricsResult(candidate, preference: model.preference)
        return Button {
            model.choose(candidate, for: row.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: row.selectedID == candidate.id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(row.selectedID == candidate.id ? TC.accent : .secondary)
                Text([candidate.artist, candidate.title, candidate.album].filter { !$0.isEmpty }.joined(separator: " — "))
                    .lineLimit(1)
                Spacer()
                if let duration = candidate.duration {
                    Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                sourceBadge(candidate.source)
                statusBadge(.found(result))
            }
            .font(.system(size: 11.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(result == .notFound)
    }

    // MARK: - Footer

    private func footer(targets: [AudioTrack]) -> some View {
        let forTags = model.lyricsForTags
        let forFiles = model.lyricsForSidecars

        return HStack(spacing: 8) {
            if !model.rows.isEmpty {
                if model.isRunning {
                    ProgressView(value: Double(model.finishedCount), total: Double(model.rows.count))
                        .frame(width: 90)
                }
                Text("Checked: \(model.finishedCount) of \(model.rows.count), found: \(model.foundCount)", comment: "Progress in Fetch Lyrics sheet")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(String(localized: "Done", comment: "Button to close a sheet")) { dismiss() }
                .buttonStyle(PillButtonStyle(prominent: false))
                .keyboardShortcut(.cancelAction)

            if model.isRunning {
                Button(String(localized: "Stop search", comment: "Button to stop the running search")) { model.stop() }
                    .buttonStyle(PillButtonStyle(prominent: false))
            } else {
                Button(String(localized: "Find Lyrics", comment: "Button that starts the search in Fetch Lyrics sheet")) {
                    openRowID = nil
                    model.start(
                        tracks: targets, destination: destination, preference: preference, overwrite: overwrite,
                        sources: store.lyricsSources
                    )
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: forTags.isEmpty && forFiles.isEmpty))
                .disabled(targets.isEmpty || store.lyricsSources.providers().isEmpty)
            }

            if destination.includesSidecar {
                Button(String(localized: "Save .lrc Files (\(forFiles.count))", comment: "Button that writes lyrics files next to the tracks")) {
                    Task { model.markSaved(await store.saveLyricsFiles(forFiles, overwrite: overwrite)) }
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: !forFiles.isEmpty))
                .disabled(forFiles.isEmpty || model.isRunning || store.isFileOperationInProgress)
            }
            if destination.includesTags {
                Button(String(localized: "Add to Tags (\(forTags.count))", comment: "Button that adds fetched lyrics to the unsaved tag changes")) {
                    store.stageLyrics(forTags, overwrite: overwrite, replaceable: model.stagedTexts)
                    model.markStaged(forTags)
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: !forTags.isEmpty))
                .disabled(forTags.isEmpty || model.isRunning)
            }
        }
    }
}
