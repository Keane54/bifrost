// The arguments of the claude commands that start a session (docs/behaviour/actions.md, "The
// session commands"): New session, Resume, Resume all and Take control. Each value is one
// argument. No shell reads them.
import BifrostFoundation

package enum SessionCommandArgs {
    // A statusLine command that prints nothing, so a session that Bifrost starts never runs the
    // user's own. A new session, Take control and the trust run get it as one argument. Claude
    // Code merges the statusLine field by field, so without a refreshInterval of its own the
    // session would run this command on the timer of the user's statusline. This one is a day.
    package static let noStatusLineSettings =
        #"{"statusLine":{"type":"command","command":"true","refreshInterval":86400}}"#

    // The arguments of "claude --bg --resume" for Resume and Resume all. The ID is the continue ID
    // of the row: the resume ID of an owned row, the current ID of an external row.
    // An owned row gets no flag: a resume with a new flag starts a copy of a stopped background
    // session with a new session ID. A background session keeps its saved options, so a session
    // that Bifrost started keeps the hidden statusline.
    // An external row is parked only after a failed Take control. It ran in the foreground, so it
    // has no saved options. It gets the arguments of Take control, which keep the session ID.
    // An owned row with no resume ID yet gives noResumeId. An ID that is not a session ID gives
    // badSessionId.
    package static func resume(_ row: SessionRow) throws(ActionRefusal) -> [String] {
        guard let id = row.continueId else {
            throw row.kind == .owned && row.resumeId == nil ? .noResumeId : .badSessionId
        }
        switch row.kind {
        case .owned: return ["--bg", "--resume", id.text]
        case .external: return takeControl(id)
        }
    }

    // The arguments of "claude --bg --resume" for Take control. Take control starts from a
    // foreground session, which has no saved options, so the resume keeps the session ID and the
    // statusline flag works.
    package static func takeControl(_ id: SessionID) -> [String] {
        ["--bg", "--settings", noStatusLineSettings, "--resume", id.text]
    }

    // The rule that lets a session read the one file at this absolute path, or nil when the path
    // has a character that could make the rule mean something else, and Claude then asks the user.
    // A rule is a pattern, in which "*" and "[ ]" would match the file of a folder beside it, so
    // they get a backslash. A letter, a digit, "/", ".", "_", "-" and a space stand for themselves.
    // Nobody has tried any other character, so it gives no rule. It goes by code points, because a
    // few letters join with the character after them, and a "*" would hide in that pair. A
    // combining mark only counts on a letter or a digit, for an accent that's written apart.
    static func readRule(_ path: String) -> String? {
        var pattern = String.UnicodeScalarView()
        var takesMark = false
        for scalar in path.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter,
                .otherLetter, .decimalNumber:
                takesMark = true
            case .nonspacingMark, .spacingMark:
                guard takesMark else { return nil }
            default:
                takesMark = false
                switch scalar {
                case "*", "[", "]": pattern.append("\\")
                case "/", ".", "_", "-", " ": break
                default: return nil
                }
            }
            pattern.append(scalar)
        }
        return "Read(/\(String(pattern)))"
    }

    // The arguments of "claude --bg" for the New session values. The flags come first and the
    // prompt comes last, because "--worktree" takes an optional value. Only NewSessionSpec.check
    // makes a spec, so the name and the prompt passed its checks: neither starts with "-", the
    // prompt is no command name, and the mode is never bypassPermissions. The standard model and
    // no mode give no flag. An empty prompt gives no argument. The rule of the one file to read
    // comes before --name, as --allowedTools takes a list that ends at the next flag, and an
    // absolute path in a Read rule starts with "//".
    // worktreeNumber is the number of a worktree name that's free (SessionActions.create).
    package static func newSession(_ spec: NewSessionSpec, worktreeNumber: Int = 1) -> [String] {
        var args = ["--bg", "--settings", noStatusLineSettings]
        if spec.worktree {
            args += [
                "--worktree", NewSessionRules.worktreeName(spec.name, number: worktreeNumber),
            ]
        }
        if spec.model != .standard { args += ["--model", spec.model.rawValue] }
        if let mode = spec.permissionMode { args += ["--permission-mode", mode.rawValue] }
        if let rule = spec.readFile.flatMap(readRule) { args += ["--allowedTools", rule] }
        args += ["--name", spec.name]
        if !spec.prompt.isEmpty { args.append(spec.prompt) }
        return args
    }
}
