import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLive

// The texts and the rules of Live details in Settings and of the Setup dialog
// (docs/behaviour/live.md, "Live details in Settings"): the notice, the state line, the buttons,
// the notes, the version lines, the warning and the open of the Setup dialog.

// A status of a plugin that is on, listens and has the files of the app. Each test changes the
// values that it needs.
private func status(
    plugin: LivePluginState = .enabled, modCurrent: Bool = true, listening: Bool = true,
    liveSessions: Int = 0, claudeVersion: String? = "2.1.300", versionOk: Bool = true,
    error: String? = nil
) -> LiveStatus {
    LiveStatus(
        plugin: plugin, modCurrent: modCurrent, listening: listening, liveSessions: liveSessions,
        claudeVersion: claudeVersion, versionOk: versionOk, error: error)
}

private let good = ClaudeVersionCheck(version: "2.1.300", ok: true, minimum: "2.1.299")
private let tooOld = ClaudeVersionCheck(version: "2.1.200", ok: false, minimum: "2.1.299")
private let missing = ClaudeVersionCheck(
    version: nil, ok: false, minimum: "2.1.299", missing: true)
private let notRead = ClaudeVersionCheck(version: nil, ok: false, minimum: "2.1.299")

private let copyStep = "Copy the Live details plugin files to the folder ~/.bifrost/mod."
private let pluginStep =
    #"Add that folder as the plugin marketplace "bifrost-local", then install the plugin "#
    + #""bifrost-live" for your user with claude plugin."#

@Suite("the Live details notice and rules")
struct LiveNoticeTests {
    @Test func theTextsAreTheTextsOfTheElectronApp() {
        expectEqual(
            LiveTexts.reloadNote,
            "Sessions that run now get the change after /reload-plugins or a restart.")
        expectEqual(
            LiveTexts.withoutLive,
            "Without Live details, alerts come a little later and there is no model, context or "
                + "cost. Can be turned on later in Settings > Sessions.")
        expectEqual(
            LiveTexts.removeConfirm,
            ConfirmText(
                title: "Remove Live details",
                body: "Bifrost turns off Live details, and removes the plugin and the folder "
                    + "~/.bifrost/mod.",
                confirm: "Remove"))
        expectEqual(LiveTexts.installLead, "Install makes these changes:")
    }

    @Test func theButtonLabelsAreTheLabelsOfTheElectronApp() {
        let labels = LiveActionID.allCases.map(\.label)
        expectEqual(labels, ["Install", "Turn on", "Turn off", "Remove", "Try again"])
        expectEqual(
            LiveActionID.allCases.map(\.rawValue),
            [
                "install", "enable", "disable", "remove", "retry",
            ])
        expectEqual(LiveActionID.remove.action, .uninstall)
        expectEqual(LiveActionID.install.action, .install)
        #expect(LiveActionID.retry.action == nil)
    }

    @Test func theNoticeGivesLoadingNotInstalledOffAndOn() {
        expectEqual(LiveNotice.of(nil), .loading)
        expectEqual(LiveNotice.of(status(plugin: .notInstalled)), .notInstalled)
        expectEqual(LiveNotice.of(status(plugin: .disabled, listening: false)), .off)
        expectEqual(LiveNotice.of(status(liveSessions: 2)), .on(sessions: 2))
    }

    // Only the notice on counts as on: a notice that loads, is off or has a problem does not.
    @Test func onlyTheNoticeOnIsOn() {
        #expect(LiveNotice.on(sessions: 0).isOn)
        let others: [LiveNotice] = [.loading, .notInstalled, .off, .problem("x")]
        #expect(others.allSatisfy { !$0.isOn })
    }

    @Test func theNoticeGivesAProblemForUnknownNoListenerAndOtherFiles() {
        let failed = status(plugin: .unknown, error: "claude plugin list failed: x")
        expectEqual(LiveNotice.of(failed), .problem("claude plugin list failed: x"))
        expectEqual(
            LiveNotice.of(status(plugin: .unknown)),
            .problem("Bifrost couldn't check Live details."))
        let other = "Another program listens on /h/.bifrost/live.sock."
        expectEqual(LiveNotice.of(status(listening: false, error: other)), .problem(other))
        expectEqual(
            LiveNotice.of(status(listening: false)),
            .problem(
                "Live details is on, but Bifrost isn't receiving it. Try Turn off, then Turn "
                    + "on."))
        // Claude Code says so itself, and then no line ever comes.
        expectEqual(LiveNotice.of(status(error: "x")), .problem("x"))
        // The text of the files comes first, also when the status has an error.
        expectEqual(
            LiveNotice.of(status(modCurrent: false, error: "x")),
            .problem(
                "Live details uses files that don't match this Bifrost. Restart Bifrost, or "
                    + "remove it and install it again."))
    }

    // An older Claude Code refuses the mod of the app, so that one is a problem. The mod of an
    // earlier Bifrost still works there, so it's on, with the note about the version. Neither one
    // is told to remove Live details, as an older Claude Code can't install it again.
    @Test func anOldClaudeCodeGivesItsOwnTextOnce() {
        let refused = status(claudeVersion: "2.1.328", versionOk: false)
        expectEqual(LiveNotice.of(refused), .problem(LiveTexts.liveVersionNote))
        #expect(LiveRules.liveVersionNote(refused) == nil)
        expectEqual(LiveRules.actions(refused), [.disable, .remove])
        let earlier = status(
            modCurrent: false, liveSessions: 2, claudeVersion: "2.1.328", versionOk: false)
        expectEqual(LiveNotice.of(earlier), .on(sessions: 2))
        expectEqual(LiveRules.liveVersionNote(earlier), LiveTexts.liveVersionNote)
        expectEqual(LiveRules.actions(earlier), [.disable, .remove])
        // With no version, the version notice says why, and nobody removes a mod that works.
        let notRead = status(modCurrent: false, claudeVersion: nil, versionOk: false)
        expectEqual(LiveNotice.of(notRead), .on(sessions: 0))
        for each in [refused, earlier] {
            #expect(LiveRules.hasWarning(each, good, versionFailed: false))
        }
    }

    @Test func anUnknownStatusGivesItsReasonAndTryAgain() {
        let failed = LiveRules.unknownStatus("Bifrost cannot read the status.")
        expectEqual(LiveNotice.of(failed), .problem("Bifrost cannot read the status."))
        expectEqual(LiveRules.actions(failed), [.retry])
        #expect(LiveRules.liveVersionNote(failed) == nil)
        #expect(!failed.listening && !failed.modCurrent && !failed.versionOk)
        #expect(failed.claudeVersion == nil && failed.liveSessions == 0)
    }

    @Test func theStepsAreTheCopyAndThePlugin() {
        expectEqual(LiveRules.steps, [copyStep, pluginStep])
    }

    @Test func theVersionNoticeGivesTheThreeWarnings() {
        expectEqual(ClaudeVersionCheck.appMinimum, "2.1.299")
        // Settings says it before a job that needs its version doesn't start.
        #expect(ClaudeVersionCheck.appMinimum >= ClaudeVersionCheck.mentionsMinimum)
        expectEqual(
            LiveRules.versionNotice(tooOld),
            "Claude Code 2.1.200 is older than 2.1.299, which Bifrost needs. "
                + "Update Claude Code.")
        expectEqual(
            LiveRules.versionNotice(missing),
            "Bifrost can't find Claude Code. Check that the claude command works in a "
                + "terminal.")
        // It's there, so the notice doesn't say that Bifrost can't find it.
        expectEqual(
            LiveRules.versionNotice(notRead),
            "Bifrost couldn't read the version of Claude Code.")
        #expect(LiveRules.versionNotice(good) == nil)
        // The version is not read yet.
        #expect(LiveRules.versionNotice(nil) == nil)
    }

    @Test func aFailedVersionCheckGivesItsOwnNoticeAndAWarning() {
        expectEqual(LiveTexts.versionCheckFailed, "Bifrost couldn't check the Claude Code version.")
        expectEqual(LiveRules.claudeVersionNotice(nil, failed: true), LiveTexts.versionCheckFailed)
        #expect(LiveRules.claudeVersionNotice(nil, failed: false) == nil)
        #expect(LiveRules.claudeVersionNotice(good, failed: false) == nil)
        expectEqual(
            LiveRules.claudeVersionNotice(tooOld, failed: false), LiveRules.versionNotice(tooOld))
        #expect(LiveRules.hasWarning(status(), nil, versionFailed: true))
        #expect(!LiveRules.hasWarning(status(), nil, versionFailed: false))
    }

    @Test func theClaudeLineGivesTheVersionACheckLineOrNothing() {
        expectEqual(LiveRules.claudeVersionLine(good, failed: false), "Claude Code 2.1.300")
        expectEqual(LiveRules.claudeVersionLine(nil, failed: false), "Checking Claude Code...")
        // A failed check does not say "Checking" for ever: the notice gives the reason.
        #expect(LiveRules.claudeVersionLine(nil, failed: true) == nil)
        // With no version, the version notice says why.
        #expect(LiveRules.claudeVersionLine(missing, failed: false) == nil)
        #expect(LiveRules.claudeVersionLine(notRead, failed: false) == nil)
    }

    @Test func theLiveVersionNoteShowsForAClaudeCodeThatIsTooOld() {
        expectEqual(LiveTexts.liveVersionNote, "Live details needs Claude Code 2.1.329 or later.")
        let old = status(plugin: .disabled, claudeVersion: "2.1.285", versionOk: false)
        expectEqual(LiveRules.liveVersionNote(old), LiveTexts.liveVersionNote)
        #expect(LiveRules.liveVersionNote(status(claudeVersion: "2.1.329")) == nil)
        // With no version, the version notice already says why.
        #expect(LiveRules.liveVersionNote(status(claudeVersion: nil, versionOk: false)) == nil)
        #expect(LiveRules.liveVersionNote(nil) == nil)
    }

    @Test func theWarningIsOnForAProblemAVersionNoticeOrAnOldVersion() {
        func warns(_ status: LiveStatus?, _ version: ClaudeVersionCheck?) -> Bool {
            LiveRules.hasWarning(status, version, versionFailed: false)
        }
        #expect(!warns(nil, nil))
        #expect(!warns(nil, good))
        #expect(!warns(status(), good))
        #expect(!warns(status(plugin: .notInstalled), good))
        #expect(!warns(status(plugin: .disabled), good))
        #expect(warns(status(plugin: .unknown), good))
        #expect(warns(status(listening: false), good))
        #expect(warns(status(modCurrent: false), good))
        #expect(warns(nil, tooOld))
        #expect(warns(nil, missing))
        #expect(warns(nil, notRead))
        // A version that is too old for Live details warns only while the plugin is installed:
        // with no plugin, Live details off is the choice of the user.
        #expect(warns(status(plugin: .enabled, claudeVersion: "2.1.285", versionOk: false), good))
        #expect(
            warns(
                status(
                    plugin: .disabled, listening: false, claudeVersion: "2.1.285",
                    versionOk: false), good))
        #expect(
            !warns(status(plugin: .notInstalled, claudeVersion: "2.1.285", versionOk: false), good))
    }

    @Test func theStateLineOfEachNotice() {
        expectEqual(LiveNotice.loading.stateLine, "Checking Live details...")
        expectEqual(LiveNotice.notInstalled.stateLine, "Not installed.")
        expectEqual(LiveNotice.off.stateLine, "Off.")
        expectEqual(
            LiveNotice.on(sessions: 0).stateLine, "On. 0 sessions are sending live details.")
        expectEqual(LiveNotice.on(sessions: 1).stateLine, "On. 1 session is sending live details.")
        expectEqual(
            LiveNotice.on(sessions: 3).stateLine, "On. 3 sessions are sending live details.")
        expectEqual(LiveNotice.problem("m").stateLine, "m")
    }

    @Test func theButtonsOfEachState() {
        expectEqual(LiveRules.actions(nil), [])
        expectEqual(LiveRules.actions(status(plugin: .notInstalled)), [.install])
        let off = status(plugin: .disabled, listening: false)
        expectEqual(LiveRules.actions(off), [.enable, .remove])
        expectEqual(LiveRules.actions(status()), [.disable, .remove])
        expectEqual(LiveRules.actions(status(plugin: .unknown)), [.retry])
        expectEqual(LiveRules.actions(status(listening: false)), [.disable, .enable, .remove])
        expectEqual(LiveRules.actions(status(modCurrent: false)), [.disable, .enable, .remove])
    }

    @Test func theSetupShowsOnlyBeforeTheChoiceForNotInstalledAndUnknown() {
        #expect(LiveRules.shouldShowSetup(setupDone: false, status(plugin: .notInstalled)))
        #expect(LiveRules.shouldShowSetup(setupDone: false, status(plugin: .unknown)))
        #expect(!LiveRules.shouldShowSetup(setupDone: false, status(plugin: .enabled)))
        #expect(!LiveRules.shouldShowSetup(setupDone: false, status(plugin: .disabled)))
        #expect(!LiveRules.shouldShowSetup(setupDone: false, nil))
        #expect(!LiveRules.shouldShowSetup(setupDone: true, status(plugin: .notInstalled)))
        #expect(!LiveRules.shouldShowSetup(setupDone: true, status(plugin: .unknown)))
    }

    @Test func anInstalledPluginIsAChoice() {
        #expect(LiveRules.setupChosen(status(plugin: .enabled)))
        #expect(LiveRules.setupChosen(status(plugin: .disabled)))
        #expect(!LiveRules.setupChosen(status(plugin: .notInstalled)))
        #expect(!LiveRules.setupChosen(status(plugin: .unknown)))
        #expect(!LiveRules.setupChosen(nil))
    }
}
