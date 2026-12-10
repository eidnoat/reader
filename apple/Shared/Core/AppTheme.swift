import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum AppTheme {
    // Light monochrome palette matching Android Theme.kt
    static let lightPrimary = Color(hex: "#1A1A1A")
    static let lightOnPrimary = Color.white
    static let lightSecondary = Color(hex: "#525252")
    static let lightBackground = Color(hex: "#FAFAFA")
    static let lightSurfaceLow = Color(hex: "#F4F4F4")
    static let lightSurface = Color(hex: "#F0F0F0")
    static let lightSurfaceHigh = Color(hex: "#EAEAEA")
    static let lightOnSurface = Color(hex: "#1A1A1A")
    static let lightOnSurfaceVariant = Color(hex: "#616161")
    static let lightOutlineVariant = Color(hex: "#E0E0E0")

    // Dark monochrome palette matching Android Theme.kt
    static let darkPrimary = Color(hex: "#F0F0F0")
    static let darkOnPrimary = Color(hex: "#141414")
    static let darkSecondary = Color(hex: "#B5B5B5")
    static let darkBackground = Color(hex: "#121212")
    static let darkSurfaceLow = Color(hex: "#1A1A1A")
    static let darkSurface = Color(hex: "#1E1E1E")
    static let darkSurfaceHigh = Color(hex: "#262626")
    static let darkOnSurface = Color(hex: "#EBEBEB")
    static let darkOnSurfaceVariant = Color(hex: "#A8A8A8")
    static let darkOutlineVariant = Color(hex: "#2E2E2E")

    static func background(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkBackground : lightBackground
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkSurface : lightSurface
    }

    static func surfaceLow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkSurfaceLow : lightSurfaceLow
    }

    static func surfaceHigh(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkSurfaceHigh : lightSurfaceHigh
    }

    static func primary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkPrimary : lightPrimary
    }

    static func onPrimary(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkOnPrimary : lightOnPrimary
    }

    static func onSurface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkOnSurface : lightOnSurface
    }

    static func onSurfaceVariant(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkOnSurfaceVariant : lightOnSurfaceVariant
    }

    static func outlineVariant(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? darkOutlineVariant : lightOutlineVariant
    }
}

extension Color {
    /// Serializes back to `#RRGGBB` so it round-trips through `init(hex:)` and storage.
    var hexString: String {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #elseif canImport(AppKit)
        let c = NSColor(self).usingColorSpace(.sRGB) ?? NSColor.white
        let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
        #else
        let r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1
        #endif
        return String(format: "#%02X%02X%02X",
                      Int((max(0, min(1, r)) * 255).rounded()),
                      Int((max(0, min(1, g)) * 255).rounded()),
                      Int((max(0, min(1, b)) * 255).rounded()))
    }

    init(hex: String, fallback: Color = Color(red: 0.96, green: 0.94, blue: 0.88)) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16)
        else {
            self = fallback
            return
        }
        if cleaned.count == 8 {
            let a = Double((value >> 24) & 0xFF) / 255.0
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self = Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        } else {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self = Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        }
    }

    static func lerp(_ a: Color, _ b: Color, fraction: CGFloat) -> Color {
        let t = max(0, min(1, fraction))
        #if canImport(UIKit)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 1
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 1
        UIColor(a).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(b).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(.sRGB,
                     red: Double(r1 + (r2 - r1) * t),
                     green: Double(g1 + (g2 - g1) * t),
                     blue: Double(b1 + (b2 - b1) * t),
                     opacity: Double(a1 + (a2 - a1) * t))
        #elseif canImport(AppKit)
        let c1 = NSColor(a).usingColorSpace(.sRGB) ?? NSColor.white
        let c2 = NSColor(b).usingColorSpace(.sRGB) ?? NSColor.black
        return Color(.sRGB,
                     red: Double(c1.redComponent + (c2.redComponent - c1.redComponent) * t),
                     green: Double(c1.greenComponent + (c2.greenComponent - c1.greenComponent) * t),
                     blue: Double(c1.blueComponent + (c2.blueComponent - c1.blueComponent) * t),
                     opacity: Double(c1.alphaComponent + (c2.alphaComponent - c1.alphaComponent) * t))
        #endif
    }
}

private struct ReaderToastModifier: ViewModifier {
    @Binding var message: String?
    let duration: TimeInterval
    let bottomPadding: CGFloat
    let foreground: Color?
    let background: Color?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let toast = message {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(foreground ?? Color.primary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background {
                            if let background {
                                Capsule(style: .continuous)
                                    .fill(background)
                                    .shadow(color: Color.black.opacity(0.16), radius: 10, y: 4)
                            } else {
                                Capsule(style: .continuous)
                                    .fill(.regularMaterial)
                                    .shadow(color: Color.black.opacity(0.14), radius: 10, y: 4)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, bottomPadding)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: message)
            .task(id: message) {
                guard let current = message else { return }
                let nanos = UInt64(max(0.4, duration) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                if message == current {
                    withAnimation(.easeOut(duration: 0.2)) {
                        message = nil
                    }
                }
            }
    }
}

extension View {
    func readerToast(
        message: Binding<String?>,
        duration: TimeInterval = 2.4,
        bottomPadding: CGFloat = 18,
        foreground: Color? = nil,
        background: Color? = nil
    ) -> some View {
        modifier(
            ReaderToastModifier(
                message: message,
                duration: duration,
                bottomPadding: bottomPadding,
                foreground: foreground,
                background: background
            )
        )
    }
}
