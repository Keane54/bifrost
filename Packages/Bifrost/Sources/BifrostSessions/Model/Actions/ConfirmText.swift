// The confirmation dialogs of Stop, Delete and Take control (docs/behaviour/actions.md,
// "Confirmations"): the texts for a row, and the click rule of the confirm button.
import BifrostFoundation

// The texts of one confirmation dialog.
package struct ConfirmText: Sendable, Equatable {
    package var title: String
    package var body: String
    package var confirm: String
    // The first click changes the confirm button to this label. Only a second click confirms.
    package var confirmAgain: String?
    // A folder that the dialog can open, so the user can look at the work first.
    package var openFolder: String?

    package init(
        title: String, body: String, confirm: String, confirmAgain: String? = nil,
        openFolder: String? = nil
    ) {
        self.title = title
        self.body = body
        self.confirm = confirm
        self.confirmAgain = confirmAgain
        self.openFolder = openFolder
    }
}

// The result of the check for unmerged work before a Delete. The counts cannot be negative, so
// the Delete can compare the counts that the dialog showed with a new check.
package struct WorktreeCheck: Sendable, Equatable {
    // nil when git gave no branch.
    package var branch: String?
    package var changedFiles: UInt
    package var unmergedCommits: UInt
    // The worktree root, or nil when the folder of the session is not a worktree.
    package var worktree: String?
    // The HEAD commit of the worktree, when the check read it (WorktreeChecker.checkWithHead).
    package var head: String?

    package init(
        branch: String?, changedFiles: UInt, unmergedCommits: UInt, worktree: String?,
        head: String? = nil
    ) {
        self.branch = branch
        self.changedFiles = changedFiles
        self.unmergedCommits = unmergedCommits
        self.worktree = worktree
        self.head = head
    }
}

// What the Delete dialog knows about the worktree of the session.
package enum DeleteCheck: Sendable, Equatable {
    // No check ran yet. The run plan gives this text, and the runner makes the final text after
    // the check.
    case unchecked
    // Another session uses the folder, so the Delete keeps it and runs no check.
    case shared
    case failed
    case checked(WorktreeCheck)
}

package enum ConfirmKind: Sendable, Equatable {
    case stop, takeControl
    case delete(DeleteCheck)
}

// first: the button shows the confirm label. again: the button shows the confirmAgain label.
package enum ConfirmStep: Sendable {
    case first, again
}

package enum Confirm {
    // The second click counts only this long after the label change. So a held key or a fast
    // double click cannot pass both steps.
    package static let againWait = Duration.milliseconds(500)

    // The sentence of a Delete body when the check shows changed files. claude rm keeps a
    // worktree with changes that are not committed.
    private static let keepsChanges =
        "A worktree with uncommitted changes can't be deleted. Commit or discard them first."
    // A Delete in a folder that another session uses. Bifrost runs claude rm for it at the Delete
    // of the last session in that folder.
    private static let sharedKeeps = "The folder is kept, another session uses it."
    private static let sharedLater =
        "Removed from the list now, and from Claude Code with the last session in this folder."

    // The texts of the dialog, or nil when the action needs no confirmation. A Stop only asks when
    // it would cut off work, of the session or of its agents. Delete and Take control always ask.
    package static func text(_ kind: ConfirmKind, _ row: SessionRow) -> ConfirmText? {
        switch kind {
        case .stop: stopText(row)
        case .takeControl: takeControlText(row)
        case .delete(let check): deleteText(row, check)
        }
    }

    // The result of a click on the confirm button in the state. The label is the label after
    // the click. With confirmAgain, the first click only changes the label. Only the second click
    // confirms, and only againWait or more after the label change. sinceAgain is that time.
    package static func step(_ state: ConfirmStep, _ text: ConfirmText, sinceAgain: Duration)
        -> (label: String, resolve: Bool)
    {
        guard let again = text.confirmAgain else { return (text.confirm, true) }
        return (again, state == .again && sinceAgain >= againWait)
    }

    // The label of the confirm button in the state.
    package static func label(_ state: ConfirmStep, _ text: ConfirmText) -> String {
        if state == .again, let again = text.confirmAgain { return again }
        return text.confirm
    }

    // MARK: - The texts

    private static func stopText(_ row: SessionRow) -> ConfirmText? {
        let label = ActionID.stop.title
        // A session that waits for its agents works on in the registry, but it has no turn to cut.
        if row.state == .working, row.activity.state != .waitingForAgents {
            let body =
                "\(named(row)) is working right now. Stop it anyway? The current turn will end."
            return ConfirmText(title: label, body: body, confirm: label)
        }
        return agentsAtWork(row.activity).map {
            ConfirmText(title: label, body: "\($0) still working. Stop anyway?", confirm: label)
        }
    }

    // The agents that would lose their work with the session, whatever box its row has. nil for
    // none. The one that waits for your approval isn't at work.
    private static func agentsAtWork(_ activity: SessionActivity) -> String? {
        switch activity.state {
        // These are only said once no agent works, so one in the list is one whose end got lost.
        case .finished, .interrupted, .parked: return nil
        case .working, .waitingForAgents, .question, .approval, .error, nil: break
        }
        let count = activity.agents.filter { $0.state == .working }.count
        if count > 0 { return count == 1 ? "1 agent is" : "\(count) agents are" }
        return activity.state == .waitingForAgents ? "Its agents are" : nil
    }

    private static func takeControlText(_ row: SessionRow) -> ConfirmText {
        let label = ActionID.takeControl.title
        let who = row.name == row.claudeName ? "" : " \(named(row))"
        let app = row.terminalApp.map(withoutHiddenCharacters) ?? ""
        let place = app.isEmpty ? "its terminal" : app
        let body = "This closes the session\(who) in \(place) and moves it into Bifrost."
        return ConfirmText(title: label, body: body, confirm: label)
    }

    private static func deleteText(_ row: SessionRow, _ check: DeleteCheck) -> ConfirmText {
        let label = ActionID.delete.title
        // The title names the session, so it goes without the word "session" of the label:
        // "Delete fix-a".
        let title = "Delete \(named(row))"
        let again = "Delete anyway"
        // claude rm keeps the transcript file, so the text does not say that the conversation
        // goes.
        let plain = ConfirmText(
            title: title,
            body: "Removes the session from Claude Code and Bifrost.",
            confirm: label)
        switch check {
        case .unchecked:
            return plain
        case .shared:
            return ConfirmText(
                title: title, body: "\(sharedKeeps) \(sharedLater)", confirm: label)
        case .failed:
            return ConfirmText(
                title: title, body: "Couldn't check for unmerged work.",
                confirm: label, confirmAgain: again,
                openFolder: WorktreeRoot(cwd: row.cwd, stored: row.worktree)?.worktree)
        case .checked(let check):
            guard let worktree = check.worktree else { return plain }
            // git counts no ignored file, so a .env or a local database would go without a word.
            guard let work = unmergedWork(check) else {
                return ConfirmText(
                    title: title,
                    body: "\(plain.body) The worktree is deleted too, with any ignored files.",
                    confirm: label)
            }
            let place =
                check.branch.map { "on \(withoutHiddenCharacters($0))" } ?? "in its worktree"
            let keeps = check.changedFiles > 0 ? " \(keepsChanges)" : ""
            return ConfirmText(
                title: title, body: "\(work) \(place).\(keeps)",
                confirm: label, confirmAgain: again, openFolder: worktree)
        }
    }

    // The unmerged work of the check, for example "2 commits that are not merged and 1 changed
    // file", or nil for none. A count of 0 gives no part.
    private static func unmergedWork(_ check: WorktreeCheck) -> String? {
        var parts: [String] = []
        let commits = check.unmergedCommits
        if commits > 0 {
            parts.append(
                "\(commits) \(commits == 1 ? "commit" : "commits") that "
                    + "\(commits == 1 ? "is" : "are") not merged")
        }
        let files = check.changedFiles
        if files > 0 { parts.append("\(files) changed \(files == 1 ? "file" : "files")") }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }

    // The name of the session in a text. A local name comes with the Claude Code name, so the
    // text names the session without doubt. The names lose the hidden characters of a name, so
    // a bidi control in a name cannot reverse the rest of the text.
    private static func named(_ row: SessionRow) -> String {
        let name = withoutHiddenCharacters(row.name)
        guard row.name != row.claudeName else { return name }
        return "\(name) (Claude Code name: \(withoutHiddenCharacters(row.claudeName)))"
    }
}
