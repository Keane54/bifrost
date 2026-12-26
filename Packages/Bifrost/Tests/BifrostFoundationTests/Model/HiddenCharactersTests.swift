import BifrostFoundation
import BifrostTestSupport
import Testing

// Which characters a text can hold (HiddenCharacters.swift).

// A text of one scalar between a and b.
private func between(_ code: UInt32) -> String {
    guard let scalar = Unicode.Scalar(code) else { return "" }
    return "a\(Character(scalar))b"
}

@Suite("text cleaning")
struct CleanTextTests {
    @Test("clean text keeps tab and LF and turns CRLF and CR into LF")
    func keeps() {
        expectEqual(withoutControlCharacters("a\tb\nc\r\nd\re"), "a\tb\nc\nd\ne")
    }

    @Test("clean text removes C0, C1 and DEL")
    func removes() {
        let removed = Array(0..<9) + Array(0x0b..<0x20).filter { $0 != 0x0d } + Array(0x7f..<0xa0)
        for code in removed {
            expectEqual(withoutControlCharacters(between(UInt32(code))), "ab", "\(code)")
        }
        // A no-break space (U+00A0) and a dash (U+2014) are not control characters. They stay.
        let kept = "a\u{a0}b\u{2014}c"
        expectEqual(withoutControlCharacters(kept), kept)
    }
}

// The one clean of each text from the Live details mod and from the session list.
@Suite("the clean of the texts from other programs")
struct ForeignTextCleanTests {
    @Test(
        "each unsafe character goes",
        arguments: [
            "\u{1B}[31mred", "a\u{85}b", "a\u{9F}b", "a\u{200E}b", "a\u{200F}b", "a\u{061C}b",
            "a\u{2028}b", "a\u{2029}b", "a\u{202E}b", "a\u{2066}b", "a\u{7F}b", "a\tb\nc",
            "a\u{200B}b", "a\u{2060}b", "a\u{2064}b", "a\u{FEFF}b", "a\u{AD}b", "a\u{180E}b",
            "a\u{206A}b", "a\u{206F}b", "a\u{FFF9}b", "a\u{FFFB}b", "a\u{E0001}b", "a\u{E007F}b",
            "a\u{115F}b", "a\u{1160}b", "a\u{3164}b", "a\u{FFA0}b", "a\u{034F}b", "a\u{17B4}b",
            "a\u{17B5}b", "a\u{2065}b", "a\u{1BCA0}b", "a\u{1BCA3}b", "a\u{1D173}b",
            "a\u{1D17A}b",
        ])
    func hidden(text: String) {
        let clean = cleanText(text)
        #expect(!hasUnsafeCharacter(clean))
        #expect(clean.unicodeScalars.count < text.unicodeScalars.count)
    }

    @Test func theLinesOfAnAnswerKeepTheirTabsAndLineBreaks() {
        expectEqual(cleanText("a\tb\nc\u{202E}d\r", lines: true), "a\tb\ncd")
        expectEqual(cleanText("a\tb\nc"), "abc")
    }

    @Test func aTextWithNoHiddenCharacterStaysAsItIs() {
        // The joiners and the variation selectors stay: emoji and some scripts need them.
        let kept = [
            "", "Bash", "claude-opus-5-5", "日本語 ✓ 👩‍💻", "e\u{301}", "क्\u{200D}ष", "a\u{200C}b",
            "\u{2764}\u{FE0F}", "a\u{FE00}",
        ]
        for text in kept {
            expectEqual(cleanText(text), text)
            #expect(!hasUnsafeCharacter(text))
        }
    }
}
