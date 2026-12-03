import BifrostFoundation
import BifrostSessions

// The parts of Discuss that don't touch the disk: the session's prompt and name, and the
// refusal of a folder. The folder check reads the disk, so it lives in DiscussFolders.
package enum DiscussRules {
    // The text the user approved with the mockup on 2026-12-01.
    package static let folderRefusal =
        "Bifrost can't start a session in this folder because it contains module data. "
        + "Choose another folder."

    // The prompt as the session gets it, cleaned the way a job's prompt is (every unsafe
    // character goes apart from tab and LF), or nil when it's blank: nothing left but white space
    // and characters that show nothing.
    package static func prompt(_ text: String) -> String? {
        let prompt = cleanText(text, lines: true)
        guard !prompt.unicodeScalars.allSatisfy(isBlank) else { return nil }
        return prompt
    }

    // The name of a session Discuss starts, "{name}: {the start of your prompt}", so the session
    // list says which module suggested it. Each run of white space becomes one space and hidden
    // characters go, so it's one line, and a leading "-" goes too, as claude would read it as a
    // flag. It's cut to NewSessionSpec.maxName, so NewSessionSpec.check always takes it.
    package static func sessionName(module: String, prompt: String) -> String {
        var name = String.UnicodeScalarView()
        for scalar in "\(module): \(prompt)".unicodeScalars {
            if scalar.properties.isWhitespace {
                if let last = name.last, last != " " { name.append(" ") }
            } else if scalar == "-" && name.isEmpty {
                continue
            } else if !isHiddenInAName(scalar) && !isUnsafeInText(scalar) {
                name.append(scalar)
            }
        }
        return String(String(name).prefix(NewSessionSpec.maxName)).trimmed()
    }

    // The same blank rule as a job's prompt.
    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint
    }
}
