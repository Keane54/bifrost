// Why a module can't run on this build: what its manifest requires that this build can't meet, the
// module id and version that manifest gives, and the first Bifrost release known to meet every
// requirement, from real release metadata, or nil when none is known. The texts are short and
// factual and only name a release to update to when one is known to help (user decision,
// 2026-12-17). The technical detail goes to the Event log, never into them.
package struct Incompatibility: Sendable, Equatable {
    package let id: String
    package let version: ModuleVersion
    // Every requirement this build can't meet, sorted by capability.
    package let unmet: [UnmetRequirement]
    package let minimumRelease: String?

    package init(
        id: String, version: ModuleVersion, unmet: [UnmetRequirement], minimumRelease: String?
    ) {
        self.id = id
        self.version = version
        self.unmet = unmet
        self.minimumRelease = minimumRelease
    }

    // What an install, a Load or a start says. With no release to name, a capability this build
    // doesn't have at all gets the same text as one it has at too low a revision, as only a build
    // that has a capability knows its title and the raw id doesn't belong in a message. The id and
    // the revisions go to the Event log line.
    package var text: String {
        guard let minimumRelease else { return "Incompatible with this version of Bifrost." }
        return "Requires Bifrost \(minimumRelease) or later."
    }

    // What an update's row says, with the version that stays installed.
    package func updateText(keeping installed: String) -> String {
        let new = version.text
        guard let minimumRelease else { return "\(new) is incompatible. Keeping \(installed)." }
        return "\(new) requires Bifrost \(minimumRelease). Keeping \(installed)."
    }

    // What a Go back says.
    package var goBackText: String {
        guard let minimumRelease else { return "Previous version incompatible with Bifrost." }
        return "Previous version requires Bifrost \(minimumRelease)."
    }

    // The Event log's line, with every unmet requirement as capability@revision in name order,
    // each saying what this build has of it (user decision, 2026-12-17).
    package var logLine: String {
        let each = unmet.map { requirement in
            let has = requirement.has.map { "available: \($0)" } ?? "unavailable"
            return "\(requirement.capability)@\(requirement.needs) (\(has))"
        }
        return "\(id) \(version.text) incompatible. Requires \(each.joined(separator: ", "))."
    }
}
