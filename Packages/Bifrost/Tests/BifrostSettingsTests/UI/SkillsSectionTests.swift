import AppKit
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostLive
@testable import BifrostSettings

// Skills in Settings (docs/behaviour/skills.md, "Skills in Settings"): the state line and the
// buttons, the steps before Install, Remove with its confirm, the reload note after a change, the
// skills of the app with their group labels and the hint (also with no claude), the one status
// read for each open of Settings, the buttons that are off while Live details is busy, and the
// words of the search. The controls are the real controls in a test home, with plugin commands
// that run no program (LiveParts).

// The skills of the bundled skills folder of the repo, by name.
private let bundledSkills = [
    "bifrost-daily-update", "bifrost-fix-ci", "bifrost-grill", "bifrost-hand-over",
    "bifrost-humanise", "bifrost-release-notes", "bifrost-resolve-comments",
    "bifrost-resolve-conflicts", "bifrost-review",
]

@MainActor
@Suite("Skills in Settings", .serialized, .testTimeLimit, .tags(.window))
struct SkillsSectionTests {
    @Test func beforeTheControlsTheSectionChecks() async throws {
        let p = try await SettingsParts()
        let section = SkillsSection(model: p.model)
        expectEqual(section.content.stateLine, "Checking the skills...")
        expectEqual(section.content.buttons, [])
        expectEqual(section.skills, [])
        #expect(section.groupHint == nil)
    }

    // The skills of the app show with their group labels and the hint, also while the plugin is
    // not installed.
    @Test func theSkillsShowWithTheirGroupLabelsAndTheHint() async throws {
        let l = try LiveParts()
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        let section = SkillsSection(model: p.model)
        expectEqual(section.content.stateLine, "Not installed.")
        expectEqual(section.content.without, SkillsNotice.withoutSkills)
        expectEqual(section.content.buttons, [.install])
        expectEqual(section.skills.map(\.name), bundledSkills)
        expectEqual(section.groupHint, SkillsNotice.groupHint)
        // Both groups are in the list of the app, each with its label.
        let groups = Set(section.skills.map(\.group))
        expectEqual(groups, [.listed, .calledByName])
        #expect(section.skills.allSatisfy { !$0.description.isEmpty })
    }

    // With no claude there is no control, but the section still lists the skills of the bundled
    // folder under "claude was not found.". A folder that Bifrost can't read adds its text.
    @Test func withNoClaudeTheSectionListsTheBundledSkills() async throws {
        let p = try await SettingsParts()
        let folder = try Repo.root().appending(path: "App/Bifrost/Resources/bifrost-skills")
        p.model.live.attach(nil, skillsFolder: folder)
        let section = SkillsSection(model: p.model)
        expectEqual(section.content.stateLine, "claude was not found.")
        await p.model.live.firstReads?.value
        expectEqual(section.content.stateLine, "claude was not found.")
        expectEqual(section.content.buttons, [.retry])
        expectEqual(section.skills.map(\.name), bundledSkills)
        expectEqual(section.groupHint, SkillsNotice.groupHint)
        let other = try await SettingsParts()
        other.model.live.attach(
            nil, skillsFolder: URL(fileURLWithPath: "/nonexistent-bifrost-test/bifrost-skills"))
        await other.model.live.firstReads?.value
        let line = SkillsSection(model: other.model).content.stateLine
        #expect(line.hasPrefix("claude was not found. Bifrost couldn't read its skills. "))
        expectEqual(SkillsSection(model: other.model).skills, [])
    }

    // The view draws the list of the skills when the status has them.
    @Test func theViewDrawsTheListOfTheSkills() async throws {
        let l = try LiveParts()
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        let section = SkillsSection(model: p.model)
        let checking = fittingHeight(section)
        await l.attach()
        #expect(fittingHeight(section) > checking + 100)
    }

    // Install shows the steps first, then installs, and the reload note shows after the change.
    @Test func installShowsTheStepsThenTheReloadNote() async throws {
        let l = try LiveParts()
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        let section = SkillsSection(model: p.model)
        await section.press(.install).value
        expectEqual(section.content.steps, SkillsNotice.steps)
        expectEqual(section.content.buttons, [])
        section.cancelInstall()
        #expect(section.content.steps == nil)
        await section.press(.install).value
        await section.install().value
        expectEqual(l.skillsPlugins.writes.first?.hasPrefix("marketplace add "), true)
        #expect(l.skillsPlugins.writes.contains("install bifrost@bifrost-skills"))
        expectEqual(section.content.stateLine, "On.")
        expectEqual(section.content.notes, [LiveTexts.reloadNote])
        expectEqual(section.content.buttons, [.disable, .remove])
    }

    @Test func removeAsksFirstWithTheRemoveText() async throws {
        let l = try LiveParts(skills: FakePlugins(.skills, installed: true, enabled: false))
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        let section = SkillsSection(model: p.model)
        expectEqual(section.content.buttons, [.enable, .remove])
        #expect(PluginBlock.isOff(p.model, .skills, .remove))
        let asked = Asked()
        p.model.links.confirm = { text in
            asked.texts.append(text)
            return asked.answer
        }
        await section.press(.remove).value
        expectEqual(asked.texts, [SkillsNotice.removeConfirm])
        expectEqual(l.skillsPlugins.writes, [])
        asked.answer = true
        await section.press(.remove).value
        expectEqual(l.skillsPlugins.writes, ["uninstall bifrost@bifrost-skills"])
        expectEqual(section.content.stateLine, "Not installed.")
    }

    // One plugin change runs at a time, so the buttons of both sections are off while either one
    // is busy.
    @Test(arguments: [LiveModel.Part.live, .skills])
    func theButtonsAreOffWhileEitherSectionIsBusy(part: LiveModel.Part) async throws {
        let live = FakePlugins(.live, installed: true, enabled: false)
        let skills = FakePlugins(.skills, installed: true, enabled: false)
        let l = try LiveParts(live: live, skills: skills)
        let busy = part == .live ? live : skills
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        busy.hold(true)
        defer { busy.hold(false) }
        let enable = PluginBlock.press(p.model, part, .enable)
        #expect(await busy.gate.waitUntilHolding(1))
        for other in LiveModel.Part.allCases {
            #expect(PluginBlock.isOff(p.model, other, .enable))
        }
        busy.hold(false)
        await enable.value
        for other in LiveModel.Part.allCases {
            #expect(!PluginBlock.isOff(p.model, other, .enable))
        }
    }

    @Test func theSkillsStatusReadsOncePerOpenOfSettings() async throws {
        let l = try LiveParts()
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        expectEqual(l.skillsPlugins.lists, 1)
        await l.model.readOnce(.skills)?.value
        expectEqual(l.skillsPlugins.lists, 2)
        #expect(l.model.readOnce(.skills) == nil)
        p.model.windowClosed()
        p.model.windowOpened()
        await l.model.readOnce(.skills)?.value
        expectEqual(l.skillsPlugins.lists, 3)
        // The read of Skills does not read Live details.
        expectEqual(l.livePlugins.lists, 1)
    }

    @Test func theSearchFindsTheSkillsByTheNameOfASkill() async throws {
        let l = try LiveParts()
        defer { l.finish() }
        let p = try await SettingsParts(live: l.model)
        await l.attach()
        expectEqual(
            l.model.words(.skills),
            ["Skills", "plugin", "Not installed.", "Install"] + bundledSkills)
        p.model.navigator.search("hand-over")
        expectEqual(p.model.navigator.results?.first?.target?.row, .skills)
        p.model.navigator.search("skills")
        expectEqual(p.model.navigator.results?.first?.target?.row, .skills)
    }
}
