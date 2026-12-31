import AppKit
import SwiftUI

// MARK: - 1. Tags from Filename / Path Sheet

public struct FilenameToTagsSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private struct PreviewKey: Equatable {
        let pattern: String
        let overwriteExisting: Bool
        let useSelected: Bool
    }

    @State private var pattern: String = "%track% - %artist% - %title%"
    @State private var overwriteExisting = false
    @State private var onlySelected = true
    @State private var items: [FilenameParsePreviewItem] = []
    @State private var previewedKey: PreviewKey? = nil
    @State private var isPreviewComputing = false
    @State private var previewTask: Task<Void, Never>? = nil

    public var body: some View {
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let targets = useSelected ? store.selectedTracks : store.tracks
        let currentKey = PreviewKey(pattern: pattern, overwriteExisting: overwriteExisting, useSelected: useSelected)
        let isPreviewCurrent = !isPreviewComputing && previewedKey == currentKey
        let matchedCount = items.filter(\.matched).count
        let actionableCount = items.filter(\.hasApplicableChanges).count

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tags from Filename / Path", comment: "Sheet title for extracting tags from filenames and folder paths")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Changes are staged in the preview diff — nothing is written to disk until you Save.", comment: "Staged diff reminder in batch tool sheet")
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
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("%artist%/%year% - %album%/%track% - %title%", text: $pattern)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))

                // Presets
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FilenameTagPatternParser.presets) { preset in
                            let active = pattern == preset.pattern
                            Button(preset.pattern) {
                                pattern = preset.pattern
                            }
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(active ? TC.accent : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(active ? TC.accentSoft : TC.surfaceSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(active ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 0.8)
                            )
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Token insert helpers
                HStack(spacing: 5) {
                    Text("Tokens:", comment: "Label before clickable placeholder chips")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    ForEach(FilenameTagPatternParser.allPlaceholderTokens, id: \.self) { token in
                        Button(token) {
                            pattern += token
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(TC.surfaceSubtle))
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 16) {
                Toggle(String(localized: "Overwrite existing fields", comment: "Checkbox to overwrite existing tags when parsing filenames"), isOn: $overwriteExisting)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12.5))

                Spacer()

                if isPreviewComputing {
                    ProgressView().controlSize(.small)
                }

                Text(String(localized: "Matched \(matchedCount)/\(targets.count) · \(actionableCount) to update", comment: "Live parse match summary"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(matchedCount > 0 ? TC.accent : .secondary)
                    .monospacedDigit()
            }

            Divider().opacity(0.5)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(items.prefix(100))) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.relativeDisplayPath)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                                if !item.matched {
                                    Text("No match", comment: "Badge when file path does not match pattern")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(TC.warning)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(TC.warningSoft))
                                } else if item.hasApplicableChanges {
                                    Text("Will update", comment: "Badge when parsed tags will update track draft")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(TC.success)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(TC.successSoft))
                                } else {
                                    Text("Unchanged", comment: "Badge when matched fields are already filled or identical")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if item.matched && !item.changes.isEmpty {
                                HStack(spacing: 8) {
                                    ForEach(item.changes, id: \.field) { change in
                                        HStack(spacing: 3) {
                                            Text("\(change.field.label):")
                                                .foregroundStyle(.secondary)
                                            Text(change.parsedValue)
                                                .fontWeight(change.willApply ? .semibold : .regular)
                                                .foregroundStyle(change.willApply ? TC.accent : .secondary)
                                        }
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                    }
                }
            }
            .frame(height: 260)

            HStack {
                Spacer()
                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without applying")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button(String(localized: "Stage Changes (\(actionableCount))", comment: "Primary button to stage parsed tags")) {
                    guard isPreviewCurrent else { return }
                    store.applyFilenameTagPattern(pattern, overwrite: overwriteExisting, onlySelected: useSelected)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(!isPreviewCurrent || actionableCount == 0)
            }
        }
        .padding(18)
        .frame(minWidth: 680)
        .onAppear {
            onlySelected = !store.selectedIDs.isEmpty
            schedulePreview(debounce: false)
        }
        .onChange(of: currentKey) { _, _ in
            schedulePreview(debounce: true)
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    private func schedulePreview(debounce: Bool) {
        previewTask?.cancel()
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let targets = useSelected ? store.selectedTracks : store.tracks
        let key = PreviewKey(pattern: pattern, overwriteExisting: overwriteExisting, useSelected: useSelected)
        isPreviewComputing = true

        previewTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) {
                FilenameTagPatternParser.preview(
                    tracks: targets,
                    pattern: key.pattern,
                    overwriteExisting: key.overwriteExisting
                )
            }.value
            guard !Task.isCancelled else { return }
            items = computed
            previewedKey = key
            isPreviewComputing = false
        }
    }
}

// MARK: - 2. Batch Find & Replace + Transform Sheet

public struct FindReplaceSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private struct PreviewKey: Equatable {
        let options: BatchFindReplaceOptions
        let useSelected: Bool
    }

    @State private var options = BatchFindReplaceOptions()
    @State private var onlySelected = true
    @State private var preview = BatchFindReplacePreview(regexError: nil, totalMatches: 0, affectedTracks: [])
    @State private var previewedOptions: BatchFindReplaceOptions? = nil
    @State private var previewedUseSelected: Bool? = nil
    @State private var isPreviewComputing = false
    @State private var previewTask: Task<Void, Never>? = nil

    public var body: some View {
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let targets = useSelected ? store.selectedTracks : store.tracks
        let currentKey = PreviewKey(options: options, useSelected: useSelected)
        let canStage = BatchFindReplaceEngine.canStagePreview(
            currentOptions: options,
            previewOptions: previewedOptions,
            preview: preview,
            isComputing: isPreviewComputing
        ) && previewedUseSelected == useSelected

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find & Replace / Transform", comment: "Sheet title for batch find, replace, and text transforms")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Preview affected tags before staging changes. Untouched fields remain bit-exact.", comment: "Subtitle explaining staged diff in Find & Replace sheet")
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
                }
            }

            HStack(spacing: 10) {
                Text("Field:", comment: "Picker label for target metadata field")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)

                Picker("", selection: $options.scope) {
                    ForEach(BatchTextFieldScope.allCases) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .labelsHidden()
                .frame(width: 190)

                Spacer()

                HStack(spacing: 14) {
                    Toggle(String(localized: "Case sensitive", comment: "Find & Replace case sensitive flag"), isOn: $options.caseSensitive)
                    Toggle(String(localized: "Regex", comment: "Find & Replace regex flag"), isOn: $options.useRegex)
                    Toggle(String(localized: "Whole word", comment: "Find & Replace whole word flag"), isOn: $options.wholeWord)
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            }

            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Text("Find:", comment: "Label for Find input field")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                    TextField(options.useRegex ? #"e.g. \((\d{4}) Remaster\)"# : "Text to find…", text: $options.find)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: options.useRegex ? .monospaced : .default))
                }
                HStack(spacing: 10) {
                    Text("Replace:", comment: "Label for Replace input field")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .trailing)
                    TextField(options.useRegex ? "Replacement (supports $1, $2…)" : "Replace with…", text: $options.replace)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5, design: options.useRegex ? .monospaced : .default))
                }
            }

            if let regexErr = preview.regexError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(TC.danger)
                    Text(String(localized: "Regex error: \(regexErr)", comment: "Inline validation or timeout error for regular expression"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TC.danger)
                        .lineLimit(2)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7).fill(TC.danger.opacity(0.12)))
            }

            // Quick Transforms
            VStack(alignment: .leading, spacing: 6) {
                Text("Quick Transforms:", comment: "Section header for quick case and cleanup transforms")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(BatchTextTransform.allCases.filter { $0 != .none }) { transform in
                            let active = options.transform == transform
                            Button(transform.label) {
                                options.transform = active ? .none : transform
                            }
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(active ? TC.accent : TC.surfaceSubtle)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(active ? TC.accent : TC.hairline, lineWidth: 0.8)
                            )
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().opacity(0.5)

            HStack {
                Text("Preview (before → after):", comment: "Preview header in Find & Replace sheet")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if isPreviewComputing {
                    ProgressView().controlSize(.small)
                }
                Text(String(localized: "\(preview.totalMatches) matches · \(preview.affectedTracks.count) of \(targets.count) tracks affected", comment: "Summary counter in Find & Replace sheet"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(preview.affectedTracks.isEmpty ? Color.secondary : TC.accent)
                    .monospacedDigit()
            }

            if preview.affectedTracks.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text(
                        options.find.isEmpty && options.transform == .none
                            ? String(localized: "Enter a search term or pick a quick transform to preview changes.", comment: "Empty preview hint in Find & Replace sheet")
                            : String(localized: "No tracks would be modified.", comment: "Empty preview message when nothing matched")
                    )
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .background(RoundedRectangle(cornerRadius: 8).fill(TC.surfaceSubtle))
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(preview.affectedTracks.prefix(100))) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.fileName)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                ForEach(item.fieldDiffs, id: \.field) { diff in
                                    HStack(spacing: 6) {
                                        Text(diff.field.label)
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 78, alignment: .leading)
                                        Text(diff.before.isEmpty ? "∅" : diff.before)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(.secondary)
                                            .strikethrough(!diff.before.isEmpty)
                                            .lineLimit(1)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(TC.success)
                                        Text(diff.after.isEmpty ? "∅" : diff.after)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(TC.success)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                        }
                    }
                }
                .frame(height: 220)
            }

            HStack {
                Spacer()
                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without applying")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button(String(localized: "Stage Changes (\(preview.affectedTracks.count))", comment: "Primary button to apply Find & Replace to staged diff")) {
                    guard canStage else { return }
                    store.applyBatchFindReplace(options, onlySelected: useSelected, precomputed: preview)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(!canStage)
            }
        }
        .padding(18)
        .frame(minWidth: 700)
        .onAppear {
            onlySelected = !store.selectedIDs.isEmpty
            schedulePreview(debounce: false)
        }
        .onChange(of: currentKey) { _, _ in
            schedulePreview(debounce: true)
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    private func schedulePreview(debounce: Bool) {
        previewTask?.cancel()
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let targets = useSelected ? store.selectedTracks : store.tracks
        let snapshotOptions = options
        isPreviewComputing = true

        previewTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) {
                BatchFindReplaceEngine.preview(tracks: targets, options: snapshotOptions)
            }.value
            guard !Task.isCancelled else { return }
            preview = computed
            previewedOptions = snapshotOptions
            previewedUseSelected = useSelected
            isPreviewComputing = false
        }
    }
}

// MARK: - 3. Organize / Move to Folders Sheet

public struct OrganizeFilesSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private struct PreviewKey: Equatable {
        let destinationRoot: URL?
        let template: String
        let collisionPolicy: CollisionPolicy
        let useSelected: Bool
    }

    @State private var destinationRoot: URL? = nil
    @State private var template: String = "%albumartist%/%year% - %album%/%track% - %title%"
    @State private var mode: OrganizeMode = .move
    @State private var collisionPolicy: CollisionPolicy = .suffix
    @State private var removeEmptySourceFolders = false
    @State private var onlySelected = true
    @State private var previewItems: [OrganizePreviewItem] = []
    @State private var previewedKey: PreviewKey? = nil
    @State private var isPreviewComputing = false
    @State private var previewTask: Task<Void, Never>? = nil

    public var body: some View {
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let currentKey = PreviewKey(
            destinationRoot: destinationRoot,
            template: template,
            collisionPolicy: collisionPolicy,
            useSelected: useSelected
        )
        let isPreviewCurrent = !isPreviewComputing && previewedKey == currentKey
        let actionableCount = previewItems.filter { $0.status == .ready || $0.status == .collisionSuffix }.count
        let collisionCount = previewItems.filter { $0.status == .collisionSuffix || $0.status == .collisionSkip }.count

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Organize / Move to Folders", comment: "Sheet title for organizing audio files into folders by tag template")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Preview destination paths and collisions before moving or copying files on disk.", comment: "Subtitle explaining preview safety in Organize Files sheet")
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
                }
            }

            // Destination Root Picker
            HStack(spacing: 8) {
                Text("Destination:", comment: "Label for destination root folder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(destinationRoot?.path ?? String(localized: "Choose a destination root folder…", comment: "Placeholder when no destination folder selected"))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(destinationRoot == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 6).fill(TC.surfaceSubtle))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(TC.hairline, lineWidth: 0.8))

                Button(String(localized: "Choose Folder…", comment: "Button to pick destination root folder")) {
                    chooseDestinationFolder()
                }
                .buttonStyle(PillButtonStyle(prominent: false))
            }

            // Template & Presets
            VStack(alignment: .leading, spacing: 6) {
                TextField("%albumartist%/%year% - %album%/%disc%-%track% - %title%", text: $template)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FileOrganizerEngine.presets) { preset in
                            let active = template == preset.pattern
                            Button(preset.pattern) {
                                template = preset.pattern
                            }
                            .font(.system(size: 10.5, weight: active ? .semibold : .regular, design: .monospaced))
                            .foregroundStyle(active ? TC.accent : .primary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6).fill(active ? TC.accentSoft : TC.surfaceSubtle))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? TC.accent.opacity(0.45) : TC.hairline, lineWidth: 0.8))
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            // Mode, Collisions, Empty Folders
            HStack(spacing: 14) {
                Picker(String(localized: "Mode:", comment: "Picker label for Move vs Copy"), selection: $mode) {
                    ForEach(OrganizeMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 170)

                Picker(String(localized: "Collisions:", comment: "Picker label for collision handling policy"), selection: $collisionPolicy) {
                    ForEach(CollisionPolicy.allCases) { policy in
                        Text(policy.label).tag(policy)
                    }
                }
                .frame(width: 220)

                Spacer()

                if mode == .move {
                    Toggle(String(localized: "Remove empty source folders", comment: "Checkbox to delete source folders that become empty after moving"), isOn: $removeEmptySourceFolders)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12))
                }
            }

            Divider().opacity(0.5)

            HStack {
                Text("Preview (old path → new path):", comment: "Preview header in Organize Files sheet")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if isPreviewComputing {
                    ProgressView().controlSize(.small)
                }
                if destinationRoot != nil {
                    Text(mode == .move
                        ? String(localized: "\(actionableCount) to move · \(collisionCount) collisions", comment: "Summary counter in Organize Files sheet")
                        : String(localized: "\(actionableCount) to copy · \(collisionCount) collisions", comment: "Summary counter in Organize Files sheet"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(collisionCount > 0 ? TC.warning : TC.accent)
                        .monospacedDigit()
                }
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(previewItems.prefix(100))) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.sourceURL.path)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                Spacer()
                                statusPill(for: item.status)
                            }
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(statusColor(for: item.status))
                                Text(item.destinationURL.path)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(statusColor(for: item.status))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without applying")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button(
                    mode == .move
                        ? String(localized: "Move \(actionableCount) Files", comment: "Primary button to move organized files")
                        : String(localized: "Copy \(actionableCount) Files", comment: "Primary button to copy organized files")
                ) {
                    if let root = destinationRoot {
                        store.organizeFiles(
                            destinationRoot: root,
                            template: template,
                            mode: mode,
                            collisionPolicy: collisionPolicy,
                            removeEmptySourceFolders: removeEmptySourceFolders,
                            onlySelected: useSelected
                        )
                        dismiss()
                    }
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(destinationRoot == nil || !isPreviewCurrent || actionableCount == 0 || store.isFileOperationInProgress)
            }
        }
        .padding(18)
        .frame(minWidth: 740)
        .onAppear {
            onlySelected = !store.selectedIDs.isEmpty
            if destinationRoot == nil {
                let firstURL = (store.selectedTracks.first ?? store.tracks.first)?.url
                destinationRoot = firstURL?.deletingLastPathComponent()
            }
            schedulePreview(debounce: false)
        }
        .onChange(of: currentKey) { _, _ in
            schedulePreview(debounce: true)
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    private func schedulePreview(debounce: Bool) {
        previewTask?.cancel()
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let key = PreviewKey(
            destinationRoot: destinationRoot,
            template: template,
            collisionPolicy: collisionPolicy,
            useSelected: useSelected
        )
        guard let root = key.destinationRoot else {
            previewItems = []
            previewedKey = key
            isPreviewComputing = false
            return
        }
        let targets = useSelected ? store.selectedTracks : store.tracks
        isPreviewComputing = true

        previewTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) {
                FileOrganizerEngine.preview(
                    tracks: targets,
                    destinationRoot: root,
                    template: key.template,
                    collisionPolicy: key.collisionPolicy
                )
            }.value
            guard !Task.isCancelled else { return }
            previewItems = computed
            previewedKey = key
            isPreviewComputing = false
        }
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Select", comment: "Confirm button in destination folder picker")
        if let current = destinationRoot {
            panel.directoryURL = current
        }
        if panel.runModal() == .OK, let url = panel.url {
            destinationRoot = url
        }
    }

    @ViewBuilder
    private func statusPill(for status: OrganizeItemStatus) -> some View {
        switch status {
        case .ready:
            Text(mode == .move ? "Move" : "Copy")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TC.success)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(TC.successSoft))
        case .unchanged:
            Text("Unchanged")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
        case .collisionSuffix:
            Text("Collision → suffix")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TC.warning)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(TC.warningSoft))
        case .collisionSkip:
            Text("Collision → skip")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TC.danger)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(TC.danger.opacity(0.14)))
        case .invalid(let msg):
            Text(msg)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TC.danger)
        }
    }

    private func statusColor(for status: OrganizeItemStatus) -> Color {
        switch status {
        case .ready: return TC.success
        case .unchanged: return .secondary
        case .collisionSuffix: return TC.warning
        case .collisionSkip, .invalid: return TC.danger
        }
    }
}

// MARK: - 4. Export Tracklist Sheet

public struct ExportTracklistSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var format: TracklistExportFormat = .csv
    @State private var onlySelected = false

    public var body: some View {
        let hasSelection = !store.selectedIDs.isEmpty
        let useSelected = onlySelected && hasSelection
        let targets = useSelected ? store.selectedTracks : store.tracks
        let previewText = TracklistExporter.export(tracks: Array(targets.prefix(50)), format: format)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export Tracklist", comment: "Sheet title for exporting tracklist")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Export \(targets.count) tracks to CSV (RFC 4180), M3U8 playlist, or plain TXT.", comment: "Subtitle in Export Tracklist sheet")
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
                }
            }

            Picker(String(localized: "Format:", comment: "Export format picker label"), selection: $format) {
                ForEach(TracklistExportFormat.allCases) { f in
                    Text(f.displayName).tag(f)
                }
            }
            .pickerStyle(.segmented)

            Divider().opacity(0.5)

            Text(
                targets.count > 50
                    ? String(localized: "Preview (first 50 of \(targets.count) tracks):", comment: "Truncated preview header in Export Tracklist sheet")
                    : String(localized: "Preview (\(targets.count) tracks):", comment: "Preview header in Export Tracklist sheet")
            )
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)

            ScrollView([.vertical, .horizontal]) {
                Text(previewText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
            }
            .frame(height: 240, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8).fill(TC.surfaceSubtle))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(TC.hairline, lineWidth: 0.8))

            HStack {
                Button(String(localized: "Copy to Clipboard", comment: "Button to copy exported tracklist text")) {
                    store.copyTracklistToClipboard(format: format, onlySelected: useSelected)
                }
                .buttonStyle(PillButtonStyle(prominent: false))
                .disabled(targets.isEmpty)

                Spacer()

                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without exporting")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))

                Button(String(localized: "Export \(format.fileExtension.uppercased())…", comment: "Primary button to save exported tracklist file")) {
                    store.presentExportTracklistPanel(format: format, onlySelected: useSelected)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(targets.isEmpty)
            }
        }
        .padding(18)
        .frame(minWidth: 660)
        .onAppear {
            onlySelected = store.selectedIDs.count > 1
        }
    }
}

// MARK: - 5. Rename Files Sheet (existing)

public struct RenameFilesSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var template: String = FilenameParser.RenameTemplate.trackArtistTitle.rawValue
    @State private var onlySelected = false

    public var body: some View {
        let targets = onlySelected && !store.selectedIDs.isEmpty ? store.selectedTracks : store.tracks
        let preview = Array(targets.prefix(10))

        VStack(alignment: .leading, spacing: 14) {
            Text("Rename Files from Tags", comment: "Sheet title for batch renaming files from tags")
                .font(.system(size: 16, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text("Name pattern (available: {track}, {artist}, {title}, {album}, {year})", comment: "Helper label listing available rename template tokens")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)

                TextField("{track} - {artist} - {title}", text: $template)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))

                HStack(spacing: 6) {
                    ForEach(FilenameParser.RenameTemplate.allCases) { preset in
                        Button(preset.rawValue) {
                            template = preset.rawValue
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(TC.surfaceSubtle))
                        .buttonStyle(.plain)
                    }
                }
            }

            if !store.selectedIDs.isEmpty {
                Toggle(String(localized: "Selected only (\(store.selectedIDs.count))", comment: "Checkbox to apply batch operation only to selected tracks"), isOn: $onlySelected)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12.5))
            }

            Divider().opacity(0.5)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(preview) { track in
                        let nextName = FilenameParser.proposedFileName(for: track, template: template)
                        let changed = nextName != track.fileName
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.fileName)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 10))
                                    .foregroundStyle(changed ? TC.success : Color.secondary.opacity(0.45))
                                Text(nextName)
                                    .font(.system(size: 11.5, weight: changed ? .medium : .regular, design: .monospaced))
                                    .foregroundStyle(changed ? TC.success : .secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without applying")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button(String(localized: "Rename on Disk (\(targets.count))", comment: "Primary button to rename files on disk")) {
                    store.renameFiles(template: template, onlySelected: onlySelected && !store.selectedIDs.isEmpty)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(store.isFileOperationInProgress)
            }
        }
        .padding(18)
        .frame(minWidth: 620)
        .onAppear {
            onlySelected = store.selectedIDs.count > 1
        }
    }
}
