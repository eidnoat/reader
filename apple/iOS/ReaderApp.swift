import SwiftUI

@main
struct ReaderIOSApp: App {
    @State private var showFileImporter = false
    @State private var pendingOpenUrl: URL? = nil

    var body: some Scene {
        WindowGroup {
            ReaderRootView(
                showFileImporter: $showFileImporter,
                pendingOpenUrl: pendingOpenUrl,
                onConsumeOpenUrl: { pendingOpenUrl = nil }
            )
            // Installs the system-appearance observer. Without it a reader in System
            // mode never learned that the OS had switched, so the page and its chrome
            // kept the palette resolved at launch.
            .onAppear { SystemAppearance.startObserving() }
            .onOpenURL { url in
                pendingOpenUrl = url
            }
        }
    }
}
