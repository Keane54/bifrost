// The user's locale as the module host hands it to JavaScriptCore, which has none of its own to go
// by. The locale is input from the parent's line, so only the part JavaScriptCore can use goes on.
package enum HostLocale {
    // The language of an identifier with its script and region, such as "de-DE" or "zh-Hant-HK",
    // or nil for one that doesn't start with a language, such as an empty one. A language that
    // nobody speaks still comes back, as JavaScriptCore falls back to English for that by itself.
    // Anything after the region, such as a calendar, is left out, as JavaScriptCore drops it.
    package static func language(of identifier: String) -> String? {
        let parts = identifier.utf8.split(maxSplits: 3, omittingEmptySubsequences: false) {
            $0 == dash || $0 == underscore
        }
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy(isLetter)
        else { return nil }
        var kept = [first]
        for part in parts.dropFirst() {
            let isScript = kept.count == 1 && part.count == 4 && part.allSatisfy(isLetter)
            let isRegion =
                part.count == 2 && part.allSatisfy(isLetter)
                || part.count == 3 && part.allSatisfy(isDigit)
            guard isScript || isRegion else { break }
            kept.append(part)
            if isRegion { break }
        }
        return kept.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "-")
    }

    private static let dash = UInt8(ascii: "-")
    private static let underscore = UInt8(ascii: "_")

    private static func isLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte | 0x20)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }
}
