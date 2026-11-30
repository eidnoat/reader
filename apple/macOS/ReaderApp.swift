import AppKit
import SwiftUI

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let closingWindow = note.object as? NSWindow,
                  closingWindow.level == .normal,
                  !(closingWindow is NSPanel),
                  closingWindow.canBecomeMain
            else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                let hasRemainingAppWindow = NSApp.windows.contains { win in
                    win !== closingWindow
                        && win.level == .normal
                        && !(win is NSPanel)
                        && win.canBecomeMain
                        && (win.isVisible || win.isMiniaturized)
                }
                if !hasRemainingAppWindow {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = windowCloseObserver {
            NotificationCenter.default.removeObserver(obs)
            windowCloseObserver = nil
        }
        MainActor.assumeIsolated {
            AppleTtsPlayer.shared.stop()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}

@main
struct ReaderMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var showFileImporter = false
    @State private var pendingOpenUrl: URL? = nil

    var body: some Scene {
        Window(L10n.string("app_name"), id: MacSceneID.library) {
            ReaderRootView(
                showFileImporter: $showFileImporter,
                pendingOpenUrl: pendingOpenUrl,
                onConsumeOpenUrl: { pendingOpenUrl = nil }
            )
            .frame(minWidth: 880, minHeight: 600)
            .onOpenURL { url in
                pendingOpenUrl = url
            }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1120, height: 740)
        .commands {
            MacAppCommands(showFileImporter: $showFileImporter)
        }

        WindowGroup(id: MacSceneID.reader, for: String.self) { $bookId in
            if let bookId {
                MacReaderWindowRoot(bookId: bookId)
                    .frame(minWidth: 680, minHeight: 520)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 760)

        Settings {
            MacSettingsView(onLibraryChanged: {
                NotificationCenter.default.post(name: .readerLibraryDidChange, object: nil)
            })
        }
    }
}

private struct MacAppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @Binding var showFileImporter: Bool

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L10n.string("library_add_books")) {
                openWindow(id: MacSceneID.library)
                showFileImporter = true
            }
            .keyboardShortcut("o", modifiers: .command)

            Button(L10n.string("library_quick_sync")) {
                NotificationCenter.default.post(name: .readerTriggerSync, object: nil)
            }
            .keyboardShortcut("r", modifiers: .command)
        }

        CommandGroup(after: .windowList) {
            Button(L10n.string("mac_show_library")) {
                openWindow(id: MacSceneID.library)
            }
            .keyboardShortcut("0", modifiers: .command)
        }
    }
}

struct MacReaderWindowRoot: View {
    let bookId: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject private var langManager = AppLanguageManager.shared

    @State private var book: BookSummaryDto?
    @State private var didAttemptLoad = false
    @State private var windowToken = UUID()

    init(bookId: String) {
        self.bookId = bookId
        self._book = State(initialValue: MacOpenBookCache.shared.book(for: bookId))
    }

    var body: some View {
        Group {
            if let book {
                ReaderView(
                    initialBook: book,
                    systemColorScheme: colorScheme,
                    onBack: {
                        dismissWindow(id: MacSceneID.reader, value: bookId)
                    },
                    onLibraryRefreshNeeded: {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            NotificationCenter.default.post(name: .readerLibraryDidChange, object: nil)
                        }
                    }
                )
            } else if didAttemptLoad {
                Color(nsColor: .windowBackgroundColor)
                    .onAppear {
                        dismissWindow(id: MacSceneID.reader, value: bookId)
                    }
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .id("\(langManager.language.rawValue)_\(bookId)")
        .environment(\.locale, langManager.locale)
        .onAppear {
            MacWindowStateTracker.shared.readerWindowOpened(windowToken)
        }
        .onDisappear {
            MacWindowStateTracker.shared.readerWindowClosed(windowToken)
        }
        .task(id: bookId) {
            if book == nil {
                if let cached = MacOpenBookCache.shared.book(for: bookId) {
                    book = cached
                } else if let engine = try? ReaderEngineHolder.shared.engine(),
                          let loaded = try? await engine.getBook(bookId: bookId)
                {
                    MacOpenBookCache.shared.store(loaded)
                    book = loaded
                }
                didAttemptLoad = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readerBookDeleted)) { note in
            if let deletedId = note.userInfo?["bookId"] as? String, deletedId == bookId {
                dismissWindow(id: MacSceneID.reader, value: bookId)
            }
        }
    }
}
