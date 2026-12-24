import AppKit
import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

@testable import BifrostWindows

// The install dialog of Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"):
// Install needs a repository, a refusal keeps the dialog open with its reason and the field's
// text, a ready release closes the dialog before done hears it, Esc and Cancel close it even
// while it fetches, the backdrop doesn't while it fetches, and a paste loses its hidden
// characters. The fetch is a fake that records what it was asked, so no test reaches GitHub.

// The shell's side of the dialog: the fetch, with the steps it tells and its answer, and what
// done and cancelled heard.
@MainActor
private final class FakeFetch {
    var asked: [String] = []
    var steps: [InstallStep] = []
    // A refusal's reason, or nil for a release that's ready.
    var answer: String?
    // Holds the fetch until the test opens it.
    var gate: TestGate?
    var done = 0
    var cancelled = 0
    // Whether the dialog still showed when done heard the release.
    var openAtDone: Bool?

    func fetch(_ repo: String, _ step: @escaping @Sendable (InstallStep) -> Void) async -> String? {
        asked.append(repo)
        for each in steps { step(each) }
        await gate?.pass()
        return answer
    }
}

private let notFound =
    "Bifrost couldn't find that repository. If it's private, sign in to gh in Terminal and try "
    + "again."

@MainActor
@Suite("the install dialog", .serialized, .testTimeLimit)
struct InstallModuleDialogTests {
    // Opens the dialog on a host of its own and gives its model.
    private func open(_ fake: FakeFetch) throws -> (DialogHost, InstallModuleDialogModel) {
        UITestApp.prepare()
        let host = DialogHost(look: PanelLook(), clock: ManualClock())
        let opened = host.openInstallModule(
            fetch: { await fake.fetch($0, $1) },
            done: { [weak host] in
                fake.done += 1
                fake.openAtDone = host?.isOpen
            }, cancelled: { fake.cancelled += 1 })
        #expect(opened)
        guard case .installModule(let model) = host.dialog else {
            throw DialogMissing()
        }
        return (host, model)
    }

    private struct DialogMissing: Error {}

    @Test func theTextsAreTheApprovedOnes() {
        expectEqual(InstallModuleTexts.title, "Install from GitHub")
        expectEqual(InstallModuleTexts.repoLabel, "Repository")
        expectEqual(InstallModuleTexts.placeholder, "owner/name or a github.com link")
        expectEqual(
            InstallModuleTexts.hint,
            "Bifrost installs bifrost-module.json and module.js from the latest release. A "
                + "private repository needs you signed in to gh.")
        expectEqual(InstallStep.lookingForRelease.text, "Looking for the latest release…")
        expectEqual(InstallStep.downloading.text, "Downloading…")
    }

    // Install is off for a blank field, and a press then fetches nothing. A second dialog
    // doesn't open over this one.
    @Test func installNeedsARepo() async throws {
        let fake = FakeFetch()
        let (host, model) = try open(fake)
        let second = host.openInstallModule(fetch: { _, _ in nil }, done: {})
        #expect(!second)
        #expect(!model.canInstall)
        await model.install()
        model.type("   ")
        #expect(!model.canInstall)
        await model.install()
        #expect(fake.asked.isEmpty && host.isOpen && !model.fetching)
        model.type("owner-a/notes-module")
        #expect(model.canInstall)
    }

    // A refusal shows in the dialog with the field's text kept, so the user can put it right,
    // and Install is on again. A new text clears the reason.
    @Test func aRefusalShowsInTheDialog() async throws {
        let fake = FakeFetch()
        fake.answer = notFound
        let (host, model) = try open(fake)
        model.type("owner-a/notes-modul")
        await model.install()
        expectEqual(fake.asked, ["owner-a/notes-modul"])
        #expect(model.refusal == notFound && model.repo == "owner-a/notes-modul")
        #expect(host.isOpen && !model.fetching && model.canInstall)
        expectEqual(model.focusReturns, 1)
        #expect(fake.done == 0 && fake.cancelled == 0)

        // The dialog shows the reason under the hint.
        let view = NSHostingView(
            rootView: InstallModuleDialogView(
                model: model, style: PanelStyle(look: host.look)
            ).environment(\.accessibilityEnabled, true))
        view.frame = NSRect(x: 0, y: 0, width: 420, height: 300)
        let window = NSWindow(
            contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let found = await waitUntil {
            view.layoutSubtreeIfNeeded()
            return shows(notFound, in: view) && shows(InstallModuleTexts.hint, in: view)
        }
        #expect(found, "\(labels(in: view))")

        model.type("owner-a/notes-module")
        #expect(model.refusal == nil)
    }

    // While the fetch runs Install is off and the dialog says what it's doing, the backdrop
    // doesn't close it, and once the release is ready the dialog closes before done hears it.
    @Test func aReadyReleaseClosesTheDialog() async throws {
        let fake = FakeFetch()
        fake.steps = [.lookingForRelease, .downloading]
        let gate = TestGate()
        defer { gate.openAll() }
        fake.gate = gate
        let (host, model) = try open(fake)
        model.type("owner-a/notes-module")
        let install = Task { await model.install() }
        #expect(await gate.waitUntilHolding())
        #expect(model.fetching && !model.canInstall)
        await waitUntil { model.step == .downloading }
        host.backdropClick()
        #expect(host.isOpen)
        gate.openAll()
        await install.value
        #expect(!host.isOpen && host.dialog == nil)
        #expect(fake.done == 1 && fake.openAtDone == false && fake.cancelled == 0)
    }

    // Esc and Cancel close the dialog and tell cancelled, even while it fetches, and a fetch
    // that ends after that tells nothing. A click on the backdrop closes it while it doesn't.
    @Test func escCancels() async throws {
        let fake = FakeFetch()
        let (host, model) = try open(fake)
        model.type("owner-a/notes-module")
        host.escape()
        #expect(!host.isOpen && fake.cancelled == 1)
        host.escape()
        model.cancel()
        expectEqual(fake.cancelled, 1)

        let gate = TestGate()
        defer { gate.openAll() }
        fake.gate = gate
        let (busyHost, busy) = try open(fake)
        busy.type("owner-a/notes-module")
        let install = Task { await busy.install() }
        #expect(await gate.waitUntilHolding())
        busyHost.escape()
        #expect(!busyHost.isOpen && fake.cancelled == 2)
        gate.openAll()
        await install.value
        #expect(fake.done == 0 && fake.cancelled == 2)

        fake.gate = nil
        let (idleHost, idle) = try open(fake)
        idleHost.backdropClick()
        #expect(!idleHost.isOpen && fake.cancelled == 3)
        let (_, cancelled) = try open(fake)
        cancelled.cancel()
        #expect(fake.cancelled == 4 && !idle.canInstall)
    }

    // The field keeps its text while the fetch runs, as anything typed meanwhile is ignored, and
    // after a refusal the text is the one that was fetched.
    @Test func theFieldKeepsItsTextWhileFetching() async throws {
        let fake = FakeFetch()
        fake.answer = notFound
        let gate = TestGate()
        defer { gate.openAll() }
        fake.gate = gate
        let (_, model) = try open(fake)
        model.type("owner-a/notes-module")
        let install = Task { await model.install() }
        #expect(await gate.waitUntilHolding())
        model.type("someone-else/other")
        expectEqual(model.repo, "owner-a/notes-module")
        await model.install()
        expectEqual(fake.asked, ["owner-a/notes-module"])
        gate.openAll()
        await install.value
        #expect(model.repo == "owner-a/notes-module" && model.refusal == notFound)
        model.type("owner-a/notes")
        expectEqual(model.repo, "owner-a/notes")
    }

    // A paste loses every hidden character, so what GitHub hears is what the field shows, and a
    // paste of nothing but hidden characters leaves Install off.
    @Test func aPasteLosesItsHiddenCharacters() async throws {
        let fake = FakeFetch()
        let (_, model) = try open(fake)
        model.type("owner-a\u{200B}/notes\u{202E}-module\u{2066}\u{2028}\u{00AD}\n")
        expectEqual(model.repo, "owner-a/notes-module")
        model.type("\u{200B}\u{202E}\u{FEFF}")
        #expect(model.repo.isEmpty && !model.canInstall)
        model.type("\u{200D}owner-a/notes-module")
        await model.install()
        expectEqual(fake.asked, ["owner-a/notes-module"])
    }

    // A step that an earlier fetch tells after its refusal goes nowhere, so the next fetch's
    // line says what that fetch is doing, and only its own steps move it on.
    @Test func aLateStepFromAnEarlierFetchGoesNowhere() async throws {
        let steps = KeptSteps()
        let gate = TestGate()
        defer { gate.openAll() }
        UITestApp.prepare()
        let host = DialogHost(look: PanelLook(), clock: ManualClock())
        let opened = host.openInstallModule(
            fetch: { _, step in
                steps.kept.append(step)
                if steps.kept.count > 1 { await gate.pass() }
                return notFound
            }, done: {})
        #expect(opened)
        guard case .installModule(let model) = host.dialog else { throw DialogMissing() }
        model.type("owner-a/notes-module")
        await model.install()
        #expect(model.refusal == notFound && model.step == nil)

        let second = Task { await model.install() }
        #expect(await gate.waitUntilHolding())
        expectEqual(model.step, .lookingForRelease)
        steps.kept[0](.downloading)
        // Each step reaches the model in a main-actor task of its own, so one queued after the
        // late step runs once that step has had its turn.
        await Task { @MainActor in }.value
        expectEqual(model.step, .lookingForRelease)
        steps.kept[1](.downloading)
        #expect(await waitUntil { model.step == .downloading })
        gate.openAll()
        await second.value
    }
}

// The step reports each fetch was given, in order.
@MainActor
private final class KeptSteps {
    var kept: [@Sendable (InstallStep) -> Void] = []
}

// True when an accessibility element under the view has the text as its label or value.
@MainActor
private func shows(_ text: String, in view: NSView) -> Bool {
    labels(in: view).contains(text)
}

// The labels and text values of the accessibility elements under the view.
@MainActor
private func labels(in view: NSView) -> [String] {
    var found: [String] = []
    var next: [AnyObject] = [view]
    while let item = next.popLast() {
        let value: Any? = item.accessibilityValue?() ?? nil
        if let label = item.accessibilityLabel?() ?? nil { found.append(label) }
        if let text = value as? String { found.append(text) }
        next += ((item.accessibilityChildren?() ?? nil) ?? []).map { $0 as AnyObject }
    }
    return found
}
