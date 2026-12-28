import AppKit
import SwiftUI

@main
struct TagCraftApp: App {
    @State private var store = AppStore()
    @State private var updater = UpdateChecker()

    var body: some Scene {
        WindowGroup("TagCraft") {
            MainWindowView(store: store)
                .onOpenURL { url in
                    Task {
                        await store.importURLs([url])
                    }
                }
                .task {
                    await updater.checkForUpdates(userInitiated: false)
                }
                .alert(
                    String(localized: "Update Available", comment: "Alert title when a newer version of TagCraft is available"),
                    isPresented: $updater.showUpdateAlert,
                    presenting: updater.availableUpdate
                ) { _ in
                    Button(String(localized: "Download Update", comment: "Button to download the latest TagCraft release")) {
                        updater.openDownload()
                    }
                    Button(String(localized: "View on GitHub", comment: "Button to open the GitHub Releases page")) {
                        updater.openReleasePage()
                    }
                    Button(String(localized: "Later", comment: "Button to dismiss update alert"), role: .cancel) {}
                } message: { info in
                    Text(String(localized: "TagCraft \(info.version) is available. You are currently running \(updater.currentVersion).", comment: "Alert message comparing available and installed versions"))
                }
                .alert(updater.statusAlertTitle, isPresented: $updater.showStatusAlert) {
                    Button(String(localized: "OK", comment: "Button to dismiss status alert"), role: .cancel) {}
                } message: {
                    Text(updater.statusAlertMessage)
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .defaultSize(width: 1220, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates…", comment: "App menu item to check GitHub Releases for a newer version")) {
                    Task {
                        await updater.checkForUpdates(userInitiated: true)
                    }
                }
                .disabled(updater.isChecking)
            }
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "Add Files…", comment: "Menu item to add audio files")) {
                    store.presentOpenPanel(foldersOnly: false)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button(String(localized: "Open Folder…", comment: "Menu item to open a folder of audio files")) {
                    store.presentOpenPanel(foldersOnly: true)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button(String(localized: "Save All Changes", comment: "Menu item to save all modified audio tracks")) {
                    store.saveAllModified()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(store.modifiedCount == 0 || store.isSaving)
            }

            CommandGroup(after: .pasteboard) {
                Button(String(localized: "Select All Tracks", comment: "Menu item to select all tracks in the list")) {
                    store.selectAll()
                }
                .keyboardShortcut("a", modifiers: [.command])

                Button(String(localized: "Remove Selected from List", comment: "Menu item to remove selected tracks from the working list")) {
                    store.removeSelectedFromList()
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(store.selectedIDs.isEmpty)
            }

            CommandMenu(String(localized: "Tags", comment: "Top-level menu bar title for tagging actions")) {
                Button(String(localized: "Auto-Tag All & Fetch Covers", comment: "Menu item to run batch auto-tagging and cover download")) {
                    store.startAutoTagging(onlySelected: false)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty || store.isAutoTagging)

                Button(String(localized: "Find Cover Art…", comment: "Menu item to open the HD cover art gallery")) {
                    store.showCoverGallery = true
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Divider()

                Button(String(localized: "Tags from Filename…", comment: "Menu item to extract tags from filenames")) {
                    store.showFilenameToTagsSheet = true
                }
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Rename Files from Tags…", comment: "Menu item to rename audio files using tags")) {
                    store.showRenameFilesSheet = true
                }
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Clean Junk from Tags", comment: "Menu item to strip junk text and URLs from tags")) {
                    store.cleanJunkFromTracks(onlySelected: store.selectedIDs.count > 1)
                }
                .disabled(store.tracks.isEmpty)

                Divider()

                Button(String(localized: "Revert Unsaved Changes", comment: "Menu item to discard unsaved tag edits")) {
                    store.revertTracks()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(store.modifiedCount == 0)
            }
        }
    }
}
