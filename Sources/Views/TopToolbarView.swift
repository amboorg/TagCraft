import SwiftUI

public struct TopToolbarView: View {
    @Bindable var store: AppStore
    @State private var showAccentPopover = false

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
                    .disabled(store.isFileOperationInProgress)
                    .help(String(localized: "Add audio files or folders (⌘O)", comment: "Tooltip for Add toolbar button"))

                    if !store.tracks.isEmpty {
                        Menu {
                            Button {
                                store.showFilenameToTagsSheet = true
                            } label: {
                                Label(String(localized: "Tags from Filename / Path…", comment: "Tools menu item to parse tags from filenames and folder paths"), systemImage: "text.badge.plus")
                            }

                            Button {
                                store.showFindReplaceSheet = true
                            } label: {
                                Label(String(localized: "Find & Replace / Transform…", comment: "Tools menu item for batch find, replace, and case transforms"), systemImage: "magnifyingglass.circle")
                            }

                            Button {
                                store.presentOrganizeSheet(.files)
                            } label: {
                                Label(String(localized: "Organize / Move to Folders…", comment: "Tools menu item to organize audio files into folders by template"), systemImage: "folder.badge.gearshape")
                            }
                            .disabled(store.isFileOperationInProgress)

                            Button {
                                store.presentOrganizeSheet(.folders)
                            } label: {
                                Label(String(localized: "Rename Folder from Tags…", comment: "Menu item to rename album folders in place using tags"), systemImage: "folder.badge.questionmark")
                            }
                            .disabled(store.isFileOperationInProgress)

                            Button {
                                store.showRenameFilesSheet = true
                            } label: {
                                Label(String(localized: "Rename Files from Tags…", comment: "Tools menu item to rename files from tags"), systemImage: "pencil.and.outline")
                            }
                            .disabled(store.isFileOperationInProgress)

                            Divider()

                            Button {
                                store.showImportURLSheet = true
                            } label: {
                                Label(String(localized: "Import from URL…", comment: "Menu item to take tags from a link"), systemImage: "link")
                            }

                            Button {
                                store.showFetchLyricsSheet = true
                            } label: {
                                Label(String(localized: "Fetch Lyrics…", comment: "Menu item to find lyrics for tracks"), systemImage: "quote.bubble")
                            }

                            Button {
                                store.showExportTracklistSheet = true
                            } label: {
                                Label(String(localized: "Export Tracklist…", comment: "Tools menu item to export tracklist as CSV, M3U8, or TXT"), systemImage: "square.and.arrow.up")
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
                                store.requestRevertAllTracks()
                            } label: {
                                Label(String(localized: "Revert All Changes", comment: "Tools menu item to revert all unsaved edits"), systemImage: "arrow.uturn.backward")
                            }
                            .disabled(store.modifiedCount == 0)

                            Button(role: .destructive) {
                                store.requestClearAllTracks()
                            } label: {
                                Label(String(localized: "Clear List", comment: "Tools menu item to remove all tracks from the list"), systemImage: "trash")
                            }
                            .disabled(store.isFileOperationInProgress)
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
                    .frame(minWidth: 200, maxWidth: 300)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(TC.surfaceSubtle))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(TC.hairline, lineWidth: 0.8))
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
                    .disabled(store.modifiedCount == 0 || store.isFileOperationInProgress)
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

                // Accent Color Picker Button (available in both empty & loaded states)
                Button {
                    showAccentPopover.toggle()
                } label: {
                    Circle()
                        .fill(TC.accent)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.8))
                        .frame(width: 28, height: 27)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(TC.surfaceSubtle)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(TC.hairline, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .help(String(localized: "Accent Color", comment: "Tooltip for accent color picker button"))
                .popover(isPresented: $showAccentPopover, arrowEdge: .bottom) {
                    accentColorPopover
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

    private func filterChip(_ filter: TrackFilter, count: Int, tint: Color? = nil) -> some View {
        let active = store.activeFilter == filter
        let resolvedTint = tint ?? TC.accent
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
                    .foregroundStyle(active ? .white : .secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(active ? resolvedTint : Color.primary.opacity(0.08))
                    )
            }
            .foregroundStyle(active ? resolvedTint : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(active ? resolvedTint.opacity(0.14) : TC.surfaceSubtle)
            )
            .overlay(
                Capsule()
                    .stroke(active ? resolvedTint.opacity(0.42) : TC.hairline, lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    private var searchSettingsPopover: some View {
        AutoTagSettingsView(store: store)
    }

    private var accentColorPopover: some View {
        let theme = TCTheme.shared
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Accent Color", comment: "Popover title for choosing custom accent color")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if theme.accentHex.uppercased() != TCTheme.defaultHex {
                    Button(String(localized: "Reset", comment: "Button to reset accent color to default blue")) {
                        theme.resetAccent()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TC.accent)
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                ForEach(TCTheme.presets) { preset in
                    let isSelected = theme.accentHex.uppercased() == preset.hex.uppercased()
                    let swatchColor = TCTheme.color(fromHex: preset.hex) ?? TC.accent
                    Button {
                        theme.accentHex = preset.hex
                    } label: {
                        Circle()
                            .fill(swatchColor)
                            .frame(width: 20, height: 20)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.85), lineWidth: isSelected ? 2 : 0)
                                    .padding(2)
                            )
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? swatchColor : Color.primary.opacity(0.16), lineWidth: isSelected ? 1.5 : 0.6)
                            )
                    }
                    .buttonStyle(.plain)
                    .help(preset.name)
                }
            }

            Divider().opacity(0.5)

            ColorPicker(
                selection: Binding(
                    get: { theme.accentColor },
                    set: { theme.setAccent(color: $0) }
                ),
                supportsOpacity: false
            ) {
                Text("Custom Color…", comment: "Label for native color wheel picker")
                    .font(.system(size: 12, weight: .medium))
            }
        }
        .padding(12)
        .frame(width: 224)
    }
}
