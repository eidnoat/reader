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
            // A reader in System mode has to learn that the OS switched appearance,
            // but its own .preferredColorScheme hides the change from the environment.
            // This invisible controller observes the real trait changes for us.
            .background(SystemAppearanceObserver().frame(width: 0, height: 0))
            .onOpenURL { url in
                pendingOpenUrl = url
            }
        }
    }
}
