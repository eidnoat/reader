import Foundation
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }
}

final class AppLanguageManager: ObservableObject {
    static let shared = AppLanguageManager()

    private let defaultsKey = "reader.app_language"

    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
        }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
        self.language = AppLanguage(rawValue: saved) ?? .system
    }

    var locale: Locale {
        switch language {
        case .system: return Locale.current
        case .zhHans: return Locale(identifier: "zh-Hans")
        case .en: return Locale(identifier: "en")
        }
    }

    var activeBundle: Bundle {
        switch language {
        case .system:
            return .main
        case .zhHans:
            if let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj"),
               let bundle = Bundle(path: path)
            {
                return bundle
            }
            return .main
        case .en:
            if let path = Bundle.main.path(forResource: "en", ofType: "lproj"),
               let bundle = Bundle(path: path)
            {
                return bundle
            }
            return .main
        }
    }
}

enum L10n {
    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: AppLanguageManager.shared.activeBundle, comment: "")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = NSLocalizedString(key, bundle: AppLanguageManager.shared.activeBundle, comment: "")
        return String(format: template, locale: AppLanguageManager.shared.locale, arguments: args)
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
