import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct InspectorView: View {
    @Bindable var store: AppStore

    @State private var isArtworkDropTargeted = false
    @State private var showCustomSearchPopover = false
    @State private var customQueryText = ""
    @State private var showAllCandidates = false

    public var body: some View {
        VStack(spacing: 0) {
            if let track = store.singleSelectedTrack {
                singleTrackInspector(track)
            } else if store.selectedIDs.count > 1 {
                batchInspector(tracks: store.selectedTracks)
            } else {
                emptyInspector
            }
        }
        .frame(minWidth: 344, idealWidth: 356, maxWidth: 368)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
    }

    private var emptyInspector: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "tag")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Select a Track", comment: "Empty inspector headline when no track is selected")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Click a track to edit or select multiple with ⌘ / ⇧", comment: "Empty inspector hint for single and multi selection")
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 220)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Single Track Inspector

    private func singleTrackInspector(_ track: AudioTrack) -> some View {
        let diff = track.modifiedFields

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // HD Artwork Card with Drag & Drop
                artworkCard(
                    artwork: track.draft.artwork,
                    isModified: diff.contains(.artwork),
                    targetIDs: [track.id]
                )

                // Quick Track Actions
                HStack(spacing: 6) {
                    Button {
                        store.lookupSingleTrack(id: track.id)
                    } label: {
                        HStack(spacing: 5) {
                            if track.status.isSearching {
                                ProgressView().controlSize(.small).scaleEffect(0.7)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text("Lookup", comment: "Inspector button to search metadata for the selected track")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))

                    Button {
                        customQueryText = FilenameParser.extractQuery(for: track).searchQuery
                        showCustomSearchPopover = true
                    } label: {
                        Image(systemName: "text.magnifyingglass")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Search with a custom query", comment: "Tooltip for custom query lookup button"))
                    .popover(isPresented: $showCustomSearchPopover, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Refine Search Query", comment: "Popover header for custom track search")
                                .font(.system(size: 12.5, weight: .semibold))
                            TextField(String(localized: "Artist - Title", comment: "Placeholder for custom search query"), text: $customQueryText)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 240)
                                .onSubmit {
                                    showCustomSearchPopover = false
                                    store.lookupSingleTrack(id: track.id, customQuery: customQueryText)
                                }
                            HStack {
                                Spacer()
                                Button(String(localized: "Search", comment: "Submit button for custom search popover")) {
                                    showCustomSearchPopover = false
                                    store.lookupSingleTrack(id: track.id, customQuery: customQueryText)
                                }
                                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                            }
                        }
                        .padding(12)
                    }

                    Button {
                        store.lookupFingerprintTrack(id: track.id)
                    } label: {
                        Image(systemName: "waveform")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Fingerprint Lookup (AcoustID)", comment: "Tooltip for AcoustID fingerprint lookup button"))

                    Button {
                        store.showImportURLSheet = true
                    } label: {
                        Image(systemName: "link")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Import from URL…", comment: "Menu item to take tags from a link"))

                    if track.hasChanges {
                        Button {
                            store.revertTracks(ids: [track.id])
                        } label: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))
                        .help(String(localized: "Revert track changes", comment: "Tooltip for reverting single track edits"))
                    }

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([track.url])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Show in Finder", comment: "Tooltip to reveal file in Finder"))
                }

                // Alternative Candidates Picker (when auto-tag found multiple matches!)
                if track.candidates.count > 1 {
                    alternativeCandidatesSection(track: track)
                }

                // Editable Tag Form
                VStack(spacing: 10) {
                    tagTextField(
                        label: String(localized: "Title", comment: "Tag field label for track title"),
                        value: binding(for: track.id, field: .title),
                        original: track.original.title,
                        isModified: diff.contains(.title)
                    )
                    tagTextField(
                        label: String(localized: "Artist", comment: "Tag field label for track artist"),
                        value: binding(for: track.id, field: .artist),
                        original: track.original.artist,
                        isModified: diff.contains(.artist)
                    )
                    tagTextField(
                        label: String(localized: "Album", comment: "Tag field label for album name"),
                        value: binding(for: track.id, field: .album),
                        original: track.original.album,
                        isModified: diff.contains(.album)
                    )
                    tagTextField(
                        label: String(localized: "Album Artist", comment: "Tag field label for album artist"),
                        value: binding(for: track.id, field: .albumArtist),
                        original: track.original.albumArtist,
                        isModified: diff.contains(.albumArtist)
                    )

                    HStack(spacing: 8) {
                        tagTextField(
                            label: String(localized: "Year", comment: "Tag field label for release year"),
                            value: binding(for: track.id, field: .year),
                            original: track.original.year,
                            isModified: diff.contains(.year)
                        )
                        .frame(width: 92)

                        tagTextField(
                            label: String(localized: "Genre", comment: "Tag field label for music genre"),
                            value: binding(for: track.id, field: .genre),
                            original: track.original.genre,
                            isModified: diff.contains(.genre)
                        )
                    }

                    HStack(spacing: 8) {
                        tagTextField(
                            label: String(localized: "Track", comment: "Tag field label for track number"),
                            value: binding(for: track.id, field: .trackNumber),
                            original: track.original.trackNumber,
                            isModified: diff.contains(.trackNumber)
                        )
                        tagTextField(
                            label: String(localized: "Of", comment: "Tag field label for total tracks on disc/album"),
                            value: binding(for: track.id, field: .trackTotal),
                            original: track.original.trackTotal,
                            isModified: diff.contains(.trackTotal)
                        )
                        tagTextField(
                            label: String(localized: "Disc", comment: "Tag field label for disc number"),
                            value: binding(for: track.id, field: .discNumber),
                            original: track.original.discNumber,
                            isModified: diff.contains(.discNumber)
                        )
                        tagTextField(
                            label: "BPM",
                            value: binding(for: track.id, field: .bpm),
                            original: track.original.bpm,
                            isModified: diff.contains(.bpm)
                        )
                    }

                    HStack(spacing: 8) {
                        tagTextField(
                            label: String(localized: "Label", comment: "Tag field label for record label / publisher"),
                            value: binding(for: track.id, field: .label),
                            original: track.original.label,
                            isModified: diff.contains(.label)
                        )
                        tagTextField(
                            label: String(localized: "Catalog #", comment: "Tag field label for catalog number"),
                            value: binding(for: track.id, field: .catalogNumber),
                            original: track.original.catalogNumber,
                            isModified: diff.contains(.catalogNumber)
                        )
                        .frame(width: 112)
                    }

                    tagTextField(
                        label: String(localized: "Composer", comment: "Tag field label for composer"),
                        value: binding(for: track.id, field: .composer),
                        original: track.original.composer,
                        isModified: diff.contains(.composer)
                    )

                    tagTextField(
                        label: String(localized: "Comment", comment: "Tag field label for comment"),
                        value: binding(for: track.id, field: .comment),
                        original: track.original.comment,
                        isModified: diff.contains(.comment)
                    )

                    lyricsEditor(for: track, isModified: diff.contains(.lyrics))
                }

                // Technical File Metadata Footer
                VStack(alignment: .leading, spacing: 4) {
                    Divider().opacity(0.5)
                    Text(track.fileName)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        Text(track.format.rawValue)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(RoundedRectangle(cornerRadius: 4).fill(TC.surfaceSubtle))
                        Text(track.properties.formattedDuration)
                        if !track.properties.technicalSummary.isEmpty {
                            Text("· \(track.properties.technicalSummary)")
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()

                    if let err = track.saveError {
                        Text(String(localized: "Error: \(err)", comment: "Inline save error message in track inspector"))
                            .font(.system(size: 11))
                            .foregroundStyle(TC.danger)
                            .padding(.top, 2)
                    }
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
    }

    // MARK: - Multi-Track Batch Inspector

    private func batchInspector(tracks: [AudioTrack]) -> some View {
        let ids = Set(tracks.map(\.id))
        let commonArtwork: ArtworkData? = {
            let first = tracks.first?.draft.artwork
            if tracks.allSatisfy({ $0.draft.artwork == first }) { return first }
            return tracks.compactMap(\.draft.artwork).first
        }()

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Batch Edit", comment: "Inspector header when multiple tracks are selected")
                            .font(.system(size: 14, weight: .semibold))
                        Text(String(localized: "Selected tracks: \(tracks.count)", comment: "Batch inspector subtitle showing count of selected tracks"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                artworkCard(artwork: commonArtwork, isModified: false, targetIDs: ids)

                VStack(spacing: 8) {
                    Button {
                        store.startAutoTagging(onlySelected: true)
                    } label: {
                        Label(String(localized: "Auto-Tag Selected (\(tracks.count))", comment: "Batch inspector button to auto-tag selected tracks"), systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))

                    HStack(spacing: 6) {
                        Button {
                            store.numberSelectedTracks()
                        } label: {
                            Label(String(localized: "Number", comment: "Batch inspector button to auto-number selected tracks"), systemImage: "list.number")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))

                        Button {
                            store.revertTracks(ids: ids)
                        } label: {
                            Label(String(localized: "Revert", comment: "Batch inspector button to revert changes on selected tracks"), systemImage: "arrow.uturn.backward")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PillButtonStyle(prominent: false))
                    }
                }

                Divider().opacity(0.5)

                Text(String(localized: "Changes apply to all \(tracks.count) selected tracks:", comment: "Batch inspector note above shared tag fields"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                VStack(spacing: 10) {
                    batchField(label: String(localized: "Artist", comment: "Tag field label for track artist"), field: .artist, tracks: tracks)
                    batchField(label: String(localized: "Album", comment: "Tag field label for album name"), field: .album, tracks: tracks)
                    batchField(label: String(localized: "Album Artist", comment: "Tag field label for album artist"), field: .albumArtist, tracks: tracks)
                    HStack(spacing: 8) {
                        batchField(label: String(localized: "Year", comment: "Tag field label for release year"), field: .year, tracks: tracks)
                            .frame(width: 92)
                        batchField(label: String(localized: "Genre", comment: "Tag field label for music genre"), field: .genre, tracks: tracks)
                    }
                    batchField(label: String(localized: "Composer", comment: "Tag field label for composer"), field: .composer, tracks: tracks)
                    batchField(label: String(localized: "Comment", comment: "Tag field label for comment"), field: .comment, tracks: tracks)
                    batchLyrics(tracks: tracks)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Artwork Card Component

    private func artworkCard(artwork: ArtworkData?, isModified: Bool, targetIDs: Set<UUID>) -> some View {
        VStack(spacing: 10) {
            ZStack {
                ArtworkImageView(artwork: artwork, size: 212, cornerRadius: 12)
                    .shadow(color: artwork != nil ? .black.opacity(0.16) : .clear, radius: 12, y: 5)

                if isArtworkDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(TC.accent.opacity(0.28))
                        .frame(width: 212, height: 212)
                        .overlay(
                            VStack(spacing: 6) {
                                Image(systemName: "photo.badge.plus")
                                    .font(.system(size: 28, weight: .semibold))
                                Text("Replace Cover", comment: "Drop overlay label on artwork card")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(TC.accent, lineWidth: 2)
                        )
                }

                if let artwork {
                    VStack {
                        HStack {
                            Spacer()
                            Text(artwork.resolutionText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.black.opacity(0.62)))
                        }
                        Spacer()
                    }
                    .frame(width: 210, height: 210)
                }
            }
            .frame(maxWidth: .infinity)
            .onDrop(of: [.fileURL, .image], isTargeted: $isArtworkDropTargeted) { providers in
                handleArtworkDrop(providers: providers, targetIDs: targetIDs)
            }

            HStack(spacing: 6) {
                Button {
                    store.showCoverGallery = true
                } label: {
                    Label(String(localized: "Find Cover", comment: "Button to open HD cover art gallery"), systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PillButtonStyle(prominent: false))

                Button {
                    pickArtworkFile(for: targetIDs)
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .help(String(localized: "Load image from disk", comment: "Tooltip to choose a local cover image"))

                if artwork != nil {
                    Button {
                        store.setArtwork(nil, for: targetIDs)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(TC.danger)
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Remove cover art", comment: "Tooltip to remove embedded cover art"))
                }
            }
        }
    }

    // MARK: - Alternative Candidates Switcher

    private func alternativeCandidatesSection(track: AudioTrack) -> some View {
        let shown = showAllCandidates ? track.candidates : Array(track.candidates.prefix(3))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Match Candidates (\(track.candidates.count))", comment: "Section header listing online match candidates"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if track.candidates.count > 3 {
                    Button(
                        showAllCandidates
                            ? String(localized: "Collapse", comment: "Button to collapse candidate list")
                            : String(localized: "All", comment: "Button to expand all match candidates")
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            showAllCandidates.toggle()
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(TC.accent)
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { idx, cand in
                    let isCurrent = track.selectedCandidateID == cand.id
                    Button {
                        store.selectCandidate(cand, for: track.id)
                    } label: {
                        HStack(spacing: 8) {
                            AsyncImage(url: cand.thumbnailURL) { phase in
                                if let image = phase.image {
                                    image.resizable().aspectRatio(contentMode: .fill)
                                } else {
                                    Color.primary.opacity(0.06)
                                }
                            }
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                            VStack(alignment: .leading, spacing: 1) {
                                Text(cand.metadata.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text([cand.metadata.artist, cand.metadata.album, cand.metadata.year].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text("\(cand.confidencePercent)%")
                                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isCurrent ? TC.accent : .secondary)
                                Text(cand.source.rawValue)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(isCurrent ? TC.accentSoft : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx + 1 < shown.count {
                        Divider().opacity(0.5)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(TC.surfaceSubtle)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(TC.hairline, lineWidth: 0.8)
            )
        }
    }

    // MARK: - Form Field Components

    private func tagTextField(
        label: String,
        value: Binding<String>,
        original: String,
        isModified: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isModified ? TC.accent : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if isModified {
                    Circle()
                        .fill(TC.accent)
                        .frame(width: 5, height: 5)
                }
            }

            TextField("", text: value)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isModified ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 1)
                )
                .help(
                    isModified
                        ? (original.isEmpty
                            ? String(localized: "Was: empty", comment: "Tooltip showing that a modified tag field was previously empty")
                            : String(localized: "Was: \(original)", comment: "Tooltip showing previous value of a modified tag field"))
                        : label
                )
        }
    }

    private func batchField(label: String, field: TagField, tracks: [AudioTrack]) -> some View {
        let values = Set(tracks.map { $0.draft.value(for: field) })
        let sharedValue = values.count == 1 ? (values.first ?? "") : ""
        let isMixed = values.count > 1

        let binding = Binding<String>(
            get: { sharedValue },
            set: { newValue in
                store.updateFieldForSelected(field, value: newValue)
            }
        )

        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(isMixed ? String(localized: "Mixed values", comment: "Placeholder in batch editor when selected tracks have different values") : "", text: binding)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(TC.hairline, lineWidth: 1)
                )
        }
    }

    private func lyricsEditor(for track: AudioTrack, isModified: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(TagField.lyrics.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isModified ? TC.accent : .secondary)
                if isModified {
                    Circle()
                        .fill(TC.accent)
                        .frame(width: 5, height: 5)
                }
                Spacer()
                if !track.draft.lyrics.isEmpty {
                    clearLyricsButton { store.updateField(.lyrics, value: "", for: track.id) }
                }
            }

            TextEditor(text: binding(for: track.id, field: .lyrics))
                .font(.system(size: 11.5))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 4)
                .padding(.vertical, 6)
                .frame(height: track.draft.lyrics.isEmpty ? 46 : 150)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.75))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isModified ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 1)
                )
                .accessibilityLabel(TagField.lyrics.label)
        }
    }

    /// One text for several songs makes no sense, so lyrics can only be cleared here
    private func batchLyrics(tracks: [AudioTrack]) -> some View {
        let count = tracks.reduce(0) { $0 + ($1.draft.lyrics.isEmpty ? 0 : 1) }
        return HStack {
            Text("Tracks with lyrics: \(count) of \(tracks.count)", comment: "Batch inspector line with the number of selected tracks that have lyrics")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer()
            if count > 0 {
                clearLyricsButton { store.updateFieldForSelected(.lyrics, value: "") }
            }
        }
    }

    private func clearLyricsButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Clear Lyrics", comment: "Inspector button to remove the lyrics of a track")
                .font(.system(size: 11))
        }
        .buttonStyle(.plain)
        .foregroundStyle(TC.accent)
    }

    private func binding(for trackID: UUID, field: TagField) -> Binding<String> {
        Binding(
            get: {
                store.tracks.first(where: { $0.id == trackID })?.draft.value(for: field) ?? ""
            },
            set: { newValue in
                store.updateField(field, value: newValue, for: trackID)
            }
        )
    }

    private func pickArtworkFile(for targetIDs: Set<UUID>) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .jpeg, .png, .webP]
        panel.prompt = String(localized: "Choose Cover", comment: "Confirm button in cover image open panel")
        if panel.runModal() == .OK, let url = panel.url {
            store.setArtworkFromURL(url, for: targetIDs)
        }
    }

    private func handleArtworkDrop(providers: [NSItemProvider], targetIDs: Set<UUID>) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil)
                    else { return }
                    Task { @MainActor in
                        store.setArtworkFromURL(url, for: targetIDs)
                    }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, data.count > 32 else { return }
                    Task { @MainActor in
                        store.setArtwork(ArtworkData(data: data), for: targetIDs)
                        store.showToast(String(localized: "Cover art updated", comment: "Toast after dropping cover image onto artwork card"))
                    }
                }
                return true
            }
        }
        return false
    }
}
