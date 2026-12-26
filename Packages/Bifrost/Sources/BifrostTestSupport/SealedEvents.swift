// What Claude Code prints first in a sealed run, for the fakes that stand in for it. A real one
// always lists plugins of its own (BifrostAppTests/Fixtures/Answers/claude-sealed-run.jsonl), so
// this does too. It has no single quote, so a script can echo it.
package enum SealedEvents {
    package static let start = start()

    // Each list is JSON.
    package static func start(
        tools: String = "[]", servers: String = "[]",
        plugins: String = "[\(SealedEvents.builtInPlugin)]"
    ) -> String {
        #"{"type":"system","subtype":"init","tools":\#(tools),"mcp_servers":\#(servers),"#
            + #""plugins":\#(plugins)}"#
    }

    package static let builtInPlugin =
        #"{"name":"cc-plugin-flag","path":"builtin","source":"cc-plugin-flag@builtin"}"#
}
