import Testing

@testable import BifrostModuleHostCore

// What the host hands JavaScriptCore as the user's language, for each locale a parent could send.
@Suite("Host locale")
struct HostLocaleTests {
    @Test(arguments: [
        ("en-GB", "en-GB"), ("de-DE", "de-DE"), ("de", "de"), ("es-419", "es-419"),
        ("zh-Hant-HK", "zh-Hant-HK"), ("sr-Latn", "sr-Latn"), ("fil-PH", "fil-PH"),
        // An identifier in the older style, and a language nobody speaks.
        ("en_GB", "en-GB"), ("zz-ZZ", "zz-ZZ"),
        // Anything after the region goes, and so does a part that's out of place.
        ("en-US-u-hc-h23", "en-US"), ("en-GB-oxendict", "en-GB"), ("en_DE@rg=dezzzz", "en"),
        ("en-GB-", "en-GB"), ("de-DE-AT", "de-DE"), ("de-u-co-phonebk", "de"), ("en-", "en"),
    ])
    func theLanguageKeepsItsScriptAndRegion(_ identifier: String, _ language: String) {
        #expect(HostLocale.language(of: identifier) == language)
    }

    @Test(arguments: [
        "", "-", "-GB", "e", "root", "x-private", "not a locale!", "12-GB", "e\u{301}n-GB",
        "\u{FF45}\u{FF4E}-GB", "en\nGB", "\u{0}", String(repeating: "a", count: 5_000),
    ])
    func anythingElseHasNoLanguage(_ identifier: String) {
        #expect(HostLocale.language(of: identifier) == nil)
    }
}
