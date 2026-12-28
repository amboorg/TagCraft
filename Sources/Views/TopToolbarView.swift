import SwiftUI

public struct TopToolbarView: View {
    @Bindable var store: AppStore

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Brand + Add button
                HStack(spacing: 8) {
                    Button {
                        store.presentOpenPanel(foldersOnly: false)
                    } label: {
                        Label(String(localized: "Add", comment: "Toolbar button to add audio files"), systemImage: "plus")
                    }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .help(String(localized: "Add audio files or folders (⌘O)", comment: "Tooltip for Add toolbar button"))

                    if !store.tracks.isEmpty {
                        Menu {
                            Button {
                                store.showFilenameToTagsSheet = true
                            } label: {
                                Label(String(localized: "Tags from Filename…", comment: "Tools menu item to parse tags from filenames"), systemImage: "text.badge.plus")
                            }

                            Button {
                                store.showRenameFilesSheet = true
                            } label: {
                                Label(String(localized: "Rename Files from Tags…", comment: "Tools menu item to rename files from tags"), systemImage: "pencil.and.outline")
                            }

                            Divider()

                            Button {
                                store.cleanJunkFromTracks(onlySelected: store.selectedIDs.count > 1)
                            } label: {
                                Label(String(localized: "Clean Junk & URLs", comment: "Tools menu item to clean junk text and URLs from tags"), systemImage: "wand.and.rays")
                            }

                            Button {
                                store.numberSelectedTracks()
                            } label: {
                                Label(String(localized: "Number Tracks (1…N)", comment: "Tools menu item to auto-number tracks sequentially"), systemImage: "list.number")
                            }

                            Divider()

                            Button {
                                store.revertTracks()
                            } label: {
                                Label(String(localized: "Revert All Changes", comment: "Tools menu item to revert all unsaved edits"), systemImage: "arrow.uturn.backward")
                            }
                            .disabled(store.modifiedCount == 0)

                            Button(role: .destructive) {
                                store.clearAllTracks()
                            } label: {
                                Label(String(localized: "Clear List", comment: "Tools menu item to remove all tracks from the list"), systemImage: "trash")
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wrench.and.screwdriver")
                                Text("Tools", comment: "Toolbar dropdown menu for batch tools")
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                // Search bar (when tracks present)
                if !store.tracks.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField(String(localized: "Filter by title, artist, album…", comment: "Search field placeholder in top toolbar"), text: $store.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                        if !store.searchQuery.isEmpty {
                            Button {
                                store.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .frame(maxWidth: 260)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                }

                Spacer(minLength: 8)

                // Hero Auto-Tagging Control
                if !store.tracks.isEmpty {
                    if store.isAutoTagging {
                        autoTagProgressPill
                    } else {
                        HStack(spacing: 4) {
                            Button {
                                let runOnSelected = store.selectedIDs.count > 1
                                store.startAutoTagging(onlySelected: runOnSelected)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 12, weight: .semibold))
                                    if store.selectedIDs.count > 1 {
                                        Text(String(localized: "Auto-Tag (\(store.selectedIDs.count))", comment: "Primary button to auto-tag selected tracks"))
                                    } else {
                                        Text("Auto-Tag All & Covers", comment: "Primary button to auto-tag all loaded tracks and download covers")
                                    }
                                }
                            }
                            .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                            .help(String(localized: "Parallel lookup for tags & HD covers (iTunes · Deezer · MusicBrainz)", comment: "Tooltip for Auto-Tag button"))

                            Button {
                                store.showSearchOptionsPopover.toggle()
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12, weight: .medium))
                                    .frame(width: 28, height: 27)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TC.surfaceSubtle))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(TC.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help(String(localized: "Auto-tag settings", comment: "Tooltip for auto-tag settings button"))
                            .popover(isPresented: $store.showSearchOptionsPopover, arrowEdge: .bottom) {
                                searchSettingsPopover
                            }
                        }
                    }

                    // Primary Save Button
                    Button {
                        store.saveAllModified()
                    } label: {
                        HStack(spacing: 5) {
                            if store.isSaving {
                                ProgressView()
                                    .controlSize(.small)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                            }
                            Text(
                                store.modifiedCount > 0
                                    ? String(localized: "Save (\(store.modifiedCount))", comment: "Save toolbar button showing modified track count")
                                    : String(localized: "Save", comment: "Save toolbar button when no tracks are modified")
                            )
                        }
                    }
                    .buttonStyle(
                        PillButtonStyle(
                            tint: store.modifiedCount > 0 ? TC.success : Color.secondary,
                            prominent: store.modifiedCount > 0
                        )
                    )
                    .disabled(store.modifiedCount == 0 || store.isSaving)
                    .help(String(localized: "Write all changes and cover art to files (⌘S)", comment: "Tooltip for Save button"))

                    // Inspector Toggle
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            store.showInspector.toggle()
                        }
                    } label: {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 13))
                            .foregroundStyle(store.showInspector ? TC.accent : .secondary)
                            .frame(width: 28, height: 27)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(store.showInspector ? TC.accentSoft : TC.surfaceSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(store.showInspector ? TC.accent.opacity(0.3) : TC.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Show / hide inspector", comment: "Tooltip for inspector toggle button"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            // Secondary Filter Strip (only shown when tracks loaded)
            if !store.tracks.isEmpty {
                HStack(spacing: 6) {
                    filterChip(.all, count: store.tracks.count)
                    filterChip(.modified, count: store.modifiedCount, tint: TC.success)
                    filterChip(.missingArtwork, count: store.missingArtworkCount, tint: TC.warning)
                    if store.notFoundCount > 0 || store.activeFilter == .notFound {
                        filterChip(.notFound, count: store.notFoundCount, tint: TC.danger)
                    }

                    Spacer()

                    if !store.selectedIDs.isEmpty {
                        Text(String(localized: "Selected: \(store.selectedIDs.count)", comment: "Filter bar counter for selected tracks"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Divider().opacity(0.5)
        }
        .background(.ultraThinMaterial)
    }

    private var autoTagProgressPill: some View {
        let fraction = store.autoTagTotal > 0 ? Double(store.autoTagCompleted) / Double(store.autoTagTotal) : 0
        return HStack(spacing: 9) {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.75)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(String(localized: "Searching \(store.autoTagCompleted)/\(store.autoTagTotal)", comment: "Batch auto-tag progress label"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                    Text(String(localized: "· found \(store.autoTagFound)", comment: "Batch auto-tag matched count label"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule()
                            .fill(TC.accent)
                            .frame(width: max(6, geo.size.width * fraction))
                            .animation(.easeOut(duration: 0.2), value: fraction)
                    }
                }
                .frame(width: 135, height: 3.5)
            }

            Button {
                store.cancelAutoTagging()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(TC.danger)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(TC.danger.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help(String(localized: "Stop search", comment: "Tooltip for stop auto-tagging button"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(TC.accentSoft))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(TC.accent.opacity(0.35), lineWidth: 1))
    }

    private func filterChip(_ filter: TrackFilter, count: Int, tint: Color = TC.accent) -> some View {
        let active = store.activeFilter == filter
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                store.activeFilter = filter
            }
        } label: {
            HStack(spacing: 5) {
                Text(filter.localizedTitle)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(active ? tint.opacity(0.22) : Color.primary.opacity(0.07))
                    )
            }
            .foregroundStyle(active ? tint : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? tint.opacity(0.11) : Color.clear)
            )
            .overlay(
                Capsule()
                    .stroke(active ? tint.opacity(0.35) : TC.hairline, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private var searchSettingsPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Auto-Tag Settings", comment: "Popover header for auto-tagging options")
                .font(.system(size: 13, weight: .semibold))

            Toggle(String(localized: "Overwrite existing tags", comment: "Toggle to overwrite existing metadata during auto-tag"), isOn: $store.autoTagOptions.overwriteExistingTags)
            Toggle(String(localized: "Download HD cover art (1000×1000)", comment: "Toggle to download HD album artwork during auto-tag"), isOn: $store.autoTagOptions.fetchArtwork)

            Divider()

            Text("Metadata Sources", comment: "Section header for online metadata providers")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

            Toggle(String(localized: "iTunes / Apple Music (fast, global + Cyrillic)", comment: "Toggle for iTunes / Apple Music provider"), isOn: $store.autoTagOptions.useITunes)
            Toggle(String(localized: "Deezer (fast, BPM, electronic)", comment: "Toggle for Deezer provider"), isOn: $store.autoTagOptions.useDeezer)
            Toggle(String(localized: "MusicBrainz + Cover Art Archive (fallback)", comment: "Toggle for MusicBrainz fallback provider"), isOn: $store.autoTagOptions.useMusicBrainzFallback)

            Divider()

            HStack {
                Text("Concurrent threads:", comment: "Label for parallel auto-tag concurrency stepper")
                    .font(.system(size: 12))
                Spacer()
                Stepper("\(store.autoTagOptions.maxConcurrency)", value: $store.autoTagOptions.maxConcurrency, in: 2...16, step: 2)
                    .monospacedDigit()
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(14)
        .frame(minWidth: 320, maxWidth: 380)
    }
}
