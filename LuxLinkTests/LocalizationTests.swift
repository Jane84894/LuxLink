import Testing
@testable import LuxLinkCore

struct LocalizationTests {
    @Test func resolvesPreferredAndExplicitLanguages() {
        #expect(AppLanguage.resolve(.system, preferredLanguages: ["fr-FR", "ja-JP"]) == .japanese)
        #expect(AppLanguage.resolve(.system, preferredLanguages: ["zh-HK"]) == .simplifiedChinese)
        #expect(AppLanguage.resolve(.system, preferredLanguages: ["es-MX"]) == .spanish)
        #expect(AppLanguage.resolve(.system, preferredLanguages: ["fr-FR"]) == .english)
        #expect(AppLanguage.resolve(.korean, preferredLanguages: ["en-US"]) == .korean)
    }

    @Test func looksUpEachPackagedLanguage() {
        let labels = AppLanguage.allCases.filter { $0 != .system }.map {
            L10n.text("主设置", language: $0)
        }
        #expect(Set(labels).count == 5)
        #expect(L10n.text("主设置", language: .english) == "Main Settings")
        #expect(L10n.text("untranslated.test.key", language: .korean) == "untranslated.test.key")
    }

    @Test func insertsArgumentsInTranslatedOrder() {
        #expect(L10n.render("{1}% / {0} / {1}", arguments: ["{1}", "50"]) == "50% / {1} / 50")
    }
}
