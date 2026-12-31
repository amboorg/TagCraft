import SwiftUI

/// Tags from a Bandcamp link. Nothing changes until "Apply to Tags", and nothing is written until Save.
public struct ImportURLSheet: View {
    @Bindable var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var link = ""
    @State private var release: BandcampRelease?
    @State private var artwork: ArtworkData?
    @State private var matches: [UUID: Int] = [:]
    @State private var errorText: String?
    @State private var isLoading = false
    @State private var overwrite = true
    @State private var includeArtwork = true
    @State private var loadTask: Task<Void, Never>?

    private var targets: [AudioTrack] {
        store.selectedIDs.isEmpty ? store.tracks : store.selectedTracks
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import from URL", comment: "Sheet title for importing tags from a link")
                    .font(.system(size: 16, weight: .semibold))
                Text("A Bandcamp album or track link. Tags change on disk only after you Save.", comment: "Subtitle in Import from URL sheet")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("", text: $link, prompt: Text(verbatim: "https://artist.bandcamp.com/album/…"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onSubmit(load)
                Button(String(localized: "Load", comment: "Button that loads the release behind a link"), action: load)
                    .disabled(isLoading || link.trimmingCharacters(in: .whitespaces).isEmpty)
                if isLoading { ProgressView().controlSize(.small) }
            }

            if let errorText {
                Text(errorText).font(.system(size: 11.5)).foregroundStyle(TC.danger)
            }

            if let release {
                summary(release)
                list(release)
                HStack(spacing: 16) {
                    Toggle(String(localized: "Overwrite existing tags", comment: "Toggle to overwrite existing metadata during auto-tag"), isOn: $overwrite)
                    Toggle(String(localized: "Cover art", comment: "Toggle to apply the cover of the imported release"), isOn: $includeArtwork)
                        .disabled(artwork == nil)
                }
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
            }

            HStack(spacing: 8) {
                Spacer()
                Button(String(localized: "Done", comment: "Button to close a sheet")) { dismiss() }
                    .buttonStyle(PillButtonStyle(prominent: false))
                    .keyboardShortcut(.cancelAction)
                if let release {
                    Button(String(localized: "Apply to Tags (\(matches.count))", comment: "Button that adds imported tags to the unsaved changes")) {
                        store.stageImport(release, matches: matches, artwork: includeArtwork ? artwork : nil, overwrite: overwrite)
                        dismiss()
                    }
                    .buttonStyle(PillButtonStyle(tint: TC.accent, prominent: !matches.isEmpty))
                    .disabled(matches.isEmpty)
                }
            }
        }
        .padding(18)
        .frame(width: 660)
        .onAppear {
            overwrite = store.autoTagOptions.overwriteExistingTags
            includeArtwork = store.autoTagOptions.fetchArtwork
        }
        .onDisappear { loadTask?.cancel() }
    }

    private func load() {
        loadTask?.cancel()
        release = nil
        artwork = nil
        matches = [:]
        errorText = nil
        isLoading = false
        guard let url = BandcampImport.url(from: link) else {
            errorText = BandcampError.invalidURL.localizedDescription
            return
        }
        isLoading = true
        loadTask = Task {
            do {
                let found = try await BandcampImport.fetch(url)
                guard !Task.isCancelled else { return }
                release = found
                matches = BandcampImport.match(found, to: targets)
                let cover = await BandcampImport.artwork(of: found)
                guard !Task.isCancelled else { return }
                artwork = cover
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func summary(_ release: BandcampRelease) -> some View {
        HStack(spacing: 12) {
            if let artwork, let image = NSImage(data: artwork.data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(release.album.isEmpty ? release.tracks[0].title : release.album)
                    .font(.system(size: 13, weight: .semibold))
                Text(release.artist).font(.system(size: 12))
                Text([release.year, release.genre].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Each file with the track it gets; a track can only be given to one file
    private func list(_ release: BandcampRelease) -> some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(targets) { track in
                    HStack(spacing: 8) {
                        Text(track.fileName)
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.left").font(.system(size: 9)).foregroundStyle(.secondary)
                        Picker("", selection: selection(for: track.id)) {
                            Text(verbatim: "—").tag(-1)
                            ForEach(release.tracks.indices, id: \.self) { index in
                                Text(verbatim: trackName(release.tracks[index])).tag(index)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 300)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7).fill(TC.surfaceSubtle))
                }
            }
        }
        .frame(height: 260)
    }

    private func trackName(_ track: BandcampRelease.Track) -> String {
        track.number > 0 ? "\(track.number). \(track.title)" : track.title
    }

    private func selection(for id: UUID) -> Binding<Int> {
        Binding(
            get: { matches[id] ?? -1 },
            set: { index in
                if index >= 0 { matches = matches.filter { $0.value != index } }
                matches[id] = index >= 0 ? index : nil
            }
        )
    }
}
