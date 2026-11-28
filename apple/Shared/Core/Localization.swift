import Foundation

enum L10n {
    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: .main, comment: "")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = NSLocalizedString(key, bundle: .main, comment: "")
        return String(format: template, locale: Locale.current, arguments: args)
    }
}

func formatFileSize(_ bytes: Int64) -> String {
    let kb = 1024.0
    let mb = kb * 1024.0
    let b = Double(max(0, bytes))
    if b >= mb {
        return String(format: "%.1f MB", b / mb)
    } else if b >= kb {
        return String(format: "%.0f KB", b / kb)
    } else {
        return "\(Int(b)) B"
    }
}
