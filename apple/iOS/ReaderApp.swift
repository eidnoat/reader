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
            .onOpenURL { url in
                pendingOpenUrl = url
            }
        }
    }
}
