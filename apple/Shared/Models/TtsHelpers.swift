import Foundation

let MIN_TTS_RATE: Double = 0.5
let MAX_TTS_RATE: Double = 3.0

func clampTtsRate(_ rate: Double) -> Double {
    min(MAX_TTS_RATE, max(MIN_TTS_RATE, rate))
}

let SLEEP_TIMER_OPTIONS: [(key: String, l10nKey: String)] = [
    ("off", "tts_sleep_off"),
    ("15m", "tts_sleep_15m"),
    ("30m", "tts_sleep_30m"),
    ("60m", "tts_sleep_60m"),
    ("chapter", "tts_sleep_chapter"),
]

func sleepDurationSeconds(mode: String) -> TimeInterval? {
    switch mode {
    case "15m": return 15 * 60
    case "30m": return 30 * 60
    case "60m": return 60 * 60
    default: return nil
    }
}

func voiceLocaleGroup(_ lang: String) -> String {
    let low = lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if low.hasPrefix("zh") { return "中文" }
    if low.hasPrefix("en") { return "English" }
    if low.hasPrefix("ja") || low.hasPrefix("ko") { return "日韩" }
    return "其他"
}

func previewSampleText(lang: String) -> String {
    let low = lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if low.hasPrefix("zh") { return "你好，欢迎使用轻量电子书阅读器语音朗读功能。" }
    if low.hasPrefix("ja") { return "こんにちは、音声読み上げ機能のテストです。" }
    if low.hasPrefix("ko") { return "안녕하세요, 음성 읽기 기능 테스트입니다." }
    if low.hasPrefix("fr") { return "Bonjour, ceci est un test de lecture vocale." }
    if low.hasPrefix("de") { return "Hallo, dies ist ein Test der Vorlesefunktion." }
    if low.hasPrefix("es") { return "Hola, esta es una prueba de lectura en voz alta." }
    if low.hasPrefix("ru") { return "Здравствуйте, это проверка функции чтения вслух." }
    return "Hello, this is a voice preview from Reader."
}

func formatRemainingTimer(seconds: TimeInterval) -> String {
    let totalSec = max(0, Int(ceil(seconds)))
    let mins = totalSec / 60
    let secs = totalSec % 60
    return String(format: "%02d:%02d", mins, secs)
}

func findStartingSentenceIndex(sentences: [String], visibleSnippet: String?) -> Int {
    guard !sentences.isEmpty, let visibleSnippet, !visibleSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return 0
    }
    let stripSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{00AD}\u{200B}\u{200C}\u{200D}\u{FEFF}"))
    let normalize: (String) -> String = { s in
        s.components(separatedBy: stripSet).joined().lowercased()
    }
    let normSnippet = normalize(visibleSnippet)
    guard normSnippet.count >= 2 else { return 0 }
    let probes = [16, 10, 5]
        .filter { normSnippet.count >= $0 }
        .map { String(normSnippet.prefix($0)) } + [normSnippet]
    let normSentences = sentences.map(normalize)
    for probe in probes {
        if let exact = normSentences.firstIndex(where: { $0.contains(probe) }) {
            return exact
        }
    }
    // Fallback 1: check adjacent sentence pairs in case snippet spans a sentence boundary.
    if normSentences.count >= 2 {
        for probe in probes.prefix(2) {
            for i in 0..<(normSentences.count - 1) {
                let joined = normSentences[i] + normSentences[i + 1]
                if let range = joined.range(of: probe) {
                    let offset = joined.distance(from: joined.startIndex, to: range.lowerBound)
                    return offset < normSentences[i].count ? i : (i + 1)
                }
            }
        }
    }
    // Fallback 2: strip punctuation/symbols to tolerate minor DOM vs plain-text punctuation differences.
    let stripPunct: (String) -> String = { s in
        String(s.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) })
    }
    let strippedSnippet = stripPunct(normSnippet)
    if strippedSnippet.count >= 4 {
        let strippedProbes = [16, 10, 5]
            .filter { strippedSnippet.count >= $0 }
            .map { String(strippedSnippet.prefix($0)) } + [strippedSnippet]
        let strippedSentences = normSentences.map(stripPunct)
        for probe in strippedProbes {
            if let exact = strippedSentences.firstIndex(where: { $0.contains(probe) }) {
                return exact
            }
        }
    }
    return 0
}

struct TtsUserSettings: Codable, Equatable {
    var voiceId: String = "zh-CN-YunjianNeural"
    var lang: String = "zh-CN"
    var rate: Double = 1.0

    private static let defaultsKey = "reader.tts.settings.v1"

    static func load() -> TtsUserSettings {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              var decoded = try? JSONDecoder().decode(TtsUserSettings.self, from: data)
        else {
            return TtsUserSettings()
        }
        decoded.rate = clampTtsRate(decoded.rate)
        return decoded
    }

    func save() {
        var copy = self
        copy.rate = clampTtsRate(copy.rate)
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
