import Foundation

// A module's version, as its manifest gives it: MAJOR.MINOR.PATCH, each 0 to 999999 with no
// leading zero, then optionally "-" and dot-separated pre-release identifiers of ASCII letters,
// digits and hyphens, 40 characters in all and no "+" build part. An identifier can't be empty,
// and one that's all digits can't have a leading zero either, so each version has only one way
// to be written, and two versions are equal exactly when neither comes before the other. They
// compare by SemVer precedence, and the JSON form is the text.
package struct ModuleVersion: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    private let major: Int
    private let minor: Int
    private let patch: Int
    // Empty for a release.
    private let prerelease: [String]

    // What a dev modules entry saved before versions came in reads as, until the next Reload.
    package static let zero = ModuleVersion(major: 0, minor: 0, patch: 0, prerelease: [])

    private static let maxLength = 40
    private static let maxPartDigits = 6

    private init(major: Int, minor: Int, patch: Int, prerelease: [String]) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    package var text: String {
        let core = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? core : core + "-" + prerelease.joined(separator: ".")
    }

    package var description: String { text }

    // Every character is checked to be plain ASCII first, so the splits below can't meet a
    // character that a combining mark has joined onto a "-" or a ".".
    package static func parse(_ text: String) -> ModuleVersion? {
        guard text.utf8.count <= maxLength,
            text.utf8.allSatisfy({ isIdentifierByte($0) || $0 == UInt8(ascii: ".") })
        else { return nil }
        let halves = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = halves[0].split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in core {
            guard part.utf8.count <= maxPartDigits, isNumber(part), let number = Int(part) else {
                return nil
            }
            numbers.append(number)
        }
        var identifiers: [String] = []
        if halves.count == 2 {
            for identifier in halves[1].split(separator: ".", omittingEmptySubsequences: false) {
                guard !identifier.isEmpty,
                    !identifier.utf8.allSatisfy(isDigit) || isNumber(identifier)
                else { return nil }
                identifiers.append(String(identifier))
            }
        }
        return ModuleVersion(
            major: numbers[0], minor: numbers[1], patch: numbers[2], prerelease: identifiers)
    }

    // A release tag names its version as v<version> or <version>, and nothing else.
    package static func fromTag(_ tag: String) -> ModuleVersion? {
        parse(tag.hasPrefix("v") ? String(tag.dropFirst()) : tag)
    }

    // SemVer 2.0, item 11: the numbers in order, then a pre-release before its release, then the
    // identifiers one by one, and a shorter list before a longer one it starts.
    package static func < (lhs: ModuleVersion, rhs: ModuleVersion) -> Bool {
        let left = (lhs.major, lhs.minor, lhs.patch)
        let right = (rhs.major, rhs.minor, rhs.patch)
        if left != right { return left < right }
        switch (lhs.prerelease.isEmpty, rhs.prerelease.isEmpty) {
        case (true, _): return false
        case (false, true): return true
        case (false, false): break
        }
        for (one, other) in zip(lhs.prerelease, rhs.prerelease) where one != other {
            return identifier(one, comesBefore: other)
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let version = Self.parse(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Not a module version.")
        }
        self = version
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    // Numbers compare as numbers and come before identifiers with a letter, which compare in
    // ASCII order. A number has no leading zero, so a longer one is the larger, and two of the
    // same length compare digit by digit, which holds past what an Int can carry.
    private static func identifier(_ one: String, comesBefore other: String) -> Bool {
        switch (one.utf8.allSatisfy(isDigit), other.utf8.allSatisfy(isDigit)) {
        case (true, true):
            if one.utf8.count != other.utf8.count { return one.utf8.count < other.utf8.count }
            return one.utf8.lexicographicallyPrecedes(other.utf8)
        case (true, false): return true
        case (false, true): return false
        case (false, false): return one.utf8.lexicographicallyPrecedes(other.utf8)
        }
    }

    // Digits only, and no leading zero unless it's the one digit 0.
    private static func isNumber(_ text: Substring) -> Bool {
        guard let first = text.utf8.first, text.utf8.allSatisfy(isDigit) else { return false }
        return first != UInt8(ascii: "0") || text.utf8.count == 1
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func isIdentifierByte(_ byte: UInt8) -> Bool {
        isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) || byte == UInt8(ascii: "-")
    }
}
