import Foundation

enum TranslationHelpers {
    static let commonTargetLangs: [String] = [
        "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "ru",
    ]

    static let openAiDefaultBaseUrl = "https://api.openai.com/v1"
    static let openAiDefaultModel = "gpt-4o-mini"

    static func isTranslationAvailable(_ cfg: TranslationConfigDto?, apiKey: String) -> Bool {
        guard let cfg, cfg.enabled, cfg.lastTestOk else { return false }
        let url = cfg.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = cfg.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !model.isEmpty else { return false }
        if cfg.preset != "custom", apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if cfg.syncState == "needsPassphraseUnlock" {
            return false
        }
        return true
    }

    static func connectionFieldsChanged(
        saved: TranslationConfigDto,
        savedApiKey: String,
        savedHeadersSignature: String,
        draftPreset: String,
        draftBaseUrl: String,
        draftModel: String,
        draftApiKey: String,
        draftHeadersSignature: String
    ) -> Bool {
        saved.preset != draftPreset
            || saved.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                != draftBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            || saved.model.trimmingCharacters(in: .whitespacesAndNewlines)
                != draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
            || savedApiKey != draftApiKey
            || savedHeadersSignature != draftHeadersSignature
    }

    static func canSaveDraft(
        draftPreset: String,
        draftBaseUrl: String,
        draftModel: String,
        draftApiKey: String,
        testedOkForCurrentDraft: Bool
    ) -> Bool {
        let urlOk = !draftBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let modelOk = !draftModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard urlOk, modelOk else { return false }
        if draftPreset != "custom",
           draftApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return false
        }
        return testedOkForCurrentDraft
    }

    static func targetLangDisplayName(_ code: String, isZh: Bool? = nil) -> String {
        let zh = isZh ?? (Locale.preferredLanguages.first?.hasPrefix("zh") ?? false)
        switch code {
        case "zh-Hans": return zh ? "中文（简体）" : "Chinese (Simplified)"
        case "zh-Hant": return zh ? "中文（繁體）" : "Chinese (Traditional)"
        case "en": return zh ? "英语" : "English"
        case "ja": return zh ? "日语" : "Japanese"
        case "ko": return zh ? "韩语" : "Korean"
        case "fr": return zh ? "法语" : "French"
        case "de": return zh ? "德语" : "German"
        case "es": return zh ? "西班牙语" : "Spanish"
        case "ru": return zh ? "俄语" : "Russian"
        default: return code
        }
    }

    static func mapErrorCode(_ error: Error) -> String {
        if let trErr = error as? TranslationFfiError {
            switch trErr {
            case .NotConfigured: return "notConfigured"
            case .InvalidInput: return "invalidInput"
            case .Auth: return "auth"
            case .Quota: return "quota"
            case .ModelNotFound: return "modelNotFound"
            case .BadResponse: return "badResponse"
            case .Timeout: return "timeout"
            case .Cancelled: return "cancelled"
            case .BadPassphrase: return "badPassphrase"
            case .Storage: return "storage"
            case .Network: return "network"
            }
        }
        return "network"
    }

    static func localizedErrorText(_ error: Error) -> String {
        switch mapErrorCode(error) {
        case "invalidInput": return L10n.string("translation_err_invalid_input")
        case "auth": return L10n.string("translation_err_auth")
        case "quota": return L10n.string("translation_err_quota")
        case "modelNotFound": return L10n.string("translation_err_model")
        case "badResponse": return L10n.string("translation_err_bad_response")
        case "timeout": return L10n.string("translation_err_timeout")
        case "badPassphrase": return L10n.string("translation_err_bad_passphrase")
        case "notConfigured": return L10n.string("translation_err_not_configured")
        default: return L10n.string("translation_err_network")
        }
    }
}
