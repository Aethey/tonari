import Foundation

nonisolated enum TonariLanguage: String, CaseIterable, Sendable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"

    private static let bundles: [TonariLanguage: Bundle] = Dictionary(uniqueKeysWithValues: allCases.compactMap { language in
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return nil }
        return (language, bundle)
    })

    static var preferred: Self {
        for identifier in Locale.preferredLanguages {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .simplifiedChinese
            case "en": return .english
            case "ja": return .japanese
            default: continue
            }
        }
        return .english
    }

    var locale: Locale { Locale(identifier: rawValue) }

    var name: String {
        switch self {
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        }
    }

    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let english = Self.bundles[.english] ?? .main
        let fallback = english.localizedString(forKey: key, value: nil, table: nil)
        let format = Self.bundles[self]?.localizedString(forKey: key, value: fallback, table: nil) ?? fallback
        return arguments.isEmpty ? format : String(format: format, locale: locale, arguments: arguments)
    }
}
