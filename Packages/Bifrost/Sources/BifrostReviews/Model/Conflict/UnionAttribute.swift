// A line of a .gitattributes file that gives one file merge=union (ConflictMerge.unite). The path
// is from the top of the repository and stands for itself, whatever characters it has.

enum UnionAttribute {
    static func line(_ path: String) -> String {
        var pattern = ""
        for scalar in path.unicodeScalars {
            switch scalar {
            // Git reads the quotes first and the pattern after that, so each needs its own escape.
            case "*", "?", "[": pattern += "\\\\" + String(scalar)
            case "\\": pattern += "\\\\\\\\"
            case "\"": pattern += "\\\""
            case "\n": pattern += "\\n"
            case "\r": pattern += "\\r"
            case "\t": pattern += "\\t"
            default: pattern.unicodeScalars.append(scalar)
            }
        }
        return "\"/\(pattern)\" merge=union"
    }
}
