import SwiftUI

/// The Organize window: moving files into a new tree, or renaming their folders where they are
struct OrganizeSheet: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $store.organizeTab) {
                Text("Organize / Move to Folders", comment: "Sheet title for organizing audio files into folders by tag template")
                    .tag(OrganizeTab.files)
                Text("Rename Folders In-Place", comment: "Tab of the Organize window and title of the folder rename view")
                    .tag(OrganizeTab.folders)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 14)

            switch store.organizeTab {
            case .files: OrganizeFilesSheet(store: store)
            case .folders: RenameFoldersView(store: store)
            }
        }
        .frame(minWidth: 740)
    }
}

struct RenameFoldersView: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    private struct PreviewKey: Equatable {
        let template: String
        let collisionPolicy: CollisionPolicy
        let useSelected: Bool
    }

    @State private var template: String = FolderRenameEngine.presets[0].pattern
    @State private var collisionPolicy: CollisionPolicy = .suffix
    @State private var onlySelected = true
    @State private var items: [FolderRenameItem] = []
    @State private var previewedKey: PreviewKey? = nil
    @State private var previewTask: Task<Void, Never>? = nil

    private var currentKey: PreviewKey {
        PreviewKey(
            template: template,
            collisionPolicy: collisionPolicy,
            useSelected: onlySelected && !store.selectedIDs.isEmpty)
    }

    var body: some View {
        let isPreviewCurrent = previewedKey == currentKey
        let renameCount = items.filter(\.status.willRename).count
        let collisionCount = items.filter { $0.status == .collisionSuffix || $0.status == .collisionSkip }.count

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rename Folders In-Place", comment: "Tab of the Organize window and title of the folder rename view")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Album folders get new names where they are. Cover art, cue sheets, logs and lyrics inside stay with the tracks.", comment: "Subtitle of the folder rename view")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !store.selectedIDs.isEmpty {
                    Picker("", selection: $onlySelected) {
                        Text(String(localized: "Selected (\(store.selectedIDs.count))", comment: "Scope option for selected tracks")).tag(true)
                        Text(String(localized: "All (\(store.tracks.count))", comment: "Scope option for all tracks")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 210)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField(FolderRenameEngine.presets[0].pattern, text: $template)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(FolderRenameEngine.presets) { preset in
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

            HStack {
                Picker(String(localized: "Collisions:", comment: "Picker label for collision handling policy"), selection: $collisionPolicy) {
                    ForEach(CollisionPolicy.allCases) { policy in
                        Text(policy.label).tag(policy)
                    }
                }
                .frame(width: 260)
                Spacer()
            }

            Divider().opacity(0.5)

            HStack {
                Text("Preview (old name → new name):", comment: "Preview header of the folder rename view")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if !isPreviewCurrent {
                    ProgressView().controlSize(.small)
                }
                Text("To rename: \(renameCount) · collisions: \(collisionCount)", comment: "Summary counter of the folder rename view")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(collisionCount > 0 ? TC.warning : TC.accent)
                    .monospacedDigit()
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items) { item in
                        row(item)
                    }
                }
            }
            .frame(height: 260)

            HStack {
                Spacer()
                Button(String(localized: "Cancel", comment: "Button to dismiss sheet without applying")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                Button(String(localized: "Rename (\(renameCount))", comment: "Primary button of the folder rename view")) {
                    store.renameFolders(
                        template: template,
                        collisionPolicy: collisionPolicy,
                        onlySelected: currentKey.useSelected)
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: true))
                .disabled(!isPreviewCurrent || renameCount == 0 || store.isFileOperationInProgress || store.isAutoTagging)
            }
        }
        .padding(18)
        .onAppear {
            onlySelected = !store.selectedIDs.isEmpty
            schedulePreview(debounce: false)
        }
        .onChange(of: currentKey) { _, _ in
            schedulePreview(debounce: true)
        }
        // Tags change while a search is running: show the names that Rename would really use
        .onChange(of: store.isAutoTagging) { _, _ in
            schedulePreview(debounce: false)
        }
        .onDisappear {
            previewTask?.cancel()
        }
    }

    private func row(_ item: FolderRenameItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.oldName)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "arrow.right")
                    .font(.system(size: 9.5))
                    .foregroundStyle(color(item.status))
                Text(item.newName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(color(item.status))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(label(item.status))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(color(item.status))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(color(item.status).opacity(0.14)))
            }
            HStack(spacing: 6) {
                Text(item.parentPath)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer()
                Text("Tracks: \(item.trackCount)")
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
        .help(item.sourceURL.path + "\n→ " + item.destinationURL.path)
    }

    private func label(_ status: FolderRenameStatus) -> String {
        switch status {
        case .ready: return String(localized: "Ready")
        case .unchanged: return String(localized: "Unchanged")
        case .collisionSuffix: return String(localized: "Collision → suffix")
        case .collisionSkip: return String(localized: "Collision → skip")
        case .protected: return String(localized: "Protected folder", comment: "Status of a folder that must not be renamed")
        case .mixedAlbums: return String(localized: "Mixed albums — skipped", comment: "Status of a folder whose tracks belong to different albums")
        case .emptyName: return String(localized: "Empty name — skipped", comment: "Status of a folder for which the template gives no name")
        case .missing: return String(localized: "Folder not found", comment: "Status of a folder that no longer exists")
        }
    }

    private func color(_ status: FolderRenameStatus) -> Color {
        switch status {
        case .ready: return TC.success
        case .unchanged: return .secondary
        case .collisionSuffix, .mixedAlbums: return TC.warning
        case .collisionSkip, .protected, .emptyName, .missing: return TC.danger
        }
    }

    private func schedulePreview(debounce: Bool) {
        previewTask?.cancel()
        let key = currentKey
        let tracks = store.tracks
        let scope = key.useSelected ? store.selectedIDs : nil
        previewedKey = nil

        previewTask = Task {
            if debounce {
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            guard !Task.isCancelled else { return }
            let computed = await Task.detached(priority: .userInitiated) {
                FolderRenameEngine.preview(
                    tracks: tracks,
                    selectedIDs: scope,
                    template: key.template,
                    collisionPolicy: key.collisionPolicy)
            }.value
            guard !Task.isCancelled else { return }
            items = computed
            previewedKey = key
        }
    }
}
