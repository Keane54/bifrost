import BifrostFoundation
import BifrostTestSupport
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
    fake("xoxr-", 10, "Z"), fake("ghr_", 20, "r"), fake("xoxs-", 10, "s"), fake("npm_", 36, "n"),
    fake("ASIA", 16, "T"), fake("sk_live_", 24, "k"), fake("rk_test_", 16, "t"),
    fake("AIza", 35, "-"), fake("glpat-", 20, "g"), fake("glpat-", 27, "g") + ".01.0a1b2c",
    // An app's token around a web token.
    "ghs_123456_" + fake("eyJ", 20, "h") + "." + fake("eyJ", 30, "z") + "." + fake("", 24, "s"),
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
        expectEqual(TokenMask.mask("bad \(token) end", token: nil), "bad *** end")
        expectEqual(TokenMask.mask(token, token: nil), "***")
    }

    @Test func aTokenThatIsTooShortForItsFormStays() {
        let short = [
            fake("ghp_", 19), fake("github_pat_", 19), fake("sk-ant-", 19), fake("AKIA", 15),
            fake("ASIA", 15), fake("sk_live_", 15), fake("AIza", 34), fake("glpat-", 19),
            fake("xoxb-", 9, "1"), fake("ghx_", 30), fake("xoxz-", 20, "1"),
        ]
        for text in short { expectEqual(TokenMask.mask(text, token: nil), text) }
    }

    // The forms end at the first character that they do not allow.
    @Test func aTokenNextToOtherTextIsHiddenAndTheTextStays() {
        let token = fake("ghp_", 24)
        expectEqual(TokenMask.mask("x\(token)/y", token: nil), "x***/y")
        expectEqual(TokenMask.mask("(\(token)),\(token).", token: nil), "(***),***.")
        // An AWS key ID has exactly 16 characters after AKIA, so a 17th stays.
        expectEqual(TokenMask.mask(fake("AKIA", 17), token: nil), "***A")
    }

    @Test func aTextWithATokenIsKnown() {
        for token in knownForms { #expect(TokenMask.holdsToken("bad \(token) end")) }
        #expect(!TokenMask.holdsToken("the token goes in GH_TOKEN"))
    }

    @Test func theKnownTokenIsHiddenEachTime() {
        expectEqual(TokenMask.mask("a tok-1 b tok-1", token: "tok-1"), "a *** b ***")
        // The token is plain text, not a pattern.
        expectEqual(TokenMask.mask("xa.b*cx axbbc", token: "a.b*c"), "x***x axbbc")
        expectEqual(TokenMask.mask("abc", token: ""), "abc")
        expectEqual(TokenMask.mask("abc", token: nil), "abc")
    }

    @Test func theKnownTokenAndTheKnownFormsAreBothHidden() {
        let text = "one \(fake("ghp_", 24)) two secret-value"
        expectEqual(TokenMask.mask(text, token: "secret-value"), "one *** two ***")
    }

    // The word stays, so the text keeps its sense.
    @Test func theValueOfABearerHeaderIsHiddenAndTheWordStays() {
        let value = fake("abc.DEF-ghi_jkl~", 8, "m")
        expectEqual(
            TokenMask.mask("Authorization: Bearer \(value)", token: nil),
            "Authorization: Bearer ***")
        expectEqual(TokenMask.mask("bearer  \(value)== end", token: nil), "bearer  *** end")
        expectEqual(TokenMask.mask("BEARER \(fake("a+b/", 12))", token: nil), "BEARER ***")
        // A value of fewer than 16 characters is not a token.
        let short = "Bearer " + fake("", 15, "a")
        expectEqual(TokenMask.mask(short, token: nil), short)
    }

    // "Basic" is an ordinary word, so its value only counts after the name of the header.
    @Test func theValueOfABasicHeaderIsHidden() {
        let value = fake("dXNlcjpw", 12, "Y")
        expectEqual(
            TokenMask.mask("Authorization: Basic \(value)== end", token: nil),
            "Authorization: Basic *** end")
        expectEqual(
            TokenMask.mask("{\"authorization\": \"basic \(value)\"}", token: nil),
            "{\"authorization\": \"basic ***\"}")
        let text = "A basic internationalisation of the settings"
        expectEqual(TokenMask.mask(text, token: nil), text)
    }

    @Test func aTextWithNoSecretStaysTheSame() {
        let texts = [
            "", "Stop", "PostToolUse (mcp__github__create_pull_request)",
            "macOS didn't show a notification.", "ghp_ AKIA xoxb- sk-ant- Bearer",
        ]
        for text in texts { expectEqual(TokenMask.mask(text, token: nil), text) }
    }

    // The mask reads Unicode scalars, so a combining mark after a token does not join the last
    // character of the token into one Character that the form does not allow.
    @Test func aCombiningMarkAfterATokenDoesNotStopTheMask() {
        let token = fake("ghp_", 24)
        expectEqual(TokenMask.mask("\(token)\u{301} end", token: nil), "***\u{301} end")
        expectEqual(TokenMask.mask("x tok\u{301}", token: "tok"), "x ***\u{301}")
    }

    @Test(arguments: broadForms)
    func eachBroadFormIsMasked(_ token: String) {
        expectEqual(TokenMask.mask("a \(token) b", token: nil), "a *** b")
        expectEqual(TokenMask.mask("a \(token) b", secrets: []), "a *** b")
    }

    // A key block with no END line runs to the end of the text, so the rest goes with it, but a
    // header with no key data after it is only a mention and keeps the rest of the text.
    @Test func aCutKeyBlockIsMaskedToTheEnd() {
        let cut = keyBegin + "\n" + fake("", 64, "M")
        expectEqual(TokenMask.mask("a \(cut)\nb", token: nil), "a ***")
        expectEqual(TokenMask.mask("a \(keyBegin)" + fake("", 16, "+"), secrets: []), "a ***")
        let mention = "Paste the \(keyBegin) header and the lines after it. Then save."
        expectEqual(TokenMask.mask(mention, secrets: []), mention)
        expectEqual(TokenMask.mask("a \(keyBegin)", secrets: []), "a \(keyBegin)")
        // A mention before a whole block leaves the block masked and the mention as it was.
        let both = "see \(keyBegin) below\n\(keyBegin)\n\(keyBody)\n\(keyEnd) done"
        expectEqual(TokenMask.mask(both, token: nil), "see \(keyBegin) below\n*** done")
    }

    // A key inside a JSON or .env value has its line breaks written as \n, sometimes escaped
    // twice, and a cut one still masks to the end.
    @Test func aKeyWithEscapedLineBreaksIsMasked() {
        let cut = keyBegin + "\\n" + fake("", 64, "M") + "\\n" + fake("", 10, "N")
        expectEqual(
            TokenMask.mask("{\"key\": \"\(cut)\", \"n\": 1}", token: nil), "{\"key\": \"***")
        let twice = keyBegin + "\\\\r\\\\n" + fake("", 64, "M")
        expectEqual(TokenMask.mask("KEY=\(twice) x", secrets: []), "KEY=***")
        let whole = keyBegin + "\\n" + fake("", 64, "M") + "\\n" + keyEnd
        expectEqual(
            TokenMask.mask("{\"key\": \"\(whole)\\n\"}", token: nil), "{\"key\": \"***\\n\"}")
        let mention = "the \(keyBegin)\\nline comes first, then the rest of the key"
        expectEqual(TokenMask.mask(mention, secrets: []), mention)
    }

    // Dropping a hidden separator in the view joins two tokens, and a pattern can stop partway
    // through the second one, so the forms read the real text too and nothing of either shows.
    @Test func twoTokensWithAHiddenSeparatorAreBothMasked() {
        let first = fake("ghp_", 36)
        let second = fake("ghp_", 36, "B")
        for separator in ["\u{200B}", "\r", "\0", "\u{2028}"] {
            expectEqual(
                TokenMask.mask(first + separator + second, token: nil), "***\(separator)***")
        }
        expectEqual(TokenMask.mask(first + second, token: nil), "***")
        let jwt = fake("eyJ", 20, "h") + "." + fake("eyJ", 30, "z") + "." + fake("", 24, "s")
        let other = fake("eyJ", 20, "j") + "." + fake("eyJ", 30, "y") + "." + fake("", 24, "t")
        expectEqual(TokenMask.mask("a \(jwt)\u{2028}\(other) b", token: nil), "a *** b")
    }

    // Two spans that touch become one ***, so the text doesn't show where one secret ends.
    @Test func touchingSecretsBecomeOneMask() {
        expectEqual(TokenMask.mask("tok-1tok-1 x", token: "tok-1"), "*** x")
        expectEqual(TokenMask.mask("x\(literal)\(literal)y", secrets: [literal]), "x***y")
        let token = fake("ghp_", 24)
        expectEqual(TokenMask.mask("a \(fake("AKIA", 16, "7"))\(token) b", token: nil), "a *** b")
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
            expectEqual(TokenMask.mask(token, token: nil), "***")
            expectEqual(TokenMask.mask("a \(token) b", secrets: [literal]), "a *** b")
        }
        let bearer = "Bearer " + fake("abcd", 6, "e") + "\u{AD}" + fake("", 8, "f")
        expectEqual(TokenMask.mask(bearer, token: nil), "Bearer ***")
        // A hidden character every few letters never leaves a long enough run in the text, but
        // the view has one.
        let spread = "ghp_" + Array(repeating: "AAA", count: 10).joined(separator: "\u{200B}")
        expectEqual(TokenMask.mask("x \(spread) y", token: nil), "x *** y")
    }

    @Test func aLiteralSecretIsMaskedWherever() {
        let secrets = [literal]
        expectEqual(TokenMask.mask("x\(literal)y", secrets: secrets), "x***y")
        expectEqual(TokenMask.mask("\(literal) and \(literal)", secrets: secrets), "*** and ***")
        let hidden = "s3cr3t-\u{200B}value-123"
        expectEqual(TokenMask.mask("a \(hidden) b", secrets: secrets), "a *** b")
        // A secret that overlaps itself is masked to the end of its last copy.
        expectEqual(TokenMask.mask("abcabcabcab", secrets: ["abcabcab"]), "***")
        // The secrets and the forms are both masked.
        expectEqual(
            TokenMask.mask("\(literal) \(fake("ghp_", 24))", secrets: ["x", literal]), "*** ***")
    }

    // The 8-unit floor is only for secrets, as the caller's own token can be any length.
    @Test func shortLiteralsAreIgnored() {
        expectEqual(TokenMask.mask("a abcdefg b", secrets: ["abcdefg", ""]), "a abcdefg b")
        expectEqual(TokenMask.mask("a abcdefgh b", secrets: ["abcdefgh"]), "a *** b")
        expectEqual(TokenMask.mask("a abc b", token: "abc"), "a *** b")
    }

    @Test func plainTextIsUntouched() {
        let texts = [
            "👩‍💻 fine", "café", "pneumonoultramicroscopicsilicovolcanoconiosis",
            "123e4567-e89b-12d3-a456-426614174000", "a\u{200B}b\r\nc",
        ]
        for text in texts {
            expectEqual(TokenMask.mask(text, token: nil), text)
            expectEqual(TokenMask.mask(text, secrets: [literal]), text)
        }
    }

    // What says whose it is stays. A name that isn't followed by a value isn't a login.
    @Test func aLoginInNpmsSettingsIsHidden() {
        let value = fake("", 8, "a") + "-" + fake("", 12, "b")
        for name in ["_authToken", "_auth", "_password"] {
            let line = "//registry.npmjs.org/:\(name)="
            expectEqual(TokenMask.mask(line + value, token: nil), line + "***")
            let quoted = "x\n\(name) = \""
            expectEqual(TokenMask.mask(quoted + value + "==\"", token: nil), quoted + "***\"")
        }
        let others = [
            "//registry.npmjs.org/:_authToken=${NPM_TOKEN}", "self._password = read_the_password()",
            "    _auth = make_authentication()", "npm_config_registry npm_lifecycle_event",
        ]
        for text in others { expectEqual(TokenMask.mask(text, token: nil), text) }
    }

    @Test func aPasswordInAnAddressIsHidden() {
        let hidden = [
            ("postgres://app:hunter2@db.example.com/x", "postgres://app:***@db.example.com/x"),
            ("a git+https://u:p@h b", "a git+https://u:***@h b"),
            ("redis://:s3:cr%20t@cache:6379", "redis://:***@cache:6379"),
        ]
        for (text, masked) in hidden { expectEqual(TokenMask.mask(text, token: nil), masked) }
        let others = [
            "http://localhost:4873/@scope/pkg", "ssh://git@example.com:2222/x.git",
            "https://user:${TOKEN}@example.com", "https://user:$TOKEN@example.com",
            "https://user:***@example.com", "https://example.com/a:b@c", "mail: a:b@example.com",
        ]
        for text in others { expectEqual(TokenMask.mask(text, token: nil), text) }
    }

    // GitHub puts the time before each line of a job's log. A key that a step printed only the
    // start of is hidden there as well, and the lines keep their numbers.
    @Test func aLogKeepsItsLinesAndCountsWhatWasHidden() {
        let time = "2026-11-04T09:00:00.1234567Z "
        let key = [keyBegin, fake("", 64, "M"), fake("", 20, "N"), keyEnd]
        let token = fake("ghp_", 24)
        let log = (["one \(token) \(token)"] + key + ["last"]).map { time + $0 }
        let masked = TokenMask.mask(log: log.joined(separator: "\n"))
        expectEqual(
            masked.text, "\(time)one *** ***\n\(time)***\n\n\n\n\(time)last")
        expectEqual(masked.hidden, 3)
        let cut = (["one"] + key.dropLast()).map { time + $0 }.joined(separator: "\n")
        expectEqual(TokenMask.mask(log: cut).text, "\(time)one\n\(time)***\n\n")
        let plain = TokenMask.mask(log: "https://user:***@example.com\nb")
        #expect(plain.text == "https://user:***@example.com\nb" && plain.hidden == 0)
    }

    // What a text can't hold can't split a token either, except for the tab and the LF.
    @Test func theHiddenListCoversEveryUnsafeScalar() {
        var missed: [UInt32] = []
        for value in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value), scalar != "\t", scalar != "\n" else {
                continue
            }
            if isUnsafeInText(scalar) && !TokenMask.isHidden(scalar) { missed.append(value) }
        }
        #expect(missed.isEmpty)
        #expect(!TokenMask.isHidden("\t") && !TokenMask.isHidden("\n"))
    }
}
