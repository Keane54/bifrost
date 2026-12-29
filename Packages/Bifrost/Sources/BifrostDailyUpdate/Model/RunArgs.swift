import BifrostFoundation
import Foundation

// The arguments of the two claude runs of the Daily update (docs/behaviour/daily-update.md, "The
// run"): the probe of the MCP servers, and the print-mode run that writes the drafts. The run has
// no tool that writes. It may call only the read tools of the ticket source that the user chose,
// and the arguments deny each other MCP tool that the probe found, by its full name.
package enum RunArgs {
    // The time limit of the probe.
    package static let inventoryLimit = Duration.seconds(30)

    // The probe: no built-in tools, no hooks and no saved session. The probe stops at its first
    // event (the init event), before a call of the model. A probe that misses the stop asks the
    // small model for a short answer and asks for no permission, so it stays small and harmless.
    package static func inventory() -> [String] {
        [
            "-p", "--output-format", "stream-json", noSession, "--verbose", "--tools", "",
            "--model", "haiku", "--permission-mode", "dontAsk", "--settings",
            #"{"disableAllHooks":true}"#, "Reply with OK only.",
        ]
    }

    // The flag that keeps a print run out of the sessions of Claude Code: claude then writes no
    // transcript under ~/.claude/projects. Each run has a new folder, so each saved run would add
    // a project there that nothing removes.
    static let noSession = "--no-session-persistence"

    // The prompt of the run: the skill, with the path of the input file.
    package static func prompt(input: URL, _ step: Step = .drafts) -> String {
        "/bifrost-daily-update \(step.rawValue)=\(path(input))"
    }

    // What the skill does in a run: read everything and write the drafts, or only read the board.
    package enum Step: String, Sendable {
        case drafts = "bifrost-input"
        case board = "bifrost-board"
    }

    // The connections of a job with the tools that it may call. On the ticket source those are the
    // tools that the user ticked, and on any other one the tools whose names only read, as nobody
    // ticks them. A tool with a write word is never one of them, also when the user ticked it
    // (ToolProposal.mayCall).
    package static func sources(
        _ settings: DailySettings, _ job: ConnectionJob, inventory: MCPInventory
    ) -> [DailySource] {
        settings.connections(for: job).compactMap { connection in
            guard let server = inventory.server(named: connection.name) else { return nil }
            let tools =
                server.name == settings.source.server
                ? settings.source.tools.filter {
                    server.tools.contains($0) && ToolProposal.mayCall($0, prefix: server.prefix)
                } : ToolProposal.proposed(server)
            return DailySource(server: server.name, tools: tools)
        }
    }

    // The tools that the job may call to read.
    package static func allowed(
        _ settings: DailySettings, _ job: ConnectionJob = .dailyUpdate, inventory: MCPInventory
    ) -> [String] {
        sources(settings, job, inventory: inventory).flatMap(\.tools)
    }

    // The deny list: each MCP tool of the probe by its full name, except the allowed tools. This
    // covers each other server, a tool that fits no server and a connector of claude.ai, with no
    // trust in the name rule of a server. Then the rule of each server that the job doesn't have
    // (its prefix with no "__" at the end), for a tool that comes after the probe.
    package static func denied(
        _ settings: DailySettings, _ job: ConnectionJob = .dailyUpdate, inventory: MCPInventory,
        allowed: [String]
    ) -> [String] {
        var deny = inventory.tools.filter { !allowed.contains($0) }
        for server in others(settings, job, inventory) {
            let rule = rule(server)
            if !deny.contains(rule) { deny.append(rule) }
        }
        return deny
    }

    // The --settings of a job: no hooks, then the caller's own fields. Once the user chose the
    // connections, Claude Code doesn't even start the other servers. Their names are enough for
    // that, so Bifrost hands over no address and no key, and it works for a connector of claude.ai
    // as well, which --strict-mcp-config can't load.
    static func runSettings(
        _ settings: DailySettings, _ job: ConnectionJob, inventory: MCPInventory,
        fields: String = ""
    ) -> String {
        let isChosen = settings.isChosen(for: job)
        let names = isChosen ? others(settings, job, inventory).map(\.name) : []
        let block = names.isEmpty ? "" : #","deniedMcpServers":\#(serverNames(names))"#
        return #"{"disableAllHooks":true\#(fields)\#(block)}"#
    }

    private static func serverNames(_ names: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try? encoder.encode(names.map { ["serverName": $0] })
        return String(decoding: data ?? Data("[]".utf8), as: UTF8.self)
    }

    // The run of the drafts. input is the input file in folder. folder and skills are real paths
    // (no link), so the Read rules match the paths that claude reads. A Read rule of an absolute
    // path has the form Read(//path/**). The order matters: each flag with a list ends at the next
    // flag, and the prompt comes last, after a flag with one value.
    package static func run(
        input: URL, folder: URL, skills: URL, settings: DailySettings, inventory: MCPInventory,
        step: Step = .drafts
    ) -> [String] {
        let allowed = allowed(settings, inventory: inventory)
        let deny = denied(settings, inventory: inventory, allowed: allowed)
        let own = runSettings(settings, .dailyUpdate, inventory: inventory)
        var args = [
            "-p", "--output-format", "json", noSession, "--tools", "Read,Skill",
            "--permission-mode", "dontAsk", "--plugin-dir", path(skills), "--add-dir", path(folder),
            "--allowedTools",
        ]
        args += allowed
        args += ["Skill", "Read(/\(path(folder))/**)", "Read(/\(path(skills))/**)"]
        if !deny.isEmpty { args += ["--disallowedTools"] + deny }
        args += ["--settings", own]
        if settings.model != .standard { args += ["--model", settings.model.rawValue] }
        args.append(prompt(input: input, step))
        return args
    }

    // The servers of the inventory that the job doesn't have.
    private static func others(
        _ settings: DailySettings, _ job: ConnectionJob, _ inventory: MCPInventory
    ) -> [MCPServer] {
        let names = settings.connections(for: job).map(\.name)
        return inventory.servers.filter { !names.contains($0.name) }
    }

    // The rule of a whole server: mcp__<name>.
    private static func rule(_ server: MCPServer) -> String {
        String(server.prefix.dropLast(2))
    }

    // The path of a file URL with no "/" at its end.
    private static func path(_ url: URL) -> String {
        let text = url.path(percentEncoded: false)
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
