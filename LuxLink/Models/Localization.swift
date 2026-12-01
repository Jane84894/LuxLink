import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case spanish = "es"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.text("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .spanish: return "Español"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    static func resolve(_ preference: Self, preferredLanguages: [String] = Locale.preferredLanguages) -> Self {
        guard preference == .system else { return preference }

        for identifier in preferredLanguages {
            switch Locale(identifier: identifier).language.languageCode?.identifier {
            case "zh": return .simplifiedChinese
            case "en": return .english
            case "ja": return .japanese
            case "ko": return .korean
            case "es": return .spanish
            default: continue
            }
        }
        return .english
    }
}

enum L10n {
    static let preferenceKey = "LuxLink.appLanguage"

    static var currentLanguage: AppLanguage {
        let saved = UserDefaults.standard.string(forKey: preferenceKey)
        return AppLanguage.resolve(saved.flatMap(AppLanguage.init(rawValue:)) ?? .system)
    }

    private static let bundles: [AppLanguage: Bundle] = {
        #if SWIFT_PACKAGE
        let resources = Bundle.module
        #else
        let resources = Bundle.main
        #endif
        return Dictionary(uniqueKeysWithValues: AppLanguage.allCases.compactMap { language in
            // SwiftPM can lowercase the language folder (zh-hans.lproj).
            let url = resources.url(forResource: language.rawValue, withExtension: "lproj")
                ?? resources.url(forResource: language.rawValue.lowercased(), withExtension: "lproj")
            guard let url,
                  let bundle = Bundle(url: url) else { return nil }
            return (language, bundle)
        })
    }()

    private static let placeholder = #/\{([0-9]+)\}/#

    static func text(_ key: String, language: AppLanguage = currentLanguage) -> String {
        if let bundle = bundles[language], let value = lookup(key, in: bundle) {
            return value
        }
        return bundles[.english].flatMap { lookup(key, in: $0) } ?? key
    }

    private static func lookup(_ key: String, in bundle: Bundle) -> String? {
        let missing = "\u{1F}"
        let value = bundle.localizedString(forKey: key, value: missing, table: nil)
        return value == missing ? nil : value
    }

    static func interpolate(_ key: String, _ arguments: CustomStringConvertible...) -> String {
        render(text(key), arguments: arguments.map(\.description))
    }

    static func render(_ template: String, arguments: [String]) -> String {
        var result = ""
        var start = template.startIndex
        for match in template.matches(of: placeholder) {
            guard let index = Int(match.1), arguments.indices.contains(index) else { continue }
            result += template[start..<match.range.lowerBound]
            result += arguments[index]
            start = match.range.upperBound
        }
        return result + template[start...]
    }
}
