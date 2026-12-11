import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The operating system's light/dark appearance, independent of any
/// `.preferredColorScheme` this app applies to a window.
///
/// `ReaderView` forces the reader's scheme from the chosen palette, so reading
/// `@Environment(\.colorScheme)` inside it returns that forced value rather than what
/// the system is actually set to. Under the "System" colour mode that made switching
/// from Light back to System a no-op: the environment still reported light, the palette
/// resolved light, and the page never darkened.
enum SystemAppearance {
    /// Posted when the OS switches between light and dark, so views whose own
    /// `.preferredColorScheme` masks the environment change can still react.
    static let didChangeNotification = Notification.Name("ReaderSystemAppearanceDidChange")

    private static var observer: NSObjectProtocol?

    /// Installs the observer behind `didChangeNotification`. Idempotent.
    static func startObserving() {
        guard observer == nil else { return }
        #if os(macOS)
        observer = DistributedNotificationCenter.default.addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { _ in
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
        #endif
    }

    static var isDark: Bool {
        #if os(macOS)
        let match = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        return match == .darkAqua
        #else
        return UITraitCollection.current.userInterfaceStyle == .dark
        #endif
    }

    /// Resolves the reader's darkness, preferring the real system appearance when the
    /// reader follows the system.
    static func resolveIsDark(colorMode: String, fallbackScheme: ColorScheme) -> Bool {
        switch colorMode {
        case "dark", "oled":
            return true
        case "light":
            return false
        default:
            return isDark
        }
    }
}
