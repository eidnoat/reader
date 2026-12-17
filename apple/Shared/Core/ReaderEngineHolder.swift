import Foundation

#if canImport(UIKit)
import UIKit
#endif

extension Notification.Name {
    static let readerVocabDidChange = Notification.Name("com.eidnoat.reader.vocabDidChange")
}

/// Singleton wrapper around the Rust `ReaderEngine`.
final class ReaderEngineHolder {
    static let shared = ReaderEngineHolder()

    private let lock = NSLock()
    private var cachedEngine: ReaderEngine?

    private init() {}

    static var isTabletLike: Bool {
        #if os(macOS)
        return true
        #elseif canImport(UIKit)
        return UIDevice.current.userInterfaceIdiom != .phone
        #else
        return false
        #endif
    }

    /// Keeps the reader's library out of iCloud and iTunes backups.
    ///
    /// Without this, reinstalling the app restores the library, imported books
    /// and reading progress from iCloud, so uninstalling does not clear
    /// anything -- and a library larger than the backup allowance fails the
    /// whole backup silently, which is worse because it looks like it worked.
    /// Cross-device continuity belongs to the sync feature, not to the platform.
    ///
    /// `isExcludedFromBackup` applies to the whole directory, so the books,
    /// database and covers under `dataDir` are all covered by one call. It is
    /// re-applied on every engine creation because `createDirectory` does not
    /// carry the attribute, and the directory may already exist on an upgrade.
    static func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    func engine() throws -> ReaderEngine {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedEngine {
            return existing
        }

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory

        let dataDir = appSupport.appendingPathComponent("Reader/data", isDirectory: true)
        let cacheDir = caches.appendingPathComponent("Reader/cache", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        Self.excludeFromBackup(dataDir)
        // Preferences match Android's sharedpref domain, which the backup rules
        // exclude too. Losing a language choice is trivial; keeping it is not
        // worth a restore that carries settings from a different install.
        if let prefs = fm.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Preferences", isDirectory: true) {
            Self.excludeFromBackup(prefs)
        }

        let nativeLibDir = Bundle.main.privateFrameworksPath ?? Bundle.main.bundlePath
        // The dictionary ships as a read-only bundle resource. When it is absent
        // (e.g. a build without the generated asset) the vocabulary book simply
        // stays disabled rather than failing startup.
        // XcodeGen packages `crates/reader-dict/assets` as a folder reference,
        // so the database sits in an `assets` subdirectory of the bundle. Try
        // the flat location first for builds that copy it to the root.
        let dictPath = Bundle.main.url(forResource: "dict", withExtension: "sqlite")?.path
            ?? Bundle.main.url(
                forResource: "dict",
                withExtension: "sqlite",
                subdirectory: "assets"
            )?.path
        let opened = try ReaderEngine.openWithDict(
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            nativeLibDir: nativeLibDir,
            dictPath: dictPath
        )
        cachedEngine = opened
        return opened
    }
}
