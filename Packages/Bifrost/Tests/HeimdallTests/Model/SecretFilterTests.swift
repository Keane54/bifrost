import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Testing

@testable import Heimdall

// The secret filter every answer to a module passes through. Each token is a fake made from a
// known start and repeated letters, so no test holds a real one.
private func fake(_ start: String, _ count: Int, _ character: Character = "A") -> String {
    start + String(repeating: character, count: count)
}

private let secret = "s3cr3t-value-123"

@Suite("Secret filter")
struct SecretFilterTests {
    @Test func theFilterReachesKeysAndNestedValues() {
        let token = fake("ghp_", 36)
        let value = WireValue.object([
            token: .string("key"),
            "rows": .array([
                .object(["note": .string("use \(token)"), "name": .string("x\(secret)")]),
                .string(secret),
            ]),
        ])
        #expect(
            SecretFilter.filter(value, secrets: [secret])
                == .object([
                    "***": .string("key"),
                    "rows": .array([
                        .object(["note": .string("use ***"), "name": .string("x***")]),
                        .string("***"),
                    ]),
                ]))
        #expect(SecretFilter.filter("a \(token) \(secret)", secrets: [secret]) == "a *** ***")
    }

    @Test func numbersBoolsAndNullsPassUnchanged() {
        let value = WireValue.object([
            "n": .number(1.5), "big": .number(1e300), "yes": .bool(true), "no": .bool(false),
            "none": .null, "list": .array([.number(-0.25), .null, .bool(true), .string("fine")]),
        ])
        #expect(SecretFilter.filter(value, secrets: [secret]) == value)
        #expect(SecretFilter.filter(.null, secrets: [secret]) == .null)
    }

    // Two keys that both mask to *** can't both stay, so the one that sorts first keeps its
    // value, the same on every run.
    @Test func keysThatMaskAlikeKeepTheFirstInOrder() {
        let value = WireValue.object([
            fake("ghp_", 24): .string("from ghp"), fake("gho_", 24): .string("from gho"),
        ])
        #expect(SecretFilter.filter(value, secrets: []) == .object(["***": .string("from gho")]))
        let literal = WireValue.object(["***": .number(1), secret: .number(2)])
        #expect(SecretFilter.filter(literal, secrets: [secret]) == .object(["***": .number(1)]))
    }

    // F1: every string and key a module gets is cleaned as well, so a hidden character in a
    // session's name, a folder, a branch or a job's answer never pauses a module that shows it.
    // Tab and LF stay, for the lines of an answer, and a token a hidden character split is
    // masked whole.
    @Test func everyTextIsCleanedOfHiddenCharacters() {
        let token = fake("ghp_", 36)
        let split = String(token.prefix(10)) + "\u{200B}" + String(token.dropFirst(10))
        let value = WireValue.object([
            "na\u{202E}me": .string("Fix\u{2066} the\u{200B} build\u{E0041}"),
            "rows": .array([.string("line one\n\tline two\r"), .string("key \(split)")]),
        ])
        #expect(
            SecretFilter.filter(value, secrets: [])
                == .object([
                    "name": .string("Fix the build"),
                    "rows": .array([.string("line one\n\tline two"), .string("key ***")]),
                ]))
    }

    // TokenMask keeps its own copy of the hidden scalars, as BifrostFoundation can't import
    // BifrostSessions, so this keeps the two lists from drifting apart.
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
