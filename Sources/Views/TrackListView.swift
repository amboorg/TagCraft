import AppKit
import SwiftUI

public struct TrackListView: View {
    @Bindable var store: AppStore

    public var body: some View {
        VStack(spacing: 0) {
            // Sticky Column Header
            HStack(spacing: 12) {
                Text("#")
                    .frame(width: 28, alignment: .center)
                Text("")
                    .frame(width: 38)
                Text("Track / Artist", comment: "Track list column header for track title and artist")
                    .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                Text("Album", comment: "Track list column header for album name")
                    .frame(width: 165, alignment: .leading)
                Text("Year", comment: "Track list column header for release year")
                    .frame(width: 56, alignment: .leading)
                Text("Genre", comment: "Track list column header for music genre")
                    .frame(width: 105, alignment: .leading)
                Text("Format", comment: "Track list column header for audio format and duration")
                    .frame(width: 82, alignment: .trailing)
                Text("Status", comment: "Track list column header for lookup or save status")
                    .frame(width: 124, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

            Divider().opacity(0.5)

            let visible = store.filteredTracks
            if visible.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("No tracks match the selected filter", comment: "Empty state when active filter or search returns zero tracks")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Button(String(localized: "Reset Filter", comment: "Button to clear active track filter and search query")) {
                        store.activeFilter = .all
                        store.searchQuery = ""
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(Array(visible.enumerated()), id: \.element.id) { index, track in
                            TrackRowView(
                                index: index + 1,
                                track: track,
                                isSelected: store.selectedIDs.contains(track.id),
                                isPlaying: store.player.currentTrackID == track.id && store.player.isPlaying,
                                onSelect: {
                                    let flags = NSEvent.modifierFlags
                                    store.handleRowClick(
                                        trackID: track.id,
                                        isCommandPressed: flags.contains(.command),
                                        isShiftPressed: flags.contains(.shift)
                                    )
                                },
                                onTogglePlay: {
                                    store.player.togglePlay(track: track)
                                },
                                onLookupSingle: {
                                    store.lookupSingleTrack(id: track.id)
                                },
                                onRevert: {
                                    store.revertTracks(ids: [track.id])
                                },
                                onRemove: {
                                    if !store.selectedIDs.contains(track.id) {
                                        store.selectedIDs = [track.id]
                                    }
                                    store.removeSelectedFromList()
                                },
                                onRevealInFinder: {
                                    NSWorkspace.shared.activateFileViewerSelecting([track.url])
                                }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                }
            }
        }
    }
}

private struct TrackRowView: View {
    let index: Int
    let track: AudioTrack
    let isSelected: Bool
    let isPlaying: Bool
    let onSelect: () -> Void
    let onTogglePlay: () -> Void
    let onLookupSingle: () -> Void
    let onRevert: () -> Void
    let onRemove: () -> Void
    let onRevealInFinder: () -> Void

    @State private var isHovered = false

    var body: some View {
        let diff = track.modifiedFields

        HStack(spacing: 12) {
            // Index or Play button on hover
            ZStack {
                if isHovered || isPlaying {
                    Button(action: onTogglePlay) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(isPlaying ? TC.accent : .primary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(isPlaying ? TC.accentSoft : TC.surfaceHover))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("\(index)")
                        .font(.system(size: 11.5, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
            .frame(width: 28, alignment: .center)

            // Artwork thumbnail + modified sparkle dot
            ZStack(alignment: .topTrailing) {
                ArtworkImageView(artwork: track.draft.artwork, size: 38, cornerRadius: 7)

                if diff.contains(.artwork) {
                    Circle()
                        .fill(TC.success)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 2, y: -2)
                }
            }

            // Title & Artist
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(track.displayTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(diff.contains(.title) ? TC.accent : .primary)
                        .lineLimit(1)
                    if !track.draft.trackNumber.isEmpty {
                        Text("#\(track.draft.trackNumber)")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                }
                Text(track.draft.artist.isEmpty ? track.fileName : track.draft.artist)
                    .font(.system(size: 11.5))
                    .foregroundStyle(diff.contains(.artist) ? TC.accent.opacity(0.85) : .secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)

            // Album
            Text(track.draft.album.isEmpty ? "—" : track.draft.album)
                .font(.system(size: 12))
                .foregroundStyle(diff.contains(.album) ? TC.accent : (track.draft.album.isEmpty ? Color.secondary.opacity(0.45) : .secondary))
                .lineLimit(1)
                .frame(width: 165, alignment: .leading)

            // Year
            Text(track.draft.year.isEmpty ? "—" : track.draft.year)
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(diff.contains(.year) ? TC.accent : (track.draft.year.isEmpty ? Color.secondary.opacity(0.45) : .secondary))
                .lineLimit(1)
                .frame(width: 56, alignment: .leading)

            // Genre
            Text(track.draft.genre.isEmpty ? "—" : track.draft.genre)
                .font(.system(size: 11.5))
                .foregroundStyle(diff.contains(.genre) ? TC.accent : (track.draft.genre.isEmpty ? Color.secondary.opacity(0.45) : .secondary))
                .lineLimit(1)
                .frame(width: 105, alignment: .leading)

            // Format & Duration
            VStack(alignment: .trailing, spacing: 2) {
                Text(track.properties.formattedDuration)
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(track.format.rawValue)
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 82, alignment: .trailing)

            // Lookup / Change Status Pill
            statusBadge
                .frame(width: 124, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? TC.surfaceSelected : (isHovered ? TC.surfaceHover : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isSelected ? TC.accent.opacity(0.32) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture {
            onSelect()
        }
        .contextMenu {
            Button(action: onLookupSingle) {
                Label(String(localized: "Auto-Tag & Cover Art", comment: "Context menu item to lookup tags and cover for a track"), systemImage: "sparkles")
            }
            Button(action: onTogglePlay) {
                Label(
                    isPlaying
                        ? String(localized: "Pause", comment: "Context menu item to pause audio playback")
                        : String(localized: "Play", comment: "Context menu item to start audio playback"),
                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                )
            }
            Divider()
            if track.hasChanges {
                Button(action: onRevert) {
                    Label(String(localized: "Revert Changes", comment: "Context menu item to revert unsaved edits for a track"), systemImage: "arrow.uturn.backward")
                }
            }
            Button(action: onRevealInFinder) {
                Label(String(localized: "Show in Finder", comment: "Context menu item to reveal audio file in Finder"), systemImage: "folder")
            }
            Divider()
            Button(role: .destructive, action: onRemove) {
                Label(String(localized: "Remove from List", comment: "Context menu item to remove track from the list"), systemImage: "xmark.circle")
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch track.status {
        case .searching:
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                Text("Searching…", comment: "Row status while searching online metadata")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(TC.accent)
                    .lineLimit(1)
            }
        case .matched(let confidence, let source):
            let pct = Int((confidence * 100).rounded())
            let color: Color = pct >= 80 ? TC.success : (pct >= 62 ? TC.warning : .secondary)
            HStack(spacing: 4) {
                if track.hasChanges {
                    Circle().fill(color).frame(width: 6, height: 6)
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(TC.success)
                }
                Text("\(source.rawValue) \(pct)%")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.12)))
        case .notFound:
            Text("Not Found", comment: "Row status when online lookup found no match")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(TC.danger)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(TC.danger.opacity(0.11)))
        case .error:
            Text("Error", comment: "Row status when an error occurred")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(TC.danger)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(TC.danger.opacity(0.11)))
        case .idle:
            if track.saveError != nil {
                Text("Save Error", comment: "Row status when saving tags to disk failed")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(TC.danger)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            } else if track.hasChanges {
                HStack(spacing: 4) {
                    Circle().fill(TC.accent).frame(width: 6, height: 6)
                    Text("Modified", comment: "Row status when track has unsaved changes")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(TC.accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(TC.accentSoft))
            } else if track.lastSavedDate != nil {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                    Text("Saved", comment: "Row status after track tags were saved")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(TC.success)
            } else {
                Text("Ready", comment: "Row status when track is loaded with no pending changes")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }
}
