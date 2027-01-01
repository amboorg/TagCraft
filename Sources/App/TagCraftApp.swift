import AppKit
import SwiftUI

@MainActor
final class TagCraftAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore? {
        didSet { deliverOpenedFiles() }
    }
    private var openedFiles: [URL] = []

    // SwiftUI's onOpenURL gets only the first of several files opened at once
    func application(_ application: NSApplication, open urls: [URL]) {
        openedFiles.append(contentsOf: urls)
        deliverOpenedFiles()
    }

    /// Files can arrive before the window has handed over the store
    private func deliverOpenedFiles() {
        guard let store, !openedFiles.isEmpty else { return }
        let urls = openedFiles
        openedFiles = []
        Task { await store.importURLs(urls) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The index is written only every few changes, so the last ones would be lost
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await LookupCache.shared.flushIndex()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        switch store.evaluateCloseGuard() {
        case .allow:
            return .terminateNow
        case .blockBusy:
            store.presentBusyFileOperationAlert()
            return .terminateCancel
        case .promptUnsaved(let count):
            switch store.presentUnsavedChangesAlert(count: count, context: .quitApp) {
            case .cancel:
                return .terminateCancel
            case .discard:
                return .terminateNow
            case .save:
                Task { @MainActor in
                    while true {
                        let ok = await store.saveAllModifiedAsync()
                        switch store.evaluatePostSaveAction(saveSucceeded: ok) {
                        case .proceed:
                            sender.reply(toApplicationShouldTerminate: true)
                            return
                        case .abort:
                            sender.reply(toApplicationShouldTerminate: false)
                            return
                        case .blockBusy:
                            store.presentBusyFileOperationAlert()
                            sender.reply(toApplicationShouldTerminate: false)
                            return
                        case .reprompt(let remaining):
                            switch store.presentUnsavedChangesAlert(count: remaining, context: .quitApp) {
                            case .cancel:
                                sender.reply(toApplicationShouldTerminate: false)
                                return
                            case .discard:
                                sender.reply(toApplicationShouldTerminate: true)
                                return
                            case .save:
                                continue
                            }
                        }
                    }
                }
                return .terminateLater
            }
        }
    }
}

@main
struct TagCraftApp: App {
    @NSApplicationDelegateAdaptor(TagCraftAppDelegate.self) private var appDelegate
    @State private var store = AppStore()

    var body: some Scene {
        WindowGroup("TagCraft") {
            MainWindowView(store: store)
                .onAppear {
                    appDelegate.store = store
                }
                .task {
                    await store.updater.checkForUpdates(userInitiated: false)
                }
                .alert(
                    String(localized: "Update Available", comment: "Alert title when a newer version of TagCraft is available"),
                    isPresented: Binding(
                        get: { store.updater.showUpdateAlert },
                        set: { store.updater.showUpdateAlert = $0 }
                    ),
                    presenting: store.updater.availableUpdate
                ) { _ in
                    Button(String(localized: "Open Release Page", comment: "Button to open the GitHub Releases page")) {
                        store.updater.openReleasePage()
                    }
                    Button(String(localized: "Copy Homebrew Upgrade Command", comment: "Button to copy brew upgrade command on macOS")) {
                        store.updater.copyBrewUpgradeCommand()
                        store.showToast(String(localized: "Copied: brew upgrade --cask tagcraft", comment: "Toast after copying Homebrew upgrade command"))
                    }
                    Button(String(localized: "Download Update", comment: "Button to download the latest TagCraft release")) {
                        store.updater.openDownload()
                    }
                    Button(String(localized: "Later", comment: "Button to dismiss update alert"), role: .cancel) {}
                } message: { info in
                    let base = String(localized: "TagCraft \(info.version) is available. You are currently running \(store.updater.currentVersion).", comment: "Alert message comparing available and installed versions")
                    if info.notes.isEmpty {
                        Text(base)
                    } else {
                        Text("\(base)\n\n\(info.notes)")
                    }
                }
                .alert(
                    store.updater.statusAlertTitle,
                    isPresented: Binding(
                        get: { store.updater.showStatusAlert },
                        set: { store.updater.showStatusAlert = $0 }
                    )
                ) {
                    Button(String(localized: "OK", comment: "Button to dismiss status alert"), role: .cancel) {}
                } message: {
                    Text(store.updater.statusAlertMessage)
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .defaultSize(width: 1220, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(String(localized: "Check for Updates…", comment: "App menu item to check GitHub Releases for a newer version")) {
                    Task {
                        await store.updater.checkForUpdates(userInitiated: true)
                    }
                }
                .disabled(store.updater.isChecking)
            }
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "Add Files…", comment: "Menu item to add audio files")) {
                    store.presentOpenPanel(foldersOnly: false)
                }
                .keyboardShortcut("o", modifiers: [.command])
                .disabled(store.isFileOperationInProgress)

                Button(String(localized: "Open Folder…", comment: "Menu item to open a folder of audio files")) {
                    store.presentOpenPanel(foldersOnly: true)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(store.isFileOperationInProgress)

                Divider()

                Button(String(localized: "Save All Changes", comment: "Menu item to save all modified audio tracks")) {
                    store.saveAllModified()
                }
                .keyboardShortcut("s", modifiers: [.command])
                .disabled(store.modifiedCount == 0 || store.isFileOperationInProgress)
            }

            CommandGroup(after: .pasteboard) {
                Button(String(localized: "Select All Tracks", comment: "Menu item to select all tracks in the list")) {
                    store.selectAll()
                }
                .keyboardShortcut("a", modifiers: [.command])

                Button(String(localized: "Remove Selected from List", comment: "Menu item to remove selected tracks from the working list")) {
                    store.removeSelectedFromList()
                }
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

                Button(String(localized: "Tags from Filename / Path…", comment: "Menu item to extract tags from filenames and paths")) {
                    store.showFilenameToTagsSheet = true
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Find & Replace / Transform…", comment: "Menu item for batch find, replace, and case transforms")) {
                    store.showFindReplaceSheet = true
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Organize / Move to Folders…", comment: "Menu item to organize audio files into folders by template")) {
                    store.presentOrganizeSheet(.files)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty || store.isFileOperationInProgress)

                Button(String(localized: "Rename Folder from Tags…", comment: "Menu item to rename album folders in place using tags")) {
                    store.presentOrganizeSheet(.folders)
                }
                .disabled(store.tracks.isEmpty || store.isFileOperationInProgress)

                Button(String(localized: "Rename Files from Tags…", comment: "Menu item to rename audio files using tags")) {
                    store.showRenameFilesSheet = true
                }
                .disabled(store.tracks.isEmpty || store.isFileOperationInProgress)

                Button(String(localized: "Import from URL…", comment: "Menu item to take tags from a link")) {
                    store.showImportURLSheet = true
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Fetch Lyrics…", comment: "Menu item to find lyrics for tracks")) {
                    store.showFetchLyricsSheet = true
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Export Tracklist…", comment: "Menu item to export tracklist as CSV, M3U8, or TXT")) {
                    store.showExportTracklistSheet = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(store.tracks.isEmpty)

                Button(String(localized: "Clean Junk from Tags", comment: "Menu item to strip junk text and URLs from tags")) {
                    store.cleanJunkFromTracks(onlySelected: store.selectedIDs.count > 1)
                }
                .disabled(store.tracks.isEmpty)

                Divider()

                Button(String(localized: "Revert Unsaved Changes", comment: "Menu item to discard unsaved tag edits")) {
                    store.requestRevertAllTracks()
                }
                .disabled(store.modifiedCount == 0)
            }
        }

        Settings {
            AutoTagSettingsView(store: store)
        }
    }
}
