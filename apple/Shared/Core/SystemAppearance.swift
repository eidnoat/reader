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

    /// The style last reported, so unrelated trait notifications are filtered out.
    private static var lastKnownIsDark: Bool?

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
        #else
        // Seed the baseline so the first notification that arrives is compared against
        // the style in effect at launch.
        lastKnownIsDark = (UIApplication.shared.connectedScenes.isEmpty)
            ? nil
            : (windowTraits ?? UITraitCollection.current).userInterfaceStyle == .dark
        // iOS had no observer at all, so in System mode nothing ever re-resolved the
        // palette: the page only picked up the new colours after something else forced
        // a redraw, and the chrome around it never did.
        observer = NotificationCenter.default.addObserver(
            forName: UITraitCollection.traitCollectionDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            // The notification's object is the view or controller whose traits changed,
            // not a UITraitCollection, so its payload cannot be type-checked usefully.
            // Re-read the window traits instead, and only forward a real light/dark flip
            // so unrelated trait changes do not churn the palette.
            let nowDark = (windowTraits ?? UITraitCollection.current).userInterfaceStyle == .dark
            guard nowDark != lastKnownIsDark else { return }
            lastKnownIsDark = nowDark
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
        #endif
    }

    #if os(iOS)
    /// Window traits reflect the system style on the main thread, unlike the trait
    /// collection of whatever context the call happens to run in.
    private static var windowTraits: UITraitCollection? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return (windows.first { $0.isKeyWindow } ?? windows.first)?.traitCollection
    }
    #endif

    static var isDark: Bool {
        #if os(macOS)
        let match = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        return match == .darkAqua
        #else
        (windowTraits ?? UITraitCollection.current).userInterfaceStyle == .dark
        #endif
    }
}
