import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostLive

// The texts and the rules of Skills in Settings and of the skills row of the Setup dialog
// (docs/behaviour/skills.md, "Skills in Settings").

// A status of a skills plugin that is on and reads the folder of the app.
private func status(
    plugin: LivePluginState = .enabled, folderCurrent: Bool = true, error: String? = nil
) -> SkillsStatus {
    SkillsStatus(plugin: plugin, folderCurrent: folderCurrent, skills: [], error: error)
}

@Suite("the skills notice and rules")
struct SkillsNoticeTests {
    @Test func theTextsAreTheTextsOfTheElectronApp() {
        expectEqual(
            SkillsNotice.steps,
            [
                "Copy the skills plugin files to the folder ~/.bifrost/skills.",
                #"Add that folder as the plugin marketplace "bifrost-skills", then install the "#
                    + #"plugin "bifrost" for your user with claude plugin."#,
            ])
        expectEqual(
            SkillsNotice.withoutSkills,
            "You can install the skills later in Settings > Sessions. The Hand over button "
                + "works without them.")
        expectEqual(
            SkillsNotice.removeConfirm,
            ConfirmText(
                title: "Remove skills",
                body: #"Bifrost turns off its skills, removes the plugin "bifrost" and the "#
                    + #"marketplace "bifrost-skills", and deletes the folder "#
                    + "~/.bifrost/skills.",
                confirm: "Remove"))
        expectEqual(SkillsNotice.groupLabel(.calledByName), "Called by name")
        expectEqual(SkillsNotice.groupLabel(.listed), "Listed")
        expectEqual(
            SkillsNotice.groupHint,
            "The agent can start listed skills itself. Skills called by name use no context until "
                + "you type the name.")
    }

    @Test func eachKindHasItsExactLine() {
        expectEqual(SkillsNotice.of(nil), .loading)
        expectEqual(SkillsNotice.loading.stateLine, "Checking the skills...")
        expectEqual(SkillsNotice.of(status(plugin: .notInstalled)), .notInstalled)
        expectEqual(SkillsNotice.notInstalled.stateLine, "Not installed.")
        expectEqual(SkillsNotice.of(status(plugin: .disabled)), .off)
        expectEqual(SkillsNotice.off.stateLine, "Off.")
        expectEqual(SkillsNotice.of(status()), .on)
        expectEqual(SkillsNotice.on.stateLine, "On.")
    }

    @Test func anUnknownStateIsAProblemWithTheErrorOrADefault() {
        expectEqual(
            SkillsNotice.of(status(plugin: .unknown, error: "claude failed")),
            .problem("claude failed"))
        expectEqual(
            SkillsNotice.of(status(plugin: .unknown)),
            .problem("Bifrost couldn't check the skills."))
        expectEqual(SkillsNotice.problem("x").stateLine, "x")
    }

    @Test func filesThatDoNotMatchAreAProblem() {
        expectEqual(
            SkillsNotice.of(status(folderCurrent: false)),
            .problem(
                "The skills use files that don't match this Bifrost. Turn them off, then on "
                    + "again."))
    }

    // A problem text of the control, for example a marketplace of another program, comes before
    // the text of the files.
    @Test func aForeignMarketplaceShowsItsTextNotTheFilesText() {
        let error = "A marketplace with the name bifrost-skills already exists at /other."
        expectEqual(SkillsNotice.of(status(folderCurrent: false, error: error)), .problem(error))
    }

    @Test func theButtonsFollowTheTableOfLiveDetails() {
        expectEqual(SkillsNotice.actions(nil), [])
        expectEqual(SkillsNotice.actions(status(plugin: .unknown)), [.retry])
        expectEqual(SkillsNotice.actions(status(plugin: .notInstalled)), [.install])
        expectEqual(SkillsNotice.actions(status(plugin: .disabled)), [.enable, .remove])
        expectEqual(SkillsNotice.actions(status()), [.disable, .remove])
        expectEqual(
            SkillsNotice.actions(status(folderCurrent: false)), [.disable, .enable, .remove])
    }
}
