// Why a module can't run on this build: what its manifest requires that this build can't meet, the
// permissions it can't do without that this build doesn't know, and the module id and version that
// manifest gives. The texts are short and factual and never name a release or tell anyone to
// update, as a build only knows the releases before it, which never have more than it does (user
// decisions, 2026-12-17). The technical detail goes to the Event log, never into them.
package struct Incompatibility: Sendable, Equatable {
    package let id: String
    package let version: ModuleVersion
    // Every requirement this build can't meet, sorted by capability.
    package let unmet: [UnmetRequirement]
    // The ids of the permissions, in the manifest's order. Each is a-z, 0-9 and hyphens, so the
    // Event log can show it as it is.
    package let permissions: [String]

    package init(
        id: String, version: ModuleVersion, unmet: [UnmetRequirement], permissions: [String] = []
    ) {
        self.id = id
        self.version = version
        self.unmet = unmet
        self.permissions = permissions
    }

    // What an install, a Load or a start says. A capability this build doesn't have at all gets
    // the same text as one it has at too low a revision, as a message never names a capability
    // (user decision, 2026-12-17). The id and the revisions go to the Event log line.
    package var text: String { "Incompatible with this version of Bifrost." }

    // What an update's row says, with the version that stays installed.
    package func updateText(keeping installed: String) -> String {
        "\(version.text) is incompatible. Keeping \(installed)."
    }

    // What a Go back says.
    package var goBackText: String { "Previous version incompatible with Bifrost." }

    // The most requirements, and the most permissions, the Event log's line names one by one.
    private static let named = 32

    // The Event log's line, with every unmet requirement as capability@revision in name order,
    // each saying what this build has of it (user decision, 2026-12-17), then each permission. A
    // later Bifrost's manifest can have any number of either, so past 32 it only says how many
    // more.
    package var logLine: String {
        let each = unmet.map { requirement in
            let has = requirement.has.map { "available: \($0)" } ?? "unavailable"
            return "\(requirement.capability)@\(requirement.needs) (\(has))"
        }
        let asked = permissions.map { "\($0) (unavailable)" }
        var line = "\(id) \(version.text) incompatible."
        if !each.isEmpty { line += " Requires \(Self.list(each))." }
        if !asked.isEmpty { line += " Asks for \(Self.list(asked))." }
        return line
    }

    private static func list(_ items: [String]) -> String {
        let shown = items.prefix(named).joined(separator: ", ")
        return items.count > named ? "\(shown) and \(items.count - named) more" : shown
    }
}
