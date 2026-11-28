import Foundation

#if canImport(UIKit)
import UIKit
#endif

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
        let opened = try ReaderEngine.open(
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            nativeLibDir: nativeLibDir
        )
        cachedEngine = opened
        return opened
    }
}
