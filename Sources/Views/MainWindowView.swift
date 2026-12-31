import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct MainWindowView: View {
    @Bindable var store: AppStore
    @State private var isDropTargeted = false

    public var body: some View {
        ZStack {
            VStack(spacing: 0) {
                TopToolbarView(store: store)

                if store.tracks.isEmpty {
                    EmptyDropZoneView(store: store, isTargeted: isDropTargeted)
                } else {
                    HStack(spacing: 0) {
                        TrackListView(store: store)
                            .frame(minWidth: 560, maxWidth: .infinity, maxHeight: .infinity)

                        if store.showInspector {
                            Divider().opacity(0.5)
                            InspectorView(store: store)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                }

                MiniPlayerBar(store: store)
            }

            // Full-window drop overlay when tracks are already loaded
            if isDropTargeted && !store.tracks.isEmpty {
                ZStack {
                    Color.black.opacity(0.28)
                    VStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(TC.accent)
                        Text("Drop files or folders to add them to the list", comment: "Overlay prompt when dragging audio files over the window")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 34)
                    .padding(.vertical, 26)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(TC.accent, lineWidth: 2)
                    )
                    .shadow(radius: 24)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // Loading indicator for very large folder imports
            if store.isImporting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Loading audio files…", comment: "Loading indicator while reading audio files")
                        .font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 12)
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .background(WindowCloseInterceptor(store: store))
        .tint(TC.accent)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers: providers)
        }
        .sheet(isPresented: $store.showCoverGallery) {
            CoverGallerySheet(store: store)
        }
        .sheet(isPresented: $store.showFilenameToTagsSheet) {
            FilenameToTagsSheet(store: store)
        }
        .sheet(isPresented: $store.showFindReplaceSheet) {
            FindReplaceSheet(store: store)
        }
        .sheet(isPresented: $store.showOrganizeFilesSheet) {
            OrganizeFilesSheet(store: store)
        }
        .sheet(isPresented: $store.showImportURLSheet) {
            ImportURLSheet(store: store)
        }
        .sheet(isPresented: $store.showFetchLyricsSheet) {
            FetchLyricsSheet(store: store)
        }
        .sheet(isPresented: $store.showExportTracklistSheet) {
            ExportTracklistSheet(store: store)
        }
        .sheet(isPresented: $store.showRenameFilesSheet) {
            RenameFilesSheet(store: store)
        }
        .onKeyPress(.upArrow) {
            if !isEditingTextField() {
                store.selectAdjacent(delta: -1)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.downArrow) {
            if !isEditingTextField() {
                store.selectAdjacent(delta: 1)
                return .handled
            }
            return .ignored
        }
        .onKeyPress(.space) {
            if !isEditingTextField() {
                if store.player.isPlaying, let playing = store.playingTrack {
                    store.player.togglePlay(track: playing)
                    return .handled
                } else if let track = store.singleSelectedTrack ?? store.playingTrack ?? store.tracks.first {
                    store.player.togglePlay(track: track)
                    return .handled
                }
            }
            return .ignored
        }
    }

    private func isEditingTextField() -> Bool {
        if let responder = NSApp.keyWindow?.firstResponder {
            return responder is NSTextView
        }
        return false
    }

    private func handleFileDrop(providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in validProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            await store.importURLs(urls)
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

private final class WindowCloseDelegateProxy: NSObject, NSWindowDelegate {
    weak var originalDelegate: (any NSWindowDelegate)?
    weak var store: AppStore?

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return true
        }
        return super.responds(to: aSelector) || (originalDelegate?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector != #selector(NSWindowDelegate.windowShouldClose(_:)),
           let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            guard let store else {
                return originalDelegate?.windowShouldClose?(sender) ?? true
            }
            switch store.evaluateCloseGuard() {
            case .allow:
                return originalDelegate?.windowShouldClose?(sender) ?? true
            case .blockBusy:
                store.presentBusyFileOperationAlert()
                return false
            case .promptUnsaved(let count):
                switch store.presentUnsavedChangesAlert(count: count, context: .closeWindow) {
                case .cancel:
                    return false
                case .discard:
                    store.discardUnsavedChangesSilently()
                    return originalDelegate?.windowShouldClose?(sender) ?? true
                case .save:
                    Task { @MainActor in
                        await self.saveAndContinueClose(for: sender, store: store)
                    }
                    return false
                }
            }
        }
    }

    @MainActor
    private func saveAndContinueClose(for sender: NSWindow, store: AppStore) async {
        while true {
            let ok = await store.saveAllModifiedAsync()
            switch store.evaluatePostSaveAction(saveSucceeded: ok) {
            case .proceed:
                sender.close()
                return
            case .abort:
                return
            case .blockBusy:
                store.presentBusyFileOperationAlert()
                return
            case .reprompt(let remaining):
                switch store.presentUnsavedChangesAlert(count: remaining, context: .closeWindow) {
                case .cancel:
                    return
                case .discard:
                    store.discardUnsavedChangesSilently()
                    sender.close()
                    return
                case .save:
                    continue
                }
            }
        }
    }
}

private struct WindowCloseInterceptor: NSViewRepresentable {
    var store: AppStore

    final class Coordinator {
        let proxy = WindowCloseDelegateProxy()
        weak var attachedWindow: NSWindow?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.proxy.store = store
        DispatchQueue.main.async {
            attach(to: view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.proxy.store = store
        DispatchQueue.main.async {
            attach(to: nsView.window, coordinator: context.coordinator)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let window = coordinator.attachedWindow, window.delegate === coordinator.proxy {
            window.delegate = coordinator.proxy.originalDelegate
        }
        coordinator.attachedWindow = nil
    }

    private func attach(to window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        if coordinator.attachedWindow === window, window.delegate === coordinator.proxy {
            return
        }
        if window.delegate !== coordinator.proxy {
            coordinator.proxy.originalDelegate = window.delegate
            window.delegate = coordinator.proxy
        }
        coordinator.attachedWindow = window
    }
}
