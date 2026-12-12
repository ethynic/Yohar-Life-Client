import Foundation

enum AppLanguage: String {
    case system
    case simplifiedChinese = "zh-Hans"

    var locale: Locale {
        Locale(identifier: resolvedIdentifier())
    }

    func resolvedIdentifier(
        supported: [String] = Bundle.main.localizations, preferred: [String] = Locale.preferredLanguages
    ) -> String {
        let fallback = Self.simplifiedChinese.rawValue
        guard self == .system else { return fallback }
        let shipped = supported.filter { $0 != "Base" && $0 != fallback }
        let available = [fallback] + shipped
        for identifier in preferred {
            let requested = Locale.Language(identifier: identifier)
            let matches = available.filter {
                let candidate = Locale.Language(identifier: $0)
                return requested.languageCode == candidate.languageCode && requested.script == candidate.script
            }
            guard let firstMatch = matches.first else { continue }
            return Bundle.preferredLocalizations(from: matches, forPreferences: [identifier])
                .first(where: matches.contains) ?? firstMatch
        }
        return fallback
    }
}

enum SpeechInputLanguage: String, CaseIterable {
    case mandarin = "zh-CN"
    case englishUS = "en-US"
}

enum SpeechLanguagePreference: String {
    case system
    case mandarin = "zh-CN"
    case englishUS = "en-US"

    func resolvedLanguage(preferred: [String] = Locale.preferredLanguages) -> SpeechInputLanguage {
        switch self {
        case .mandarin: return .mandarin
        case .englishUS: return .englishUS
        case .system:
            for identifier in preferred {
                switch Locale.Language(identifier: identifier).languageCode?.identifier {
                case "zh": return .mandarin
                case "en": return .englishUS
                default: continue
                }
            }
            return .mandarin
        }
    }
}
