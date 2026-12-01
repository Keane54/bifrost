// Checks how deep a line's arrays and objects nest before anything decodes it. JSONDecoder
// recurses once for each level, so a line of a few hundred open brackets is enough to run a
// 512 KB actor or thread stack dry. This is one pass with no recursion, so any line is safe to
// check.
package enum JSONNesting {
    // True when the brackets and braces outside strings never go deeper than depth. A close with
    // nothing open isn't JSON either, so it fails too, which keeps the count from going below
    // zero and buying extra levels later in the line.
    package static func isWithin(_ bytes: some Sequence<UInt8>, depth: Int) -> Bool {
        var level = 0
        var inString = false
        var afterBackslash = false
        for byte in bytes {
            if inString {
                if afterBackslash {
                    afterBackslash = false
                } else if byte == UInt8(ascii: "\\") {
                    afterBackslash = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                level += 1
                if level > depth { return false }
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                if level == 0 { return false }
                level -= 1
            default:
                break
            }
        }
        return true
    }
}
