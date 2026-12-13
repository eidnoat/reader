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

    /// The style last reported, so duplicate observations are collapsed into one post.
    private static var lastKnownIsDark: Bool?

    /// Reports a new system style, posting only on an actual light/dark flip.
    static func report(_ isDark: Bool) {
        guard lastKnownIsDark != isDark else { return }
        lastKnownIsDark = isDark
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    private static var macObserver: NSObjectProtocol?

    /// macOS posts a distributed notification when the interface style flips. iOS has no
    /// equivalent, so it uses `SystemAppearanceObserver` instead. Idempotent.
    static func startObserving() {
        #if os(macOS)
        guard macObserver == nil else { return }
        macObserver = DistributedNotificationCenter.default.addObserver(
            forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { _ in
            report(isDark)
        }
        #endif
    }

    static var isDark: Bool {
        #if os(macOS)
        let match = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        return match == .darkAqua
        #else
        // The screen's traits, not a window's or the current context's: a window's style
        // is what this app forces with preferredColorScheme, so it reports that instead
        // of the OS setting.
        UIScreen.main.traitCollection.userInterfaceStyle == .dark
        #endif
    }
}

#if os(iOS)
/// Attaches a view controller to SwiftUI purely to observe trait changes.
///
/// UIKit does not post a general notification for light/dark changes, so the only
/// reliable signal is `traitCollectionDidChange` on a view controller in the hierarchy.
/// An earlier attempt used a notification name that does not exist on iOS.
struct SystemAppearanceObserver: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        ObserverController()
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    final class ObserverController: UIViewController {
        override func traitCollectionDidChange(_ previous: UITraitCollection?) {
            super.traitCollectionDidChange(previous)
            guard previous?.userInterfaceStyle != traitCollection.userInterfaceStyle else { return }
            SystemAppearance.report(traitCollection.userInterfaceStyle == .dark)
        }
    }
}
#endif
