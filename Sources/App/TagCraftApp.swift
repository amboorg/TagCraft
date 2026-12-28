import AppKit
import SwiftUI

@main
struct TagCraftApp: App {
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("TagCraft") {
            MainWindowView(store: store)
                .onOpenURL { url in
                    Task {
                        await store.importURLs([url])
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .defaultSize(width: 1220, height: 760)
        .commands {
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
