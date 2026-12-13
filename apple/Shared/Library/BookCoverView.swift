import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

private let coverAspectRatio: CGFloat = 0.68

final class BookCoverImageCache: @unchecked Sendable {
    static let shared = BookCoverImageCache()

    #if canImport(UIKit)
    private let cache = NSCache<NSString, UIImage>()
    private var memoryWarningObserver: NSObjectProtocol?
    #elseif canImport(AppKit)
    private let cache = NSCache<NSString, NSImage>()
    #endif

    private init() {
        cache.countLimit = 40
        cache.totalCostLimit = 20 * 1024 * 1024
        #if canImport(UIKit)
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
        #endif
    }

    func cachedImage(forPath path: String?) -> Image? {
        guard let path, !path.isEmpty else { return nil }
        #if canImport(UIKit)
        if let ui = cache.object(forKey: path as NSString) {
            return Image(uiImage: ui)
        }
        return nil
        #elseif canImport(AppKit)
        if let ns = cache.object(forKey: path as NSString) {
            return Image(nsImage: ns)
        }
        return nil
        #else
        return nil
        #endif
    }

    private func downsampleCGImage(at url: URL, maxPixelSize: CGFloat = 420) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    func loadAndCache(path: String) -> Image? {
        if let hit = cachedImage(forPath: path) {
            return hit
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let fileUrl = URL(fileURLWithPath: path)

        #if canImport(UIKit)
        if let cg = downsampleCGImage(at: fileUrl) {
            let ui = UIImage(cgImage: cg)
            let cost = cg.bytesPerRow * cg.height
            cache.setObject(ui, forKey: path as NSString, cost: cost)
            return Image(uiImage: ui)
        }
        guard let data = try? Data(contentsOf: fileUrl),
              let ui = UIImage(data: data)
        else { return nil }
        let cost = ui.cgImage.map { $0.bytesPerRow * $0.height } ?? data.count
        cache.setObject(ui, forKey: path as NSString, cost: cost)
        return Image(uiImage: ui)
        #elseif canImport(AppKit)
        let raw: NSImage
        if let cg = downsampleCGImage(at: fileUrl) {
            raw = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } else if let data = try? Data(contentsOf: fileUrl),
                  let decoded = NSImage(data: data)
        {
            raw = decoded
        } else {
            return nil
        }
        let stored = cropMacCoverToShelfAspect(raw)
        let cost = stored
            .cgImage(forProposedRect: nil, context: nil, hints: nil)
            .map { $0.bytesPerRow * $0.height } ?? (420 * 420 * 4)
        cache.setObject(stored, forKey: path as NSString, cost: cost)
        return Image(nsImage: stored)
        #else
        return nil
        #endif
    }

    #if canImport(AppKit)
    private func cropMacCoverToShelfAspect(_ image: NSImage) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return image
        }
        let bw = CGFloat(cg.width)
        let bh = CGFloat(cg.height)
        guard bw > 0, bh > 0 else { return image }
        let srcRatio = bw / bh
        guard abs(srcRatio - coverAspectRatio) > 0.015 else { return image }
        let cropRect: CGRect
        if srcRatio > coverAspectRatio {
            let targetW = max(1, (bh * coverAspectRatio).rounded())
            cropRect = CGRect(x: ((bw - targetW) / 2).rounded(), y: 0, width: min(targetW, bw), height: bh)
        } else {
            let targetH = max(1, (bw / coverAspectRatio).rounded())
            cropRect = CGRect(x: 0, y: ((bh - targetH) / 2).rounded(), width: bw, height: min(targetH, bh))
        }
        guard let cropped = cg.cropping(to: cropRect) else { return image }
        let width = cropped.width
        let height = cropped.height
        // Copy cropped region into a standalone bitmap so CoreGraphics frees the full parent buffer.
        if width > 0, height > 0,
           let ctx = CGContext(
               data: nil,
               width: width,
               height: height,
               bitsPerComponent: 8,
               bytesPerRow: width * 4,
               space: CGColorSpaceCreateDeviceRGB(),
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           )
        {
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            if let detached = ctx.makeImage() {
                return NSImage(cgImage: detached, size: NSSize(width: width, height: height))
            }
        }
        return NSImage(cgImage: cropped, size: NSSize(width: width, height: height))
    }
    #endif
}

private struct CoverPalette {
    let top: Color
    let bottom: Color
    let accent: Color
}

private let fallbackCoverPalettes: [CoverPalette] = [
    CoverPalette(top: Color(hex: "#4A6B5D"), bottom: Color(hex: "#2D443A"), accent: Color(hex: "#DCEBE3")),
    CoverPalette(top: Color(hex: "#8A5A44"), bottom: Color(hex: "#563425"), accent: Color(hex: "#F6E3D7")),
    CoverPalette(top: Color(hex: "#435B7D"), bottom: Color(hex: "#283952"), accent: Color(hex: "#DCE7F7")),
    CoverPalette(top: Color(hex: "#7B5770"), bottom: Color(hex: "#4D3346"), accent: Color(hex: "#F4E1EE")),
    CoverPalette(top: Color(hex: "#7E6B3E"), bottom: Color(hex: "#4D4021"), accent: Color(hex: "#F5ECD6")),
    CoverPalette(top: Color(hex: "#55606E"), bottom: Color(hex: "#313944"), accent: Color(hex: "#E1E7EE")),
]

private func coverPaletteIndex(bookId: String, count: Int) -> Int {
    guard count > 0 else { return 0 }
    var hash: UInt64 = 14695981039346656037
    for byte in bookId.utf8 {
        hash ^= UInt64(byte)
        hash &*= 1099511628211
    }
    return Int(hash % UInt64(count))
}

private struct FallbackCoverArtView: View {
    let book: BookSummaryDto

    var body: some View {
        let palette = fallbackCoverPalettes[coverPaletteIndex(bookId: book.bookId, count: fallbackCoverPalettes.count)]
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [palette.top, palette.bottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(3)
                Text(book.author)
                    .font(.system(size: 11))
                    .foregroundColor(palette.accent)
                    .lineLimit(1)
            }
            .padding(10)
        }
    }
}

struct BookCoverView: View {
    @Environment(\.colorScheme) private var colorScheme
    let book: BookSummaryDto
    @State private var loadedImage: Image?

    init(book: BookSummaryDto) {
        self.book = book
        self._loadedImage = State(initialValue: BookCoverImageCache.shared.cachedImage(forPath: book.coverPath))
    }

    private var pageEdgeThickness: CGFloat {
        if let pages = book.pageCount {
            switch pages {
            case 0..<80: return 3.5
            case 80..<250: return 4.5
            default: return 5.5
            }
        }
        let mb = Double(book.fileSize) / (1024.0 * 1024.0)
        if mb < 0.8 { return 3.5 }
        if mb < 5.0 { return 4.5 }
        return 5.5
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let edgeWidth = pageEdgeThickness

        ZStack(alignment: .trailing) {
            // Physical page-stack block peeking out on the right edge behind the front cover
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(hex: "#B5ACA0"), Color(hex: "#8E8579"), Color(hex: "#675F56")]
                            : [Color(hex: "#FAF7F0"), Color(hex: "#EAE3D5"), Color(hex: "#D7CFC0")],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay(alignment: .trailing) {
                    HStack(spacing: 1) {
                        Rectangle()
                            .fill(Color.black.opacity(isDark ? 0.28 : 0.08))
                            .frame(width: 0.5)
                        Rectangle()
                            .fill(Color.black.opacity(isDark ? 0.22 : 0.06))
                            .frame(width: 0.5)
                    }
                    .padding(.trailing, 1.5)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.10),
                            lineWidth: 0.5
                        )
                )
                .padding(.vertical, 1.5)
                .padding(.leading, 3)

            // Front cover
            Color.clear
                .aspectRatio(coverAspectRatio, contentMode: .fit)
                .overlay {
                    if let loadedImage {
                        loadedImage
                            .resizable()
                            .scaledToFill()
                    } else {
                        FallbackCoverArtView(book: book)
                    }
                }
                // Spine crease + subtle diagonal cover sheen
                .overlay(alignment: .leading) {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(isDark ? 0.36 : 0.22), location: 0.0),
                            .init(color: .white.opacity(isDark ? 0.26 : 0.28), location: 0.28),
                            .init(color: .black.opacity(isDark ? 0.36 : 0.22), location: 0.55),
                            .init(color: .white.opacity(isDark ? 0.14 : 0.12), location: 0.78),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 8)
                    .allowsHitTesting(false)
                }
                .overlay {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDark ? 0.11 : 0.12),
                            Color.white.opacity(0.01),
                            Color.black.opacity(isDark ? 0.18 : 0.06),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topLeading) {
                    if book.hasFileOnRemote {
                        CloudStatusBadge(remoteOnly: !book.hasLocalFile)
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: isDark
                                    ? [Color.white.opacity(0.28), Color.white.opacity(0.10)]
                                    : [Color.black.opacity(0.08), Color.black.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: isDark ? 0.75 : 0.5
                        )
                )
                .shadow(
                    color: Color.black.opacity(isDark ? 0.62 : 0.18),
                    radius: isDark ? 2.5 : 2,
                    x: 1.5,
                    y: 0
                )
                .padding(.trailing, edgeWidth)
        }
        .aspectRatio(coverAspectRatio, contentMode: .fit)
        .task(id: book.coverPath) {
            await loadCoverIfNeeded()
        }
    }

    private func loadCoverIfNeeded() async {
        guard let path = book.coverPath, !path.isEmpty else {
            loadedImage = nil
            return
        }
        if let hit = BookCoverImageCache.shared.cachedImage(forPath: path) {
            loadedImage = hit
            return
        }
        let img: Image? = await Task.detached(priority: .utility) {
            BookCoverImageCache.shared.loadAndCache(path: path)
        }.value
        loadedImage = img
    }
}

/// Full-bleed cover surface used during the macOS hero transition.
/// Omits `.aspectRatio(...)` and badges, and reads synchronously from `BookCoverImageCache`
/// so frame 0 aligns pixel-for-pixel with the shelf cover with zero sidebars or async flicker.
struct BookCoverHeroSurface: View {
    let book: BookSummaryDto
    private let coverImage: Image?

    init(book: BookSummaryDto) {
        self.book = book
        if let path = book.coverPath, !path.isEmpty {
            self.coverImage = BookCoverImageCache.shared.cachedImage(forPath: path)
                ?? BookCoverImageCache.shared.loadAndCache(path: path)
        } else {
            self.coverImage = nil
        }
    }

    var body: some View {
        if let coverImage {
            coverImage
                .resizable()
        } else {
            FallbackCoverArtView(book: book)
        }
    }
}

private struct CloudStatusBadge: View {
    let remoteOnly: Bool

    var body: some View {
        Image(systemName: remoteOnly ? "icloud.and.arrow.down" : "checkmark.icloud")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(remoteOnly ? 0.55 : 0.35))
                    )
            )
            .accessibilityLabel(L10n.string(remoteOnly ? "cover_cloud_download_cd" : "cover_cloud_synced_cd"))
    }
}

func decodePlatformImage(data: Data, maxPixelSize: Int = 2048) -> Image? {
    if let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
       let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
           kCGImageSourceCreateThumbnailFromImageAlways: true,
           kCGImageSourceCreateThumbnailWithTransform: true,
           kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
           kCGImageSourceShouldCacheImmediately: true,
       ] as CFDictionary) {
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cg))
        #elseif canImport(AppKit)
        return Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
        #endif
    }
    #if canImport(UIKit)
    if let ui = UIImage(data: data) {
        return Image(uiImage: ui)
    }
    return nil
    #elseif canImport(AppKit)
    if let ns = NSImage(data: data) {
        return Image(nsImage: ns)
    }
    return nil
    #else
    return nil
    #endif
}

private final class CoverGlowColorCache: @unchecked Sendable {
    static let shared = CoverGlowColorCache()
    private let lock = NSLock()
    private var cache: [String: (r: Double, g: Double, b: Double)] = [:]

    func rgb(forPath path: String) -> (r: Double, g: Double, b: Double)? {
        lock.lock()
        let hit = cache[path]
        lock.unlock()
        if let hit { return hit }

        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 24,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else { return nil }

        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium
        ctx.draw(thumb, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        let rgb = (Double(pixel[0]) / 255.0, Double(pixel[1]) / 255.0, Double(pixel[2]) / 255.0)
        lock.lock()
        if cache.count >= 256 {
            cache.removeAll()
        }
        cache[path] = rgb
        lock.unlock()
        return rgb
    }
}

struct BookshelfBackdropView: View {
    @Environment(\.colorScheme) private var colorScheme
    let firstBook: BookSummaryDto?

    @State private var glowRgb: (r: Double, g: Double, b: Double)? = nil

    private var defaultGlowColor: Color {
        colorScheme == .dark
            ? Color(red: 0.44, green: 0.50, blue: 0.58)
            : Color(red: 0.76, green: 0.67, blue: 0.54)
    }

    private var ambientGlowColor: Color {
        guard let rgb = glowRgb else { return defaultGlowColor }
        let lum = 0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b
        if colorScheme == .dark {
            // Boost overly dark covers so they still cast a subtle luminous tint in dark mode.
            let boost = lum < 0.25 ? (0.32 - lum) : 0.0
            return Color(
                red: min(1.0, rgb.r + boost),
                green: min(1.0, rgb.g + boost),
                blue: min(1.0, rgb.b + boost)
            )
        }
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let topBg = isDark ? Color(hex: "#1A1917") : Color(hex: "#F8F6F1")
        let bottomBg = isDark ? Color(hex: "#111110") : Color(hex: "#EFECE4")

        ZStack {
            LinearGradient(
                colors: [topBg, bottomBg],
                startPoint: .top,
                endPoint: .bottom
            )

            Image("tex_paper_warm")
                .resizable(resizingMode: .tile)
                .opacity(isDark ? 0.035 : 0.085)

            GeometryReader { geo in
                let radius = max(geo.size.width, geo.size.height) * 0.62
                RadialGradient(
                    colors: [
                        ambientGlowColor.opacity(isDark ? 0.20 : 0.14),
                        ambientGlowColor.opacity(isDark ? 0.06 : 0.04),
                        .clear,
                    ],
                    center: UnitPoint(x: 0.5, y: 0.08),
                    startRadius: 10,
                    endRadius: max(180, radius)
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.45), value: glowRgb.map { "\($0.r),\($0.g),\($0.b)" } ?? "")
        .task(id: "\(firstBook?.bookId ?? "")|\(firstBook?.coverPath ?? "")") {
            guard let path = firstBook?.coverPath, !path.isEmpty else {
                glowRgb = nil
                return
            }
            let sampled = await Task.detached(priority: .utility) {
                CoverGlowColorCache.shared.rgb(forPath: path)
            }.value
            if !Task.isCancelled {
                glowRgb = sampled
            }
        }
    }
}
