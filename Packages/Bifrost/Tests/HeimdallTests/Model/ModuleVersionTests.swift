import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// A module's version, as its manifest and its release tags give it.

private func version(_ text: String) throws -> ModuleVersion {
    try #require(ModuleVersion.parse(text), "\(text)")
}

@Suite("Module version")
struct ModuleVersionTests {
    // Numbers compare as numbers, a pre-release comes before its release, and pre-release
    // identifiers compare one by one, numbers as numbers, with a longer list after a shorter one
    // it starts with.
    @Test func versionsCompareAsSemVer() throws {
        let rising = [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2",
            "1.0.0-beta.10", "1.0.0-rc.1", "1.0.0", "1.2.9", "1.2.10", "1.99.99", "2.0.0",
        ]
        let versions = try rising.map(version)
        for (lower, higher) in zip(versions, versions.dropFirst()) {
            #expect(lower < higher, "\(lower) < \(higher)")
            #expect(!(higher < lower), "\(higher) < \(lower)")
            #expect(lower != higher)
        }
        #expect(try version("1.2.10") > version("1.2.9"))
        #expect(try version("1.0.0-beta.2") < version("1.0.0-beta.10"))
        #expect(try version("1.0.0-beta.10") < version("1.0.0"))
        #expect(try version("1.0.0-alpha") < version("1.0.0-alpha.1"))
        #expect(try version("2.0.0") > version("1.99.99"))
        // A number identifier comes before one with a letter, and letters compare in ASCII order,
        // so upper case comes first.
        #expect(try version("1.0.0-999") < version("1.0.0-a"))
        #expect(try version("1.0.0-Z") < version("1.0.0-a"))
        // Long number identifiers still compare as numbers.
        let long = "1.0.0-" + String(repeating: "9", count: 30)
        #expect(try version("1.0.0-1" + String(repeating: "0", count: 30)) > version(long))
        try expectEqual(version("0.0.0"), .zero)
        #expect(try version("0.0.1-a") > .zero)
    }

    // Equal versions are equal in every way, so a set or a dictionary keyed by them agrees with
    // the order.
    @Test func equalVersionsHashAlike() throws {
        let one = try version("1.0.0-rc.1")
        let other = try version("1.0.0-rc.1")
        expectEqual(one, other)
        #expect(!(one < other) && !(other < one))
        expectEqual(Set([one, other]).count, 1)
    }

    @Test func aTagNamesItsVersion() throws {
        try expectEqual(ModuleVersion.fromTag("v1.2.0"), version("1.2.0"))
        try expectEqual(ModuleVersion.fromTag("1.2.0"), version("1.2.0"))
        try expectEqual(ModuleVersion.fromTag("v1.0.0-beta.1"), version("1.0.0-beta.1"))
        for tag in ["V1.2.0", "release-1.2.0", "v1.2", "vv1.2.0", "v", "", " v1.2.0"] {
            #expect(ModuleVersion.fromTag(tag) == nil, "\(tag)")
        }
    }

    // The JSON form is the text, and a text that isn't a version doesn't decode.
    @Test func aVersionRoundTripsAsText() throws {
        let given = try version("1.20.3-beta.2")
        expectEqual(given.text, "1.20.3-beta.2")
        expectEqual(given.description, "1.20.3-beta.2")
        expectEqual(ModuleVersion.zero.text, "0.0.0")
        let data = try JSONEncoder().encode([given])
        expectEqual(String(decoding: data, as: UTF8.self), #"["1.20.3-beta.2"]"#)
        try expectEqual(JSONDecoder().decode([ModuleVersion].self, from: data), [given])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([ModuleVersion].self, from: Data(#"["1.2"]"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([ModuleVersion].self, from: Data("[1]".utf8))
        }
    }

    // The longest of each part still parses: six digits a number, 40 characters in all.
    @Test func theLimitsThemselvesPass() throws {
        try expectEqual(version("999999.999999.999999").text, "999999.999999.999999")
        let forty = "1.0.0-" + String(repeating: "a", count: 34)
        try expectEqual(version(forty).text, forty)
        try expectEqual(version("0.0.0-0.x-y-z.--").text, "0.0.0-0.x-y-z.--")
        #expect(ModuleVersion.parse("1000000.0.0") == nil)
        #expect(ModuleVersion.parse(forty + "a") == nil)
    }
}
