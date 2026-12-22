import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// What a module job hands the CLI and how its answer comes back. The arguments are pinned: print
// mode in safe mode with no saved session, no slash commands, no tools, no MCP servers, no
// settings files, no CLAUDE.md, no git details, no hooks, memory or skill shell commands, every
// file read denied, and a permission mode that turns down anything it would have asked about.
// There's no prompt argument and no input file, as the whole text goes on stdin.
package enum JobArgs {
    package static let header = "This is a Bifrost module job."
    package static let jsonRule = "Answer with only one JSON value and no other text."

    // The CLI reads any file an @path in the prompt names and attaches it, tools or not, so a
    // module could have the model hand back the user's tokens in a form the filter can't see.
    // The first variable turns those mentions off, and the Read deny rule in the settings backs
    // it up. The CLI also runs git in its folder and adds the status, recent commits, branch and
    // git user name to the job, so the second variable and includeGitInstructions keep that out.
    package static let environment = [
        "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1", "CLAUDE_CODE_DISABLE_GIT_INSTRUCTIONS": "1",
    ]

    // The Event log's line for a CLI that's too old to turn mentions off, or whose version
    // couldn't be read (nil).
    package static func tooOld(_ found: ClaudeCodeVersion?) -> String {
        let minimum = ClaudeVersionCheck.mentionsMinimum
        guard let found else {
            return "Bifrost couldn't check the Claude Code version, and module jobs need "
                + "\(minimum) or later."
        }
        return "Module jobs need Claude Code \(minimum) or later, and this Mac has \(found). "
            + "Please update Claude Code."
    }

    private static let settings =
        #"{"autoMemoryEnabled":false,"disableAllHooks":true,"disableSkillShellExecution":true,"#
        + #""includeGitInstructions":false,"permissions":{"deny":["Read(//**)"]}}"#

    // Each "" is an empty argument, so --tools gets no tools and --setting-sources no sources.
    // The model flag only comes for a model someone picked, so the standard choice runs the
    // CLI's own default. Managed (policy) hooks still run under --safe-mode, by design, as
    // they're an administrator's.
    package static func arguments(model: ModelChoice) -> [String] {
        var args = [
            "-p", "--safe-mode", "--no-session-persistence", "--disable-slash-commands",
            "--output-format", "json", "--tools", "", "--strict-mcp-config", "--mcp-config",
            #"{"mcpServers":{}}"#, "--setting-sources", "", "--settings", settings,
            "--permission-mode", "dontAsk",
        ]
        if model != .standard { args += ["--model", model.rawValue] }
        return args
    }

    // The header, the prompt, the input in its own block when there is one and the JSON rule for
    // a JSON job, each a blank line apart. The prompt and the input are masked first, as this
    // text leaves the Mac.
    package static func text(_ request: JobRequest, secrets: [String]) -> String {
        var parts = [header, SecretFilter.filter(request.prompt, secrets: secrets)]
        if !request.input.isEmpty {
            let input = SecretFilter.filter(request.input, secrets: secrets)
            parts.append("<input>\n\(input)\n</input>")
        }
        if request.json { parts.append(jsonRule) }
        return parts.joined(separator: "\n\n")
    }

    // The module's answer from the CLI's JSON output: {"text": …}, or {"json": …} for a JSON
    // job, masked on the way back too. An error result, or output that isn't the result object, is
    // job-failed, and a JSON job whose answer isn't one JSON value is job-not-json, though a
    // fenced block around the value is fine, as models often add one. Both decodes check the
    // nesting first, as the decoder recurses and a deep enough answer runs its thread out of stack.
    package static func answer(stdout: String, json: Bool, secrets: [String])
        -> Result<WireValue, CallRefusal>
    {
        guard let reply = reply(stdout), !reply.isError, let result = reply.result else {
            return .failure(.jobFailed)
        }
        guard json else {
            let text = SecretFilter.filter(result, secrets: secrets)
            return .success(.object(["text": .string(text)]))
        }
        let data = Data(unfenced(result).utf8)
        guard JSONNesting.isWithin(data, depth: HostLimits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data)
        else {
            return .failure(.jobNotJSON)
        }
        return .success(.object(["json": SecretFilter.filter(value, secrets: secrets)]))
    }

    // An error result's text, for the Event log, or nil when the output isn't one.
    static func errorText(stdout: String) -> String? {
        guard let reply = reply(stdout), reply.isError else { return nil }
        return reply.result
    }

    // The fields of the one result object the CLI prints with --output-format json, or nil when
    // the output is anything else.
    private static func reply(_ stdout: String) -> (isError: Bool, result: String?)? {
        let data = Data(stdout.utf8)
        guard JSONNesting.isWithin(data, depth: HostLimits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value, case .string("result")? = fields["type"],
            case .bool(let isError)? = fields["is_error"]
        else { return nil }
        guard case .string(let result)? = fields["result"] else { return (isError, nil) }
        return (isError, result)
    }

    // The text inside a fenced block that makes up the whole answer, or the answer as it is.
    private static func unfenced(_ text: String) -> String {
        let trimmed = text.trimmed()
        var lines = trimmed.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        guard lines.count >= 3, let first = lines.first, first.hasPrefix("```"),
            let last = lines.last, last.trimmed() == "```"
        else { return trimmed }
        lines.removeFirst()
        lines.removeLast()
        return lines.joined(separator: "\n")
    }
}
