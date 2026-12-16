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
