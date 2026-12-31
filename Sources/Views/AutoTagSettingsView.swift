import AppKit
import SwiftUI

public struct AutoTagSettingsView: View {
    @Bindable var store: AppStore

    public init(store: AppStore) {
        self.store = store
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Auto-Tag Settings", comment: "Popover header for auto-tagging options")
                    .font(.system(size: 13, weight: .semibold))

                // Search Mode
                VStack(alignment: .leading, spacing: 5) {
                    Text("Search Mode", comment: "Label for search mode picker in settings")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $store.autoTagOptions.searchMode) {
                        Text("Auto (Album-First)", comment: "Search mode option that matches full album releases before falling back per track")
                            .tag(SearchMode.albumFirst)
                        Text("Track-by-Track", comment: "Search mode option that searches each track individually")
                            .tag(SearchMode.trackByTrack)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                Toggle(String(localized: "Overwrite existing tags", comment: "Toggle to overwrite existing metadata during auto-tag"), isOn: $store.autoTagOptions.overwriteExistingTags)
                Toggle(String(localized: "Download HD cover art (1000×1000)", comment: "Toggle to download HD album artwork during auto-tag"), isOn: $store.autoTagOptions.fetchArtwork)

                Divider()

                Text("Metadata Sources", comment: "Section header for online metadata providers")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                Toggle(String(localized: "iTunes / Apple Music (fast, global + Cyrillic)", comment: "Toggle for iTunes / Apple Music provider"), isOn: $store.autoTagOptions.useITunes)
                Toggle(String(localized: "Deezer (fast, BPM, electronic)", comment: "Toggle for Deezer provider"), isOn: $store.autoTagOptions.useDeezer)
                Toggle(String(localized: "MusicBrainz + Cover Art Archive (fallback)", comment: "Toggle for MusicBrainz fallback provider"), isOn: $store.autoTagOptions.useMusicBrainzFallback)
                Toggle(String(localized: "Discogs (vinyl, electronic, labels)", comment: "Toggle for Discogs provider"), isOn: $store.autoTagOptions.useDiscogs)
                Toggle(String(localized: "AcoustID / Chromaprint (audio fingerprint)", comment: "Toggle for AcoustID fingerprint provider"), isOn: $store.autoTagOptions.useAcoustID)

                Divider()

                Text("Lyrics Sources", comment: "Section header for lyrics services")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    LyricsSourceToggles(sources: $store.lyricsSources)
                }
                LyricsEndpointField(text: $store.lyricsSources.customURL)

                Divider()

                // Discogs Token
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Discogs Personal Access Token", comment: "Label for Discogs personal access token field")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Link(
                            String(localized: "Get Token", comment: "Link to Discogs developer settings page"),
                            destination: URL(string: "https://www.discogs.com/settings/developers")!
                        )
                        .font(.system(size: 11))
                    }

                    HStack(spacing: 6) {
                        SecureField(
                            String(localized: "Optional token (saved in Keychain)", comment: "Placeholder for Discogs token field"),
                            text: Binding(
                                get: { store.discogsToken },
                                set: { store.saveDiscogsToken($0) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)

                        Button {
                            store.testDiscogsConnection()
                        } label: {
                            if store.isTestingDiscogs {
                                ProgressView().controlSize(.small).scaleEffect(0.75)
                            } else {
                                Text("Test", comment: "Button to test Discogs API token")
                            }
                        }
                        .disabled(store.isTestingDiscogs || store.discogsToken.isEmpty)
                    }

                    if let msg = store.discogsTestMessage {
                        Text(msg)
                            .font(.system(size: 10.5))
                            .foregroundStyle(store.discogsTestSuccess ? TC.success : TC.danger)
                    }
                }

                // AcoustID API Key & fpcalc status
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("AcoustID API Key", comment: "Label for AcoustID API key field")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Link(
                            "acoustid.org",
                            destination: URL(string: "https://acoustid.org/new-application")!
                        )
                        .font(.system(size: 11))
                    }

                    SecureField(
                        String(localized: "Optional API key (saved in Keychain)", comment: "Placeholder for AcoustID API key field"),
                        text: Binding(
                            get: { store.acoustIDAPIKey },
                            set: { store.saveAcoustIDAPIKey($0) }
                        )
                    )
                    .textFieldStyle(.roundedBorder)

                    HStack(spacing: 6) {
                        switch store.fpcalcStatus {
                        case .available(let path):
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(TC.success)
                                .font(.system(size: 11))
                            Text(String(localized: "fpcalc detected: \(path)", comment: "Status when Chromaprint fpcalc binary is installed"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        case .notFound:
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .font(.system(size: 11))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("fpcalc not installed — run: brew install chromaprint", comment: "Hint when Chromaprint fpcalc is missing on macOS")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                Link(
                                    String(localized: "Chromaprint Download", comment: "Link to Chromaprint website"),
                                    destination: URL(string: "https://acoustid.org/chromaprint")!
                                )
                                .font(.system(size: 10.5))
                            }
                        }
                        Spacer()
                        Button {
                            store.refreshFpcalcStatus()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.borderless)
                        .help(String(localized: "Re-check fpcalc", comment: "Tooltip to re-detect fpcalc binary"))
                    }
                }

                Divider()

                HStack {
                    Text("Concurrent threads:", comment: "Label for parallel auto-tag concurrency stepper")
                        .font(.system(size: 12))
                    Spacer()
                    Stepper("\(store.autoTagOptions.maxConcurrency)", value: $store.autoTagOptions.maxConcurrency, in: 2...16, step: 2)
                        .monospacedDigit()
                }

                Divider()

                // Local Release Cache
                VStack(alignment: .leading, spacing: 6) {
                    Text("Local Release Cache", comment: "Section header for local release cache settings")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Toggle(
                        String(localized: "Bypass cache on search", comment: "Toggle to ignore local disk cache during lookup"),
                        isOn: $store.autoTagOptions.bypassCache
                    )

                    HStack {
                        Button {
                            store.clearLookupCache()
                        } label: {
                            Text("Clear Cache", comment: "Button to clear the local release cache")
                        }
                        Spacer()
                        Text("\(store.cacheStats.entryCount) entries")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }
                .onAppear {
                    store.refreshCacheStats()
                }

                Divider()

                // Software Updates
                VStack(alignment: .leading, spacing: 8) {
                    Text("Updates", comment: "Section header for app update settings")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)

                    Toggle(
                        String(localized: "Check automatically on launch", comment: "Toggle for automatic update checking on app launch"),
                        isOn: Binding(
                            get: { store.updater.autoCheckOnLaunch },
                            set: { store.updater.autoCheckOnLaunch = $0 }
                        )
                    )

                    HStack {
                        Button {
                            Task {
                                await store.updater.checkForUpdates(userInitiated: true)
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if store.updater.isChecking {
                                    ProgressView().controlSize(.small).scaleEffect(0.75)
                                }
                                Text("Check for Updates", comment: "Settings button to manually check for app updates")
                            }
                        }
                        .disabled(store.updater.isChecking)

                        Spacer()
                        Text("v\(store.updater.currentVersion)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                }

                Divider()

                // About
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "amboorg Audio Toolkit")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Link(destination: URL(string: "https://github.com/amboorg/seek-macos")!) {
                        Text(verbatim: "Seek (P2P Music Client)")
                    }
                    Link(destination: URL(string: "https://ko-fi.com/amboorg")!) {
                        Text(verbatim: "Support on Ko-fi")
                    }
                }
                .font(.system(size: 11.5))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .padding(14)
        }
        .frame(minWidth: 360, maxWidth: 410, maxHeight: 560)
    }
}
