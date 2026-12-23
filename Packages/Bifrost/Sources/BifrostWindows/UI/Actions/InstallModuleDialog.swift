// The install dialog that Settings > Modules > Install from GitHub… opens (docs/behaviour/
// settings.md, "Settings > Modules"): a field for the repository, the hint, what the fetch is doing
// while it runs, and the reason of a refused fetch. Install fetches the latest release and checks
// its files, and once they're ready the dialog closes before anything asks, so Heimdall's panel
// isn't under the dialog layer when it asks about the install. Esc and Cancel close it even while
// it fetches, as nothing is installed until that panel's answer, and a click on the backdrop
// closes it unless it's fetching. The fetch is the shell's, so Windows knows nothing of Heimdall.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// The texts of the dialog, as the user approved them with the mockup on 2026-12-07.
package enum InstallModuleTexts {
    package static let title = "Install from GitHub"
    package static let repoLabel = "Repository"
    package static let placeholder = "owner/name or a github.com link"
    package static let hint =
        "Bifrost installs bifrost-module.json and module.js from the latest release. A private "
        + "repository needs you signed in to gh."
    package static let installButton = "Install"
    package static let cancelButton = "Cancel"
}

// What the fetch is doing, which the dialog shows while it runs. It only moves forward.
package enum InstallStep: Int, Sendable, Comparable {
    case lookingForRelease, downloading

    package var text: String {
        switch self {
        case .lookingForRelease: "Looking for the latest release…"
        case .downloading: "Downloading…"
        }
    }

    package static func < (lhs: InstallStep, rhs: InstallStep) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

@MainActor
@Observable
package final class InstallModuleDialogModel {
    // The repository as typed, with no hidden character.
    package private(set) var repo = ""
    // Why the last fetch was refused, until the text changes or the next fetch starts.
    package private(set) var refusal: String?
    // What the fetch is doing, and nil while none runs.
    package private(set) var step: InstallStep?
    // The count of the refused fetches. Each one gives the focus back to the field, and the view
    // reacts to the count rather than the end of the fetch, which SwiftUI could miss when a
    // fetch is refused at once.
    package private(set) var focusReturns = 0
    @ObservationIgnored package private(set) var isClosed = false
    // Keeps the focus in the dialog while the field is off during a fetch.
    @ObservationIgnored var holdFocus: @MainActor () -> Void = {}
    @ObservationIgnored var onClose: @MainActor (InstallModuleDialogModel) -> Void = { _ in }
    // Gets the latest release of the repo, telling each step as it starts, and gives the reason
    // of a refusal, or nil once the release is ready to install.
    @ObservationIgnored private let fetch:
        @MainActor (String, @escaping @Sendable (InstallStep) -> Void) async -> String?
    // Hears a ready release, once the dialog has closed.
    @ObservationIgnored private let done: @MainActor () -> Void
    // Hears the dialog close without a ready release: Cancel, Esc or the backdrop.
    @ObservationIgnored private let cancelled: @MainActor () -> Void
    @ObservationIgnored private var fetchTask: Task<String?, Never>?
    // Each fetch adds one, so a late step or answer of an earlier one goes nowhere.
    @ObservationIgnored private var attempt = 0

    package init(
        fetch: @escaping @MainActor (String, @escaping @Sendable (InstallStep) -> Void) async
            -> String?,
        done: @escaping @MainActor () -> Void,
        cancelled: @escaping @MainActor () -> Void = {}
    ) {
        self.fetch = fetch
        self.done = done
        self.cancelled = cancelled
    }

    package var fetching: Bool { step != nil }

    // Install is off for a blank field and while a fetch runs.
    package var canInstall: Bool { !isClosed && !fetching && !repo.trimmed().isEmpty }

    // A typed or pasted text loses every hidden or unsafe character, which no repository name
    // holds, so what the field holds is what GitHub hears. A new text clears the reason, and the
    // field keeps its text while a fetch runs.
    package func type(_ text: String) {
        guard !fetching, !isClosed else { return }
        let clean = withoutHiddenCharacters(cleanText(text))
        guard clean != repo else { return }
        repo = clean
        refusal = nil
    }

    // Fetches the release. A refusal keeps the dialog open with its reason and the field's text,
    // and a ready release closes the dialog, then tells done.
    package func install() async {
        guard canInstall else { return }
        attempt += 1
        let number = attempt
        refusal = nil
        step = .lookingForRelease
        holdFocus()
        let report: @Sendable (InstallStep) -> Void = { [weak self] step in
            Task { @MainActor in self?.advance(to: step, in: number) }
        }
        let (fetch, repo) = (fetch, repo)
        let work = Task { await fetch(repo, report) }
        fetchTask = work
        let answer = await work.value
        guard !isClosed, number == attempt else { return }
        fetchTask = nil
        step = nil
        if let answer {
            refusal = answer
            focusReturns += 1
        } else {
            close()
            done()
        }
    }

    // Cancel and Esc close the dialog, even while it fetches, and the fetch is called off.
    package func cancel() {
        guard !isClosed else { return }
        fetchTask?.cancel()
        close()
        cancelled()
    }

    // A click on the backdrop closes the dialog like Cancel, but not while it fetches.
    package func backdropClick() {
        guard !fetching else { return }
        cancel()
    }

    private func advance(to next: InstallStep, in number: Int) {
        guard number == attempt, let step, step < next else { return }
        self.step = next
    }

    private func close() {
        isClosed = true
        fetchTask = nil
        step = nil
        onClose(self)
    }
}

struct InstallModuleDialogView: View {
    let model: InstallModuleDialogModel
    let style: PanelStyle
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(12)) {
            DialogTitle(text: InstallModuleTexts.title, style: style)
            VStack(alignment: .leading, spacing: style.points(8)) {
                Text(InstallModuleTexts.repoLabel)
                    .font(style.font(12))
                    .foregroundStyle(style.dim)
                TextField(
                    InstallModuleTexts.repoLabel,
                    text: Binding(get: { model.repo }, set: { model.type($0) }),
                    prompt: Text(InstallModuleTexts.placeholder).foregroundStyle(style.dim)
                )
                .focused($focused)
                .disabled(model.fetching)
                .modifier(DialogFieldStyle(style: style, focused: focused))
                .accessibilityLabel(InstallModuleTexts.repoLabel)
                .onSubmit { Task { await model.install() } }
                DialogNote(text: InstallModuleTexts.hint, style: style)
                if let step = model.step {
                    DialogNote(text: step.text, style: style)
                }
                // The refusal's line runs the width of the box, as in the mockup. Some refusals
                // carry a part of the release, such as its tag, so the line is clipped as
                // Settings clips the same texts, and marks in them can't paint over the buttons.
                if let refusal = model.refusal {
                    ErrorLineView(text: refusal, metrics: style.metrics, close: nil)
                        .clipped()
                        .padding(.horizontal, -style.points(16))
                }
            }
            HStack(spacing: style.points(8)) {
                Spacer(minLength: 0)
                Button(InstallModuleTexts.cancelButton) { model.cancel() }
                    .buttonStyle(DialogButtonStyle(style: style))
                Button(InstallModuleTexts.installButton) { Task { await model.install() } }
                    .buttonStyle(DialogButtonStyle(style: style, strong: true))
                    .disabled(!model.canInstall)
            }
        }
        // A container with the title as its name, so the field, the lines and the buttons stay
        // elements of their own rather than all taking the title.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InstallModuleTexts.title)
        .focusOnAppear { focused = true }
        // While a fetch runs the field is off and the layer holds the focus, and after a refusal
        // the field takes it again (focusReturns).
        .onChange(of: model.fetching) { _, fetching in if fetching { focused = false } }
        .onChange(of: model.focusReturns) { focused = true }
    }
}
