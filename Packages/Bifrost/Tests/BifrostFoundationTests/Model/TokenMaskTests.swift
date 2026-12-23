import BifrostFoundation
import Testing

// The token mask (docs/behaviour/panels.md, The token mask). Each token of a test is a fake that
// the test makes from a known start and repeated characters. No test holds a real token.

private func fake(_ start: String, _ count: Int, _ character: Character = "A") -> String {
    start + String(repeating: character, count: count)
}

// One fake token of each known form, at the shortest length of its form.
private let knownForms = [
    fake("ghp_", 20), fake("gho_", 24, "b"), fake("ghs_", 30, "7"), fake("ghu_", 20, "z"),
    fake("github_pat_", 20, "B"), fake("github_pat_", 40, "_"), fake("sk-ant-", 20, "a"),
    fake("sk-ant-api03-", 40, "x"), fake("sk-ant-oat01-", 40, "-"), fake("AKIA", 16),
    fake("AKIA", 16, "7"), fake("xoxb-", 10, "1"), fake("xoxa-", 12, "-"), fake("xoxp-", 20, "q"),
    fake("xoxr-", 10, "Z"), fake("ghr_", 20, "r"), fake("xoxs-", 10, "s"),
]

// The two halves of a private key block's lines, kept apart so no line of this file looks like
// a real key to a scanner.
private let keyBegin = "-----BEGIN" + " PRIVATE KEY-----"
private let keyEnd = "-----END" + " PRIVATE KEY-----"
private let keyBody = fake("", 64, "M") + "\n" + fake("", 20, "N")

// One fake of each broad form a module's answers are checked for, Slack's newer forms, JSON web
// tokens and private key blocks included.
private let broadForms = [
    fake("xoxb-", 12, "1"), fake("xoxp-", 20, "q"), fake("xoxa-", 12, "-"),
    fake("xoxe.xoxp-1-", 20, "f"), fake("xoxe-1-", 20, "e"), fake("xapp-1-", 20, "P"),
    fake("xwfp-", 20, "w"), fake("xoxr-", 12, "Z"), fake("xoxs-", 12, "s"), fake("ghp_", 36),
    fake("gho_", 36, "b"), fake("ghs_", 36, "7"), fake("ghu_", 36, "z"), fake("ghr_", 36, "r"),
    fake("github_pat_", 40, "B"), fake("AKIA", 16), fake("sk-ant-api03-", 40, "x"),
    fake("eyJ", 20, "h") + "." + fake("eyJ", 30, "z") + "." + fake("", 24, "s"),
    keyBegin + "\n" + keyBody + "\n" + keyEnd,
    "-----BEGIN RSA" + " PRIVATE KEY-----\r\n" + keyBody
        + "\r\n-----END RSA" + " PRIVATE KEY-----",
]

private let literal = "s3cr3t-value-123"

@Suite("token mask")
struct TokenMaskTests {
    @Test(arguments: knownForms)
    func eachKnownFormOfATokenIsHidden(_ token: String) {
        #expect(TokenMask.mask("bad \(token) end", token: nil) == "bad *** end")
        #expect(TokenMask.mask(token, token: nil) == "***")
    }

    @Test func aTokenThatIsTooShortForItsFormStays() {
        let short = [
            fake("ghp_", 19), fake("github_pat_", 19), fake("sk-ant-", 19), fake("AKIA", 15),
            fake("xoxb-", 9, "1"), fake("ghx_", 30), fake("xoxz-", 20, "1"),
        ]
        for text in short { #expect(TokenMask.mask(text, token: nil) == text) }
    }

    // The forms end at the first character that they do not allow.
    @Test func aTokenNextToOtherTextIsHiddenAndTheTextStays() {
        let token = fake("ghp_", 24)
        #expect(TokenMask.mask("x\(token)-y", token: nil) == "x***-y")
        #expect(TokenMask.mask("(\(token)),\(token).", token: nil) == "(***),***.")
        // An AWS key ID has exactly 16 characters after AKIA, so a 17th stays.
        #expect(TokenMask.mask(fake("AKIA", 17), token: nil) == "***A")
    }

    @Test func aTextWithATokenIsKnown() {
        for token in knownForms { #expect(TokenMask.holdsToken("bad \(token) end")) }
        #expect(!TokenMask.holdsToken("the token goes in GH_TOKEN"))
    }

    @Test func theKnownTokenIsHiddenEachTime() {
        #expect(TokenMask.mask("a tok-1 b tok-1", token: "tok-1") == "a *** b ***")
        // The token is plain text, not a pattern.
        #expect(TokenMask.mask("xa.b*cx axbbc", token: "a.b*c") == "x***x axbbc")
        #expect(TokenMask.mask("abc", token: "") == "abc")
        #expect(TokenMask.mask("abc", token: nil) == "abc")
    }

    @Test func theKnownTokenAndTheKnownFormsAreBothHidden() {
        let text = "one \(fake("ghp_", 24)) two secret-value"
        #expect(TokenMask.mask(text, token: "secret-value") == "one *** two ***")
    }

    // The word stays, so the text keeps its sense.
    @Test func theValueOfABearerHeaderIsHiddenAndTheWordStays() {
        let value = fake("abc.DEF-ghi_jkl~", 8, "m")
        #expect(
            TokenMask.mask("Authorization: Bearer \(value)", token: nil)
                == "Authorization: Bearer ***")
        #expect(TokenMask.mask("bearer  \(value)== end", token: nil) == "bearer  *** end")
        #expect(TokenMask.mask("BEARER \(fake("a+b/", 12))", token: nil) == "BEARER ***")
        // A value of fewer than 16 characters is not a token.
        let short = "Bearer " + fake("", 15, "a")
        #expect(TokenMask.mask(short, token: nil) == short)
    }

    @Test func aTextWithNoSecretStaysTheSame() {
        let texts = [
            "", "Stop", "PostToolUse (mcp__github__create_pull_request)",
            "macOS didn't show a notification.", "ghp_ AKIA xoxb- sk-ant- Bearer",
        ]
        for text in texts { #expect(TokenMask.mask(text, token: nil) == text) }
    }

    // The mask reads Unicode scalars, so a combining mark after a token does not join the last
    // character of the token into one Character that the form does not allow.
    @Test func aCombiningMarkAfterATokenDoesNotStopTheMask() {
        let token = fake("ghp_", 24)
        #expect(TokenMask.mask("\(token)\u{301} end", token: nil) == "***\u{301} end")
        #expect(TokenMask.mask("x tok\u{301}", token: "tok") == "x ***\u{301}")
    }

    @Test(arguments: broadForms)
    func eachBroadFormIsMasked(_ token: String) {
        #expect(TokenMask.mask("a \(token) b", token: nil) == "a *** b")
        #expect(TokenMask.mask("a \(token) b", secrets: []) == "a *** b")
    }

    // A key block with no END line runs to the end of the text, so the rest goes with it, but a
    // header with no key data after it is only a mention and keeps the rest of the text.
    @Test func aCutKeyBlockIsMaskedToTheEnd() {
        let cut = keyBegin + "\n" + fake("", 64, "M")
        #expect(TokenMask.mask("a \(cut)\nb", token: nil) == "a ***")
        #expect(TokenMask.mask("a \(keyBegin)" + fake("", 16, "+"), secrets: []) == "a ***")
        let mention = "Paste the \(keyBegin) header and the lines after it. Then save."
        #expect(TokenMask.mask(mention, secrets: []) == mention)
        #expect(TokenMask.mask("a \(keyBegin)", secrets: []) == "a \(keyBegin)")
        // A mention before a whole block leaves the block masked and the mention as it was.
        let both = "see \(keyBegin) below\n\(keyBegin)\n\(keyBody)\n\(keyEnd) done"
        #expect(TokenMask.mask(both, token: nil) == "see \(keyBegin) below\n*** done")
    }

    // A key inside a JSON or .env value has its line breaks written as \n, sometimes escaped
    // twice, and a cut one still masks to the end.
    @Test func aKeyWithEscapedLineBreaksIsMasked() {
        let cut = keyBegin + "\\n" + fake("", 64, "M") + "\\n" + fake("", 10, "N")
        #expect(TokenMask.mask("{\"key\": \"\(cut)\", \"n\": 1}", token: nil) == "{\"key\": \"***")
        let twice = keyBegin + "\\\\r\\\\n" + fake("", 64, "M")
        #expect(TokenMask.mask("KEY=\(twice) x", secrets: []) == "KEY=***")
        let whole = keyBegin + "\\n" + fake("", 64, "M") + "\\n" + keyEnd
        #expect(TokenMask.mask("{\"key\": \"\(whole)\\n\"}", token: nil) == "{\"key\": \"***\\n\"}")
        let mention = "the \(keyBegin)\\nline comes first, then the rest of the key"
        #expect(TokenMask.mask(mention, secrets: []) == mention)
    }

    // Dropping a hidden separator in the view joins two tokens, and a pattern can stop partway
    // through the second one, so the forms read the real text too and nothing of either shows.
    @Test func twoTokensWithAHiddenSeparatorAreBothMasked() {
        let first = fake("ghp_", 36)
        let second = fake("ghp_", 36, "B")
        for separator in ["\u{200B}", "\r", "\0", "\u{2028}"] {
            #expect(
                TokenMask.mask(first + separator + second, token: nil) == "***\(separator)***")
        }
        #expect(TokenMask.mask(first + second, token: nil) == "***")
        let jwt = fake("eyJ", 20, "h") + "." + fake("eyJ", 30, "z") + "." + fake("", 24, "s")
        let other = fake("eyJ", 20, "j") + "." + fake("eyJ", 30, "y") + "." + fake("", 24, "t")
        #expect(TokenMask.mask("a \(jwt)\u{2028}\(other) b", token: nil) == "a *** b")
    }

    // Two spans that touch become one ***, so the text doesn't show where one secret ends.
    @Test func touchingSecretsBecomeOneMask() {
        #expect(TokenMask.mask("tok-1tok-1 x", token: "tok-1") == "*** x")
        #expect(TokenMask.mask("x\(literal)\(literal)y", secrets: [literal]) == "x***y")
        let token = fake("ghp_", 24)
        #expect(TokenMask.mask("a \(fake("AKIA", 16, "7"))\(token) b", token: nil) == "a *** b")
    }

    // The mask reads the text with its hidden scalars left out, then takes the match's whole
    // span, hidden scalars and all, so nothing of the token is left either side of one.
    @Test func aTokenWithHiddenCharactersInsideIsMaskedWhole() {
        let tokens = [
            "gh\u{200B}p_" + fake("", 36, "k"), "xoxb-12\u{2060}34567890ab",
            fake("sk-ant-", 10, "a") + "\u{E0041}" + fake("", 12, "a"),
            fake("ghp_", 12) + "\u{E0100}\u{180B}\u{200D}\u{FE0F}" + fake("", 12),
        ]
        for token in tokens {
            #expect(TokenMask.mask(token, token: nil) == "***")
            #expect(TokenMask.mask("a \(token) b", secrets: [literal]) == "a *** b")
        }
        let bearer = "Bearer " + fake("abcd", 6, "e") + "\u{AD}" + fake("", 8, "f")
        #expect(TokenMask.mask(bearer, token: nil) == "Bearer ***")
        // A hidden character every few letters never leaves a long enough run in the text, but
        // the view has one.
        let spread = "ghp_" + Array(repeating: "AAA", count: 10).joined(separator: "\u{200B}")
        #expect(TokenMask.mask("x \(spread) y", token: nil) == "x *** y")
    }

    @Test func aLiteralSecretIsMaskedWherever() {
        let secrets = [literal]
        #expect(TokenMask.mask("x\(literal)y", secrets: secrets) == "x***y")
        #expect(TokenMask.mask("\(literal) and \(literal)", secrets: secrets) == "*** and ***")
        let hidden = "s3cr3t-\u{200B}value-123"
        #expect(TokenMask.mask("a \(hidden) b", secrets: secrets) == "a *** b")
        // A secret that overlaps itself is masked to the end of its last copy.
        #expect(TokenMask.mask("abcabcabcab", secrets: ["abcabcab"]) == "***")
        // The secrets and the forms are both masked.
        #expect(
            TokenMask.mask("\(literal) \(fake("ghp_", 24))", secrets: ["x", literal]) == "*** ***")
    }

    // The 8-unit floor is only for secrets, as the caller's own token can be any length.
    @Test func shortLiteralsAreIgnored() {
        #expect(TokenMask.mask("a abcdefg b", secrets: ["abcdefg", ""]) == "a abcdefg b")
        #expect(TokenMask.mask("a abcdefgh b", secrets: ["abcdefgh"]) == "a *** b")
        #expect(TokenMask.mask("a abc b", token: "abc") == "a *** b")
    }

    @Test func plainTextIsUntouched() {
        let texts = [
            "👩‍💻 fine", "café", "pneumonoultramicroscopicsilicovolcanoconiosis",
            "123e4567-e89b-12d3-a456-426614174000", "a\u{200B}b\r\nc",
        ]
        for text in texts {
            #expect(TokenMask.mask(text, token: nil) == text)
            #expect(TokenMask.mask(text, secrets: [literal]) == text)
        }
    }
}
