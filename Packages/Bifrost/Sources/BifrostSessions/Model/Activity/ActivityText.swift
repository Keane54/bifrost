import BifrostFoundation
import Foundation

// The texts of a session's activity. All that a session or a tool sends goes through here before
// it's kept: secrets become ***, hidden characters go, and what's left is cut to a length that a
// row or a panel can show.
package enum ActivityText {
    package static let commandMax = 300
    package static let questionMax = 500
    package static let choiceMax = 120
    package static let taskMax = 120
    package static let resultMax = 400
    // The mod sends no more than this from the start of a response.
    package static let responseMax = 4000
    static let toolMax = 80

    // A text in ordinary words, from its start.
    package static func prose(_ text: String?, max: Int) -> String? {
        shown(text.map { masked($0, isCommand: false) }, max: max)
    }

    // A command or a path.
    package static func command(_ text: String?, max: Int = commandMax) -> String? {
        shown(text.map { masked($0, isCommand: true) }, max: max)
    }

    // The end of a text, as an answer says last what it wants to know.
    package static func ending(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let clean = cleanText(masked(text, isCommand: false), lines: true).trimmed()
        return clean.isEmpty ? nil : end(of: clean, max: max)
    }

    // The same for a text that's masked and clean already.
    static func end(of clean: String, max: Int) -> String {
        guard clean.count > max else { return clean }
        let end = clean.suffix(max)
        // From the start of a paragraph when one is near, else from the next word.
        if let paragraph = end.firstRange(of: "\n\n"),
            end.distance(from: end.startIndex, to: paragraph.upperBound) < max / 2
        {
            return String(end[paragraph.upperBound...]).trimmed()
        }
        return "…" + String(end.drop { !$0.isWhitespace }).trimmed()
    }

    private static func shown(_ text: String?, max: Int) -> String? {
        guard let text else { return nil }
        let clean = cleanText(text, lines: true).trimmed()
        if clean.isEmpty { return nil }
        return clean.count > max ? String(clean.prefix(max - 1)).trimmed() + "…" : clean
    }

    // MARK: - Tools

    // What a tool does, in the words of the State column.
    package static func tool(
        _ name: String, _ argument: String?
    ) -> (text: String, isCommand: Bool) {
        let file = argument.flatMap { command(($0 as NSString).lastPathComponent, max: 60) }
        switch name {
        case "Bash", "PowerShell":
            // The whole command is masked before its first line is taken, as a secret can span
            // more than one.
            let line = argument.map { masked($0, isCommand: true) }?
                .split(whereSeparator: \.isNewline).first.map(String.init)
            return shown(line, max: toolMax).map { ($0, true) } ?? ("running a command", false)
        case "Edit", "MultiEdit", "NotebookEdit", "Write":
            return ("editing " + (file ?? "a file"), false)
        case "Read": return ("reading " + (file ?? "a file"), false)
        case "Glob", "Grep", "ToolSearch": return ("searching", false)
        case "WebSearch": return ("searching the web", false)
        case "WebFetch": return ("reading a web page", false)
        case "Agent", "Task": return ("running an agent", false)
        case "Skill": return ("running a skill", false)
        default: return ("using " + toolName(name), false)
        }
    }

    package static func subject(_ name: String, _ argument: String?) -> ApprovalSubject {
        let text = command(argument)
        switch name {
        case "Bash", "PowerShell": return text.map { .command($0) } ?? .tool("Command")
        case "Edit", "MultiEdit", "NotebookEdit", "Read", "Write":
            return text.map { .file($0) } ?? .tool("File")
        case "ExitPlanMode": return .tool("Plan")
        default: return .tool(toolName(name))
        }
    }

    // mcp__tickets__search is the tool search of the server tickets.
    private static func toolName(_ name: String) -> String {
        let parts = name.components(separatedBy: "__")
        let isServers = parts.count > 2 && parts[0] == "mcp"
        let short = isServers ? parts[1] + " " + parts[2...].joined(separator: " ") : name
        return prose(short.replacing("_", with: " "), max: 60) ?? "a tool"
    }

    // MARK: - Errors

    // The reason of a turn that ended with an error: the session's own sentence, else ours for the
    // kind of error, else nothing.
    package static func problem(_ message: String?, kind: String?) -> String? {
        prose(message, max: resultMax) ?? LogRecord.turnError(kind).why
    }

    // MARK: - Secrets

    // TokenMask knows a token by its form. A command can hold a password with no form at all, so
    // what follows a name that says it's a secret goes too. In ordinary words only NAME=value does,
    // as "the token: it's in the settings" is no secret.
    static func masked(_ text: String, isCommand: Bool) -> String {
        var text = TokenMask.mask(text, secrets: [])
        // The end of a key block whose start was cut off.
        if let end = text.firstRange(of: /-----END[A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----/) {
            text = TokenMask.replacement + text[end.upperBound...]
        }
        if text.contains("://") { text = replace(login, in: text) }
        if text.contains("=") { text = replace(assignment, in: text) }
        guard isCommand else { return text }
        for pattern in [field, flag, header, user] { text = replace(pattern, in: text) }
        return text
    }

    private static let secret =
        "(?:[A-Z0-9_-]*(?:TOKEN|SECRET|PASSWORD|PASSWD|PASSPHRASE|(?:API|ACCESS|PRIVATE)[_-]?KEY"
        + "|CREDENTIALS?)[A-Z0-9_]*|(?:[A-Z0-9]+_)*(?:PASS|PAT|JWT|DSN|COOKIE|AUTH|KEY))"
    // A value in quotes or up to the next space. A variable such as $TOKEN isn't the secret itself.
    private static let value = "(?!\\$[A-Z_{(])(?:\"(?!\\$)[^\"]*\"?|'[^']*'?|[^\\s\"';&|]+)"
    private static let assignment = pattern("((?<![A-Z0-9_-])\(secret)=)\(value)")
    private static let field = pattern("((?<![A-Z0-9_-])\(secret)[\"']?\\s*:\\s*)\(value)")
    private static let flag = pattern(
        "(--?(?:[a-z0-9]+-)*(?:token|secret|password|passwd|passphrase|api-?key|access-?key"
            + "|private-?key|credentials?)(?:=|\\s+))(?!-)\(value)")
    private static let header = pattern("(authorization:\\s*[a-z]+\\s+)\(value)")
    private static let user = pattern("(\\s(?:-u|--user)[\\s=]+[\"']?[^\\s:\"']+:)\(value)")
    private static let login = pattern("(://[^/\\s:@]*:)[^/\\s@]+(?=@)")

    private static func replace(_ pattern: NSRegularExpression, in text: String) -> String {
        pattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: text.utf16.count),
            withTemplate: "$1" + NSRegularExpression.escapedTemplate(for: TokenMask.replacement))
    }

    // Each pattern is fixed and the tests use each one.
    private static func pattern(_ text: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: text, options: .caseInsensitive)
        } catch {
            preconditionFailure("A pattern of the activity's texts doesn't compile: \(text)")
        }
    }
}
