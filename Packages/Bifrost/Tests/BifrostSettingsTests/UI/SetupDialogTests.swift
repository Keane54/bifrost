import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostLive
@testable import BifrostSettings
@testable import BifrostWindows

// The Setup dialog (docs/behaviour/live.md, "The Setup dialog"): the open at a first start with
// no plugin, the three rows with their controls, errors and notes, Done, the panel again from
// Settings > General, and Esc and a click outside that do nothing. The controls are the real
// controls in a test home, with plugin commands that run no program (LiveParts), and the dialog
// shows in a real dialog layer (DialogHost).
//
// A test that checks that the dialog did not open by itself asks for the introduction after the
// first reads. The dialog follows the state in order, so a dialog of the first start would show
// before that request, and the dialog that opens would be the first-start dialog.

@MainActor
@Suite("the Setup dialog", .serialized, .testTimeLimit, .tags(.window))
struct SetupDialogTests {
    @Test func theDialogOpensAtTheFirstStartWithEverythingOff() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        // Before the first reads there is no status, so nothing opens.
        #expect(!s.host.isOpen)
        await s.live.attach()
        let model = try await s.shown()
        #expect(model.mode == .first)
        #expect(SetupRow.allCases.map(model.control) == [.install, .install, .toggle(on: false)])
        for row in SetupRow.allCases {
            #expect(!model.isOff(row))
            #expect(model.notes(row) == [])
        }
        #expect(!model.needsReload)
        #expect(s.live.livePlugins.writes == [])
        #expect(s.live.skillsPlugins.writes == [])
        #expect(!s.settings.store.settings.setupDone)
    }

    @Test func eachRowHasItsTexts() async throws {
        #expect(SetupMode.first.title == "Welcome to Bifrost")
        #expect(SetupMode.again.title == "Get started with Bifrost")
        #expect(
            SetupRow.intro
                == "Make the most of Bifrost with these optional features. You can change them at "
                + "any time in Settings.")
        #expect(
            SetupRow.allCases.map(\.name) == ["Live details", "Bifrost skills", "Account usage"])
        #expect(
            SetupRow.allCases.map(\.about) == [
                "See when Claude finishes or needs your attention, alongside live model, context "
                    + "usage and cost information.",
                "Give Claude additional skills for reviewing pull requests, resolving comments, "
                    + "refining plans and handing over sessions.",
                "Track your Claude plan usage across all your devices, even when you have no "
                    + "active sessions.",
            ])
        #expect(
            SetupRow.allCases.map(\.secondary) == [
                nil, nil,
                "Uses your existing Claude Code credentials from Keychain. macOS may ask for "
                    + "permission.",
            ])
        #expect(
            SetupRow.allCases.map(\.moreTitle) == [
                "What this changes", "What this changes", "How this works",
            ])
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        #expect(
            model.details(.live) == [
                "Copy the Live details plugin files to the folder ~/.bifrost/mod.",
                #"Add that folder as the plugin marketplace "bifrost-local", then install the "#
                    + #"plugin "bifrost-live" for your user with claude plugin."#,
            ])
        #expect(model.details(.skills) == SkillsNotice.steps)
        #expect(
            model.details(.usage) == [
                "Bifrost uses your Claude Code access token to request usage information directly "
                    + "from Anthropic approximately every five minutes, and when you open the "
                    + "Usage HUD. Your credentials are never saved or logged by Bifrost.",
                "Bifrost reads the login with Apple's security tool, so that's the name macOS "
                    + "shows if it asks. Allow covers one read, so macOS can ask again at the "
                    + "next. Always Allow stops the question by giving that tool lasting access, "
                    + "which isn't limited to Bifrost.",
                "Claude Code renews this token, so updates may pause if you haven't used it for a "
                    + "while.",
                "When disabled, Bifrost uses the usage information reported by your sessions "
                    + "through Live details.",
            ])
    }

    // The dialog opens by itself only at a start with no saved choice, or when it never showed
    // before, and with a test home only when the test asks for it.
    @Test func theDialogOpensByItselfOnlyWhenTheStartAllowsIt() async throws {
        #expect(SetupDialog.opensAtStart(testHome: false, environment: [:]))
        #expect(!SetupDialog.opensAtStart(testHome: true, environment: [:]))
        #expect(!SetupDialog.opensAtStart(testHome: true, environment: ["BIFROST_TEST_SETUP": "0"]))
        #expect(SetupDialog.opensAtStart(testHome: true, environment: ["BIFROST_TEST_SETUP": "1"]))
        for (atStart, setupDone) in [(false, false), (true, true)] {
            let s = try await SetupParts(atStart: atStart)
            defer { s.finish() }
            if setupDone {
                try await s.settings.store.edit { $0.setupDone = true }
                #expect(await s.seen.claim() == .first)
            }
            await s.live.attach()
            s.settings.model.showIntroduction()
            #expect(try await s.shown().mode == .again)
        }
    }

    // Install gives the row a switch that is on. The switch turns the plugin off and on again and
    // never removes it. The reload note shows from the first good change.
    @Test(arguments: [SetupRow.live, .skills])
    func aPluginInstallsThenTurnsOffAndOn(row: SetupRow) async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        let (plugins, other) =
            row == .live
            ? (s.live.livePlugins, s.live.skillsPlugins)
            : (s.live.skillsPlugins, s.live.livePlugins)
        await model.press(.install, row)
        #expect(model.control(row) == .toggle(on: true))
        #expect(model.notes(row) == [])
        #expect(model.needsReload)
        await model.press(.toggle(on: true), row)
        #expect(model.control(row) == .toggle(on: false))
        await model.press(.toggle(on: false), row)
        #expect(model.control(row) == .toggle(on: true))
        let id = row == .live ? "bifrost-live@bifrost-local" : "bifrost@bifrost-skills"
        #expect(plugins.writes.contains("install \(id)"))
        #expect(plugins.writes.contains("disable \(id)"))
        #expect(plugins.writes.contains("enable \(id)"))
        #expect(!plugins.writes.contains { $0.hasPrefix("uninstall") })
        #expect(other.writes == [])
        #expect(!s.settings.store.settings.accountUsage)
    }

    // Account usage is the setting of Settings > General. It needs no reload.
    @Test func accountUsageTurnsTheSettingOnAndOff() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        await model.press(.toggle(on: false), .usage)
        #expect(s.settings.store.settings.accountUsage)
        #expect(model.control(.usage) == .toggle(on: true))
        await model.press(.toggle(on: true), .usage)
        #expect(!s.settings.store.settings.accountUsage)
        #expect(model.control(.usage) == .toggle(on: false))
        #expect(!model.needsReload)
    }

    // Done saves the end of the setup, also with everything off, and the dialog does not open
    // again by itself.
    @Test func doneSavesTheChoiceAndClosesTheDialog() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        model.done()
        await model.saving?.value
        #expect(model.isClosed)
        #expect(!s.host.isOpen)
        #expect(s.settings.store.settings.setupDone)
        #expect(!s.settings.store.settings.accountUsage)
        // A closed dialog does nothing.
        await model.press(.install, .live)
        #expect(s.live.livePlugins.writes == [])
        s.settings.model.showIntroduction()
        #expect(try await s.shown().mode == .again)
    }

    // People who already use Bifrost get the panel one time, as "Get started with Bifrost". It
    // changes no setting and no plugin. The note comes before it opens, so it doesn't come back
    // after a quit or a crash while it shows.
    @Test func peopleWhoAlreadyUseBifrostGetItOneTime() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let seen = SetupSeen(folder: folder.url)
        let s = try await SetupParts(
            live: FakePlugins(.live, installed: true, enabled: true),
            skills: FakePlugins(.skills, installed: true, enabled: false), seen: seen)
        defer { s.finish() }
        try await s.settings.store.edit { $0.setupDone = true }
        let before = s.settings.store.settings
        await s.live.attach()
        let model = try await s.shown()
        #expect(model.mode == .again)
        #expect(model.control(.skills) == .toggle(on: false))
        #expect(model.control(.usage) == .toggle(on: false))
        #expect(s.settings.store.settings == before)
        #expect(s.live.livePlugins.writes == [] && s.live.skillsPlugins.writes == [])

        // The next start, with no Done in this one.
        let next = try await SetupParts(seen: seen)
        defer { next.finish() }
        try await next.settings.store.edit { $0.setupDone = true }
        await next.live.attach()
        await waitUntil { next.setup.startHandled }
        #expect(!next.host.isOpen)
        // Show introduction still opens it.
        next.settings.model.showIntroduction()
        #expect(try await next.shown().mode == .again)
    }

    // Somebody new installs Live details in the panel and quits with no Done. The next start
    // counts the plugin as the choice, and doesn't take them for somebody who never saw it.
    @Test func somebodyWhoSawItAsNewDoesNotGetItAgain() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let seen = SetupSeen(folder: folder.url)
        let s = try await SetupParts(seen: seen)
        defer { s.finish() }
        await s.live.attach()
        #expect(try await s.shown().mode == .first)
        await s.setup.noting?.value
        let next = try await SetupParts(
            live: FakePlugins(.live, installed: true, enabled: true), seen: seen)
        defer { next.finish() }
        await next.live.attach()
        await waitUntil { next.setup.startHandled && next.settings.store.settings.setupDone }
        #expect(!next.host.isOpen)
    }

    // With no way to note it, the panel would come back at each start, so it doesn't open. It
    // opens at the first start that can note it.
    @Test func withNoNoteItDoesNotOpenForPeopleWhoAlreadyUseBifrost() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let missing = folder.url.appending(path: "missing")
        for start in 1...3 {
            if start == 3 {
                try FileManager.default.createDirectory(
                    at: missing, withIntermediateDirectories: false)
            }
            let s = try await SetupParts(seen: SetupSeen(folder: missing))
            defer { s.finish() }
            try await s.settings.store.edit { $0.setupDone = true }
            await s.live.attach()
            await waitUntil { s.setup.startHandled }
            #expect(s.host.isOpen == (start == 3))
        }
    }

    // Two copies of Bifrost that start at once: one of them shows the panel.
    @Test func twoCopiesShowItOneTime() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let seen = SetupSeen(folder: folder.url)
        let one = try await SetupParts(seen: seen)
        defer { one.finish() }
        let two = try await SetupParts(seen: seen)
        defer { two.finish() }
        for s in [one, two] { try await s.settings.store.edit { $0.setupDone = true } }
        async let first: Void = one.live.attach()
        async let second: Void = two.live.attach()
        _ = await (first, second)
        await waitUntil { one.setup.startHandled && two.setup.startHandled }
        #expect(one.host.isOpen != two.host.isOpen)
    }

    // An installed plugin, on or off, is already a choice: the start saves it.
    // Show introduction in Settings > General opens the same panel with the state as it is.
    @Test func showIntroductionOpensItAgainWithTheState() async throws {
        let s = try await SetupParts(
            live: FakePlugins(.live, installed: true, enabled: false),
            skills: FakePlugins(.skills, installed: true, enabled: true))
        defer { s.finish() }
        #expect(await s.seen.claim() == .first)
        await s.live.attach()
        await waitUntil { s.settings.store.settings.setupDone && s.setup.startHandled }
        #expect(!s.host.isOpen)
        // The Introduction row of General asks for the introduction.
        #expect(GeneralSection.rows.last == .introduction)
        s.settings.model.showIntroduction()
        let model = try await s.shown()
        #expect(model.mode == .again)
        #expect(model.control(.live) == .toggle(on: false))
        guard case .toggle = model.control(.skills) else {
            Issue.record("The installed skills have no switch.")
            return
        }
        #expect(model.control(.usage) == .toggle(on: false))
        model.done()
        #expect(!s.host.isOpen)
        #expect(s.live.livePlugins.writes == [])
        // A second request opens a new dialog.
        s.settings.model.showIntroduction()
        #expect(try await s.shown() !== model)
    }

    // Esc and a click on the backdrop do nothing: only Done closes the dialog. The dialog layer
    // has the focus while it shows.
    @Test func escAndAClickOutsideDoNothing() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        UITestApp.prepare()
        let window = KeyTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        let other = FocusView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        content.addSubview(other)
        s.host.view.frame = content.bounds
        content.addSubview(s.host.view)
        #expect(window.makeFirstResponder(other))
        await s.live.attach()
        let model = try await s.shown()
        #expect(window.firstResponder === s.host.view)
        let esc = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(esc)
        s.host.view.cancelOperation(nil)
        s.host.escape()
        s.host.backdropClick()
        #expect(s.host.isOpen)
        #expect(!model.isClosed)
        // Done closes it, and the focus goes back.
        model.done()
        #expect(!s.host.isOpen)
        #expect(window.firstResponder === other)
    }

    // A failed change shows its reason under its own row, not in the section of Settings, and
    // keeps the control, so the user can try again. The next press in the row clears the reason.
    @Test func anErrorShowsUnderItsOwnRow() async throws {
        let plugins = FakePlugins(.live)
        plugins.change { $0.failing = "install" }
        let skills = FakePlugins(.skills)
        skills.change { $0.failing = "install" }
        let s = try await SetupParts(live: plugins, skills: skills)
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        await model.press(.install, .live)
        #expect(SetupRow.allCases.map(model.notes) == [["boom"], [], []])
        #expect(model.control(.live) == .install)
        #expect(!model.needsReload)
        #expect(LiveSection(model: s.settings.model).content.error == nil)
        await model.press(.install, .skills)
        #expect(SetupRow.allCases.map(model.notes) == [["boom"], ["boom"], []])
        #expect(SkillsSection(model: s.settings.model).content.error == nil)
        plugins.change { $0.failing = nil }
        await model.press(.install, .live)
        #expect(SetupRow.allCases.map(model.notes) == [[], ["boom"], []])
        #expect(model.control(.live) == .toggle(on: true))
    }

    // Done works while an install runs. A failure that comes after it shows in the section of
    // Settings, because the dialog is gone.
    @Test(arguments: [SetupRow.live, .skills])
    func aFailureAfterDoneShowsInSettings(row: SetupRow) async throws {
        let plugins = FakePlugins(row == .live ? .live : .skills)
        plugins.change { $0.failing = "install" }
        let s = try await SetupParts(
            live: row == .live ? plugins : nil, skills: row == .skills ? plugins : nil)
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        plugins.hold(true)
        let install = Task { await model.press(.install, row) }
        #expect(await plugins.gate.waitUntilHolding())
        model.done()
        plugins.hold(false)
        await install.value
        let settings = s.settings.model
        let errors = [
            LiveSection(model: settings).content.error,
            SkillsSection(model: settings).content.error,
        ]
        #expect(errors == (row == .live ? ["boom", nil] : [nil, "boom"]))
    }

    // Why account usage gets no updates shows under its own row only, and goes with the problem.
    @Test(arguments: [AccountUsageProblem.notAllowed, .noLogin])
    func theProblemOfAccountUsageShowsUnderItsRow(problem: AccountUsageProblem) async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        s.usage.problem = problem
        #expect(SetupRow.allCases.map(model.notes) == [[], [], [problem.message]])
        s.usage.problem = nil
        #expect(SetupRow.allCases.map(model.notes) == [[], [], []])
    }

    // In the smallest window the rows no longer fit once a row has a line under it, so they
    // scroll to a new line. That holds with an error higher up, and for a line that is there when
    // the panel opens.
    @Test func aNewLineScrollsIntoViewInTheSmallestWindow() async throws {
        let plugins = FakePlugins(.live)
        plugins.change { $0.failing = "install" }
        let s = try await SetupParts(live: plugins)
        defer { s.finish() }
        let window = s.showInSmallestWindow()
        defer { window.close() }
        await s.live.attach()
        let model = try await s.shown()
        await model.press(.install, .live)
        await waitUntil { s.hiddenBelow() > 8 }
        #expect(s.hiddenAbove() == 0)
        s.usage.problem = .notAllowed
        await waitUntil { s.hiddenAbove() > 0 && s.hiddenBelow() <= 8 }
        model.done()
        s.settings.model.showIntroduction()
        #expect(try await s.shown() !== model)
        await waitUntil { s.hiddenAbove() > 0 && s.hiddenBelow() <= 8 }
    }

    // A status that Bifrost can't read shows its problem with Try again, which reads it again.
    @Test func aStateThatBifrostCannotReadGivesTryAgain() async throws {
        let plugins = FakePlugins(.live)
        plugins.change { $0.listFails = true }
        let s = try await SetupParts(live: plugins)
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        #expect(model.control(.live) == .retry)
        #expect(model.notes(.live).first?.contains("the list failed") == true)
        #expect(model.control(.skills) == .install)
        plugins.change { $0.listFails = false }
        await model.press(.retry, .live)
        #expect(model.control(.live) == .install)
        #expect(model.notes(.live) == [])
    }

    // A Claude Code that is too old for Live details gives the note under that row only.
    @Test func theVersionNoteShowsUnderLiveDetails() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        s.live.liveVersion = "2.1.281"
        await s.live.attach()
        let model = try await s.shown()
        #expect(SetupRow.allCases.map(model.notes) == [[LiveTexts.liveVersionNote], [], []])
    }

    // At the first start, a dialog that shows keeps the Setup dialog back until it closes.
    @Test func theFirstStartDialogWaitsForAnotherDialog() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        let confirm = ConfirmText(title: "Stop session", body: "b", confirm: "Stop")
        let host = s.host
        let asked = Task { await host.confirm(confirm, openFolder: nil, onBusy: {}) }
        await waitUntil { host.isOpen }
        await s.live.attach()
        // The Setup dialog is due and saw the other dialog.
        await waitUntil { s.setup.waitsForDialog }
        guard case .confirm(let other) = host.dialog else {
            Issue.record("The confirmation does not show.")
            return
        }
        other.cancel()
        #expect(await asked.value == false)
        #expect(try await s.shown().mode == .first)
        #expect(!s.setup.waitsForDialog)
    }

    // While a plugin changes, its row shows the progress and the other plugin waits. Account
    // usage and Done stay on, and the change goes on after Done. The second click of a double
    // click on Install finds the switch and does not turn the plugin off.
    @Test func onePluginChangeRunsAtATimeAndGoesOnAfterDone() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        let plugins = s.live.livePlugins
        plugins.hold(true)
        let first = Task { await model.press(.install, .live) }
        #expect(await plugins.gate.waitUntilHolding())
        #expect(model.control(.live) == .progress)
        #expect(model.control(.skills) == .install)
        #expect(model.isOff(.live) && model.isOff(.skills) && !model.isOff(.usage))
        await model.press(.install, .skills)
        #expect(s.live.skillsPlugins.writes == [])
        await model.press(.toggle(on: false), .usage)
        #expect(s.settings.store.settings.accountUsage)
        plugins.hold(false)
        await first.value
        let writes = plugins.writes
        await model.press(.install, .live)
        #expect(plugins.writes == writes)
        #expect(model.control(.live) == .toggle(on: true))

        let skills = s.live.skillsPlugins
        skills.hold(true)
        let second = Task { await model.press(.install, .skills) }
        #expect(await skills.gate.waitUntilHolding())
        #expect(model.isOff(.live))
        model.done()
        #expect(!s.host.isOpen)
        skills.hold(false)
        await second.value
        #expect(s.live.model.skillsStatus?.plugin == .enabled)
    }

    // A dialog that opens before the first reads shows the progress of the two plugins.
    @Test func thePluginsWaitForTheFirstRead() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        s.settings.model.showIntroduction()
        let model = try await s.shown()
        #expect(
            SetupRow.allCases.map(model.control) == [.progress, .progress, .toggle(on: false)])
        await model.press(.install, .live)
        #expect(s.live.livePlugins.writes == [])
        await s.live.attach()
        #expect(SetupRow.allCases.map(model.control) == [.install, .install, .toggle(on: false)])
    }

    // With no claude there is no control: both plugin rows say so with Try again, account usage
    // stays usable, and Done closes the dialog.
    @Test func withNoClaudeThePluginRowsSayClaudeNotFound() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        s.live.model.attach(nil)
        let model = try await s.shown()
        #expect(model.mode == .first)
        for row in [SetupRow.live, .skills] {
            #expect(model.control(row) == .retry)
            #expect(model.notes(row).first == "claude was not found.")
        }
        #expect(!model.isOff(.usage))
        model.done()
        await model.saving?.value
        #expect(s.settings.store.settings.setupDone)
    }

    // Try again looks for claude: the control turns while it looks, and with none both rows say
    // that Bifrost looked. Once claude is there, either row finds it for both, and Install works
    // with no restart.
    @Test(arguments: [SetupRow.live, .skills])
    func tryAgainFindsAClaudeInstalledMeanwhile(row: SetupRow) async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        let gate = TestGate()
        let claude = FoundClaude()
        s.live.model.attach(nil) {
            await gate.pass()
            return claude.sources
        }
        let model = try await s.shown()
        for found in [false, true] {
            if found { claude.sources = s.live.sources }
            let press = Task { await model.press(.retry, row) }
            #expect(await gate.waitUntilHolding())
            #expect(model.control(row) == .progress)
            #expect(model.isOff(.live) && model.isOff(.skills) && !model.isOff(.usage))
            gate.open()
            await press.value
            for each in [SetupRow.live, .skills] {
                #expect(model.control(each) == (found ? .install : .retry))
                #expect(!model.isOff(each))
                if found {
                    #expect(model.notes(each) == [])
                } else {
                    #expect(
                        model.notes(each).first
                            == "Bifrost looked again, but claude still wasn't found.")
                }
            }
        }
        #expect(s.live.versionChecks == 1)
        await model.press(.install, .live)
        #expect(model.control(.live) == .toggle(on: true))
    }

    // Done and a quit during the search: the late answer changes nothing.
    @Test func aStopDuringTheSearchChangesNothing() async throws {
        let s = try await SetupParts()
        defer { s.finish() }
        let gate = TestGate()
        s.live.model.attach(nil) { [live = s.live] in
            await gate.pass()
            return live.sources
        }
        let model = try await s.shown()
        let press = Task { await model.press(.retry, .live) }
        #expect(await gate.waitUntilHolding())
        s.live.model.stop()
        gate.open()
        await press.value
        #expect(s.live.model.status?.error == "claude was not found.")
        #expect(s.live.versionChecks == 0)
    }

    // The box fits the smallest window with everything closed, at the height that the dialog
    // layer centres it by. An error makes it taller by its own line only.
    @Test func theBoxFitsTheSmallestWindow() async throws {
        let plugins = FakePlugins(.live)
        plugins.change { $0.failing = "install" }
        let s = try await SetupParts(live: plugins)
        defer { s.finish() }
        await s.live.attach()
        let model = try await s.shown()
        let resting = s.boxHeight()
        #expect(abs(resting - SetupDialogView.restingHeight) <= 8, "\(resting)")
        let smallest = SetupParts.smallestWindow
        #expect(resting <= smallest.height - 32)
        #expect(SetupDialogView.width <= smallest.width - SideBarView.width - 32)
        // The reload note shows beside Done and moves nothing.
        await model.press(.install, .skills)
        #expect(model.needsReload)
        #expect(s.boxHeight() == resting)
        await model.press(.install, .live)
        #expect(s.boxHeight() > resting)
    }
}

// The live parts, the Settings parts on their live model, a dialog layer, and the Setup dialog,
// which shows its dialogs in that layer. The Settings model gets the state of the layer, as the
// shell links it.
@MainActor
private final class SetupParts {
    let live: LiveParts
    let settings: SettingsParts
    let host = DialogHost(look: PanelLook(), clock: ManualClock())
    let setup: SetupDialog
    let usage = UsageState()
    let seen: SetupSeen

    // The content of the smallest window of the app.
    static let smallestWindow = NSWindow.contentRect(
        forFrameRect: NSRect(
            x: 0, y: 0, width: WindowPlacement.minWidth, height: WindowPlacement.minHeight),
        styleMask: [.titled, .closable, .miniaturizable, .resizable])

    // seen: the note that the panel has shown, for two starts of one Bifrost. Without it, each
    // start has its own.
    init(
        live plugins: FakePlugins? = nil, skills: FakePlugins? = nil, atStart: Bool = true,
        seen: SetupSeen? = nil
    ) async throws {
        live = try LiveParts(live: plugins, skills: skills)
        settings = try await SettingsParts(live: live.model)
        let host = host
        let usage = usage
        settings.model.links.dialogShows = { host.isOpen }
        settings.model.links.accountUsageProblem = { usage.problem }
        self.seen = seen ?? SetupSeen(folder: settings.folder.url)
        setup = SetupDialog(settings: settings.model, atStart: atStart, seen: self.seen) {
            host.setup($0)
        }
    }

    // The model of the Setup dialog, after it shows.
    func shown(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SetupDialogModel
    {
        await waitUntil(sourceLocation: sourceLocation) {
            if case .setup = self.host.dialog { return true }
            return false
        }
        guard case .setup(let model) = host.dialog else { throw SetupPartsError.noDialog }
        return model
    }

    // The height of the box as the dialog layer draws it, in a canvas with room for all of it.
    func boxHeight() -> CGFloat {
        guard case .setup(let model) = host.dialog else { return 0 }
        UITestApp.prepare()
        let style = PanelStyle(look: PanelLook())
        let view = SetupDialogView(model: model, style: style)
            .font(style.font(13))
            .frame(width: style.points(SetupDialogView.width - 32))
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 2000)
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize.height + style.points(32)
    }

    // The dialog layer in an off-screen window, as large as the canvas of the smallest window.
    func showInSmallestWindow() -> NSWindow {
        UITestApp.prepare()
        let canvas = NSRect(
            x: 0, y: 0, width: Self.smallestWindow.width - SideBarView.width,
            height: Self.smallestWindow.height)
        let window = SnapshotWindow(
            contentRect: canvas, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host.view
        return window
    }

    // The height of the rows that is scrolled out of sight above, and below. Both are 0
    // before the rows draw.
    func hiddenAbove() -> CGFloat { scroll?.documentVisibleRect.minY ?? 0 }

    func hiddenBelow() -> CGFloat {
        guard let scroll, let rows = scroll.documentView else { return 0 }
        return rows.frame.height - scroll.documentVisibleRect.maxY
    }

    private var scroll: NSScrollView? {
        host.view.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first
        }
        return find(host.view)
    }

    func finish() {
        live.finish()
    }

    enum SetupPartsError: Error {
        case noDialog
    }
}

// The claude that a search finds, or nil while there's none.
@MainActor
private final class FoundClaude {
    var sources: LiveModel.Sources?
}

// Why account usage gets no updates, as the shell's link tells.
@MainActor
@Observable
private final class UsageState {
    var problem: AccountUsageProblem?
}

// A view outside the dialog layer that can take the focus.
private final class FocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
