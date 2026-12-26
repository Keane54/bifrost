// The rows of Settings > Daily update that say where the user's work is and how they write
// (docs/behaviour/daily-update.md, "Settings > Daily update"): the picked repositories with their
// work area, the other addresses, the finished states, and "How you write" with its suggestion.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLook
import Foundation
import SwiftUI

// What the folder picker gave.
package enum RepositoryPick: Sendable, Equatable {
    // The real path of the repository, or of the worktree that was picked.
    case found(String)
    case cancelled
    // Git finds no repository in the folder with this name.
    case notARepository(String)
    // There's no git to ask yet.
    case notReady
}

// What "Suggest from my examples" gave.
package enum StyleSuggestion: Sendable, Equatable {
    case made(String)
    case failed(String)
}

extension DailyUpdateSection {
    // MARK: - The repositories

    package var canAddRepo: Bool { daily.repos.count < DailySettings.maxRepos }

    // Pick one more. A folder in a repository gives the repository.
    package func addRepo() async {
        guard !state.picking else { return }
        state.picking = true
        defer { state.picking = false }
        switch await links.pickRepository() {
        case .cancelled: return
        case .notReady: model.refuse(id(.repos), reason: DailyUpdateRows.repoNotReady)
        case .notARepository(let name):
            model.refuse(id(.repos), reason: DailyUpdateRows.notARepository(name))
        case .found(let path):
            guard !daily.repos.contains(where: { $0.path == path }) else {
                model.refuse(id(.repos), reason: DailyUpdateRows.repoThere)
                return
            }
            _ = await commit(.repos) { settings in
                if !settings.repos.contains(where: { $0.path == path }) {
                    settings.repos.append(DailyRepo(path: path))
                }
            }?.value
        }
    }

    // The paths of the repositories that aren't on GitHub. One that git can't read isn't in it.
    func reposNotOnGitHub() async -> Set<String> {
        var found: Set<String> = []
        for repo in daily.repos where !Task.isCancelled {
            if await links.isOnGitHub(repo.path) == false { found.insert(repo.path) }
        }
        return found
    }

    // The repository stays where it is. Only the update stops reading it.
    @discardableResult
    package func removeRepo(_ path: String) -> Task<Bool, Never>? {
        commit(.repos) { $0.repos.removeAll { $0.path == path } }
    }

    // nil: the area descriptions decide.
    @discardableResult
    package func set(repo path: String, area: String?) -> Task<Bool, Never>? {
        commit(.repos) { settings in
            if let index = settings.repos.firstIndex(where: { $0.path == path }) {
                settings.repos[index].area = area
            }
        }
    }

    // MARK: - The lists in one field

    package func saveEmails(_ text: String) -> TextSave {
        let list = DailyUpdateRows.list(text)
        return textSave { $0.emails = list }
    }

    package func saveDoneStates(_ text: String) -> TextSave {
        let list = DailyUpdateRows.list(text)
        return textSave { $0.doneStates = list }
    }

    // MARK: - How you write

    // Only a draft from repositories uses it.
    package var showsStyle: Bool { !daily.repos.isEmpty }

    package func saveStyle(_ text: String) -> TextSave { textSave { $0.style = text } }

    package var canSuggestStyle: Bool {
        !state.suggesting && daily.allExamples.contains { !$0.isEmpty }
    }

    static let styleKey = "style"

    // Ask the agent what the examples have in common. The answer is shown and not saved. It takes
    // the place of the box, so the edit there ends first, and the box is off until it comes.
    package func suggestStyle() async {
        guard canSuggestStyle else { return }
        model.endEditing()
        state.suggesting = true
        state.styleError = nil
        defer { state.suggesting = false }
        switch await links.suggestStyle() {
        case .made(let text): state.suggestion = text
        case .failed(let reason): state.styleError = reason
        }
    }

    @discardableResult
    package func keepSuggestion() -> Task<Bool, Never>? {
        guard let text = state.suggestion?.trimmed() else { return nil }
        guard let saving = commit(.examples, { $0.style = text }) else { return nil }
        let state = state
        return Task {
            let ok = await saving.value
            if ok {
                state.suggestion = nil
                model.giveUp(id(.examples), Self.styleKey)
            }
            return ok
        }
    }

    // What was there before is still saved.
    package func discardSuggestion() { state.suggestion = nil }
}

struct RepositoryRows: View {
    // The repositories are read once for each of these, and not when the rows are drawn again.
    private struct Listed: Equatable {
        let opens: Int
        let paths: [String]
    }

    let section: DailyUpdateSection
    let style: PanelStyle
    @State private var notOnGitHub: Set<String> = []

    private var model: SettingsModel { section.model }

    var body: some View {
        let repos = section.daily.repos
        let row = section.id(.repos)
        SettingRow(
            model: model, row: row, label: DailyUpdateRow.repos.rawValue,
            hint: DailyUpdateRows.reposHint
        ) {
            Button(DailyUpdateRows.addRepoButton) { Task { await section.addRepo() } }
                .buttonStyle(SettingsLook.button(style))
                .disabled(!section.canAddRepo || section.state.picking)
        } detail: {
            VStack(alignment: .leading, spacing: style.points(6)) {
                ForEach(repos) { repo in
                    HStack(spacing: style.points(8)) {
                        VStack(alignment: .leading, spacing: style.points(2)) {
                            Text(repo.name)
                                .lineLimit(1)
                                .background(TipAnchor(text: repo.path, side: .top))
                            if notOnGitHub.contains(repo.path) {
                                Text(DailyUpdateRows.notOnGitHub).noteText(style)
                            }
                        }
                        Spacer(minLength: 0)
                        areaPicker(repo)
                        Button(DailyUpdateRows.removeButton) { section.removeRepo(repo.path) }
                            .buttonStyle(SettingsLook.button(style))
                    }
                }
                if !repos.isEmpty {
                    Text(DailyUpdateRows.sentHint)
                        .noteText(style)
                }
            }
            .pageSides(style)
            .padding(.bottom, repos.isEmpty ? 0 : style.points(8))
        }
        .task(id: Listed(opens: model.opens, paths: repos.map(\.path))) {
            let found = await section.reposNotOnGitHub()
            if !Task.isCancelled { notOnGitHub = found }
        }
        SettingRow(
            model: model, row: section.id(.emails), label: DailyUpdateRow.emails.rawValue,
            hint: DailyUpdateRows.emailsHint
        ) {
            DraftField(
                model: model, row: section.id(.emails), label: DailyUpdateRow.emails.rawValue,
                saved: section.daily.emails.joined(separator: ", "), width: 220,
                save: section.saveEmails)
        }
    }

    // With one area there's nothing to choose.
    @ViewBuilder
    private func areaPicker(_ repo: DailyRepo) -> some View {
        let areas = section.daily.areas
        if areas.count > 1 {
            SettingsMenu(
                style: style, label: DailyUpdateRows.repoAreaLabel,
                value: areas.contains { $0.id == repo.area } ? repo.area ?? "" : "",
                choices: [RowChoice("", DailyUpdateRows.anyArea)]
                    + areas.map { RowChoice($0.id, $0.name) },
                choose: { section.set(repo: repo.path, area: $0.isEmpty ? nil : $0) })
        }
    }
}

// "How you write" under the examples. A suggestion takes the place of the box until it's kept or
// discarded, and can be changed first.
struct StyleBox: View {
    let section: DailyUpdateSection
    let style: PanelStyle
    @FocusState private var hasKeyboard: Bool

    var body: some View {
        let state = section.state
        let model = section.model
        VStack(alignment: .leading, spacing: style.points(6)) {
            Text(DailyUpdateRows.styleLabel)
            if state.suggestion != nil {
                TextEditor(
                    text: Binding(
                        get: { state.suggestion ?? "" }, set: { state.suggestion = $0 })
                )
                .font(style.font(.prose))
                .scrollContentBackground(.hidden)
                .focused($hasKeyboard)
                .padding(style.points(5))
                .frame(height: style.points(110))
                .fieldShape(style, hasKeyboard: hasKeyboard)
                .accessibilityLabel(DailyUpdateRows.styleLabel)
                HStack(spacing: style.points(8)) {
                    Button(DailyUpdateRows.keepButton) { section.keepSuggestion() }
                        .buttonStyle(SettingsLook.button(style, main: true))
                    Button(DailyUpdateRows.discardButton) { section.discardSuggestion() }
                        .buttonStyle(SettingsLook.button(style))
                    Text(DailyUpdateRows.notSaved).noteText(style)
                }
            } else {
                DraftArea(
                    model: model, row: section.id(.examples), saved: section.daily.style, lines: 4,
                    key: DailyUpdateSection.styleKey, enabled: !state.suggesting,
                    save: section.saveStyle)
                HStack(spacing: style.points(8)) {
                    Button(DailyUpdateRows.suggestButton) {
                        Task { await section.suggestStyle() }
                    }
                    .buttonStyle(SettingsLook.button(style))
                    .disabled(!section.canSuggestStyle)
                    if state.suggesting {
                        Text(DailyUpdateRows.suggesting).noteText(style)
                    } else if !section.daily.style.isEmpty {
                        Text(DailyUpdateRows.newExampleHint).noteText(style)
                    }
                }
            }
            Text(DailyUpdateRows.styleHint)
                .noteText(style)
            ErrorLine(model: model, message: state.styleError) { state.styleError = nil }
        }
    }
}
