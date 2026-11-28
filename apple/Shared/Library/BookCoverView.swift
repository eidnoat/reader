import SwiftUI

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

struct BookCoverView: View {
    let book: BookSummaryDto
    @State private var loadedImage: Image?

    var body: some View {
        Color.clear
            .aspectRatio(0.70, contentMode: .fit)
            .overlay {
                if let loadedImage {
                    loadedImage
                        .resizable()
                        .scaledToFill()
                } else {
                    let palette = fallbackCoverPalettes[coverPaletteIndex(bookId: book.bookId, count: fallbackCoverPalettes.count)]
                    ZStack(alignment: .bottomLeading) {
                        LinearGradient(
                            colors: [palette.top, palette.bottom],
                            startPoint: .top,
                            endPoint: .bottom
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
            .overlay(alignment: .top) {
                HStack(alignment: .top) {
                    if book.hasFileOnRemote {
                        CloudStatusBadge(remoteOnly: !book.hasLocalFile)
                    }
                    Spacer(minLength: 4)
                    FormatBadge(format: book.format)
                }
                .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .task(id: book.coverPath) {
                await loadCoverIfNeeded()
            }
    }

    private func loadCoverIfNeeded() async {
        guard let path = book.coverPath, !path.isEmpty else {
            loadedImage = nil
            return
        }
        let img: Image? = await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: path),
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path))
            else { return nil }
            return decodePlatformImage(data: data)
        }.value
        loadedImage = img
    }
}

private struct CloudStatusBadge: View {
    let remoteOnly: Bool

    var body: some View {
        Image(systemName: remoteOnly ? "icloud.and.arrow.down" : "checkmark.icloud")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(remoteOnly ? Color(hex: "#242424").opacity(0.82) : Color(hex: "#16120E").opacity(0.68))
            )
            .accessibilityLabel(L10n.string(remoteOnly ? "cover_cloud_download_cd" : "cover_cloud_synced_cd"))
    }
}

private struct FormatBadge: View {
    let format: String

    var body: some View {
        Text(format.uppercased())
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color(hex: "#16120E").opacity(0.72))
            )
    }
}

func decodePlatformImage(data: Data) -> Image? {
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
