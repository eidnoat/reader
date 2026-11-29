import SwiftUI

enum AppRoute: Equatable {
    case library
    case settings
    case reader(BookSummaryDto)
}

struct ReaderRootView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var langManager = AppLanguageManager.shared
    @StateObject private var libraryVM = LibraryViewModel()
    @State private var route: AppRoute = .library
    @Binding var showFileImporter: Bool
    var pendingOpenUrl: URL? = nil
    var onConsumeOpenUrl: () -> Void = {}

    var body: some View {
        Group {
            switch route {
            case .library:
                LibraryView(
                    vm: libraryVM,
                    onOpenBook: { book in
                        route = .reader(book)
                    },
                    onOpenSettings: {
                        route = .settings
                    },
                    showFileImporter: $showFileImporter
                )
            case .settings:
                NavigationStack {
                    SettingsView(
                        onBack: { route = .library },
                        onLibraryChanged: { libraryVM.refreshLibrary(applyRemoteShelfState: true) }
                    )
                }
            case .reader(let book):
                let libVm = libraryVM
                ReaderView(
                    initialBook: book,
                    systemColorScheme: colorScheme,
                    onBack: {
                        route = .library
                        libVm.refreshLibrary(applyRemoteShelfState: true)
                    },
                    onLibraryRefreshNeeded: {
                        libVm.refreshLibrary(applyRemoteShelfState: true)
                    }
                )
            }
        }
        .id(langManager.language.rawValue)
        .environment(\.locale, langManager.locale)
        #if os(macOS)
        .tint(AppTheme.primary(colorScheme))
        #endif
        .onChange(of: pendingOpenUrl) { newUrl in
            if let newUrl {
                route = .library
                libraryVM.importUrls([newUrl])
                onConsumeOpenUrl()
            }
        }
    }
}
