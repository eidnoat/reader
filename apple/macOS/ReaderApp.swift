import SwiftUI

@main
struct ReaderMacApp: App {
    @State private var showFileImporter = false
    @State private var pendingOpenUrl: URL? = nil

    var body: some Scene {
        WindowGroup {
            ReaderRootView(
                showFileImporter: $showFileImporter,
                pendingOpenUrl: pendingOpenUrl,
                onConsumeOpenUrl: { pendingOpenUrl = nil }
            )
            .frame(minWidth: 820, minHeight: 580)
            .onOpenURL { url in
                pendingOpenUrl = url
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button(L10n.string("library_add_books")) {
                    showFileImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)
            }
        }
    }
}
