import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

// The model of Settings: the saves of the rows, the drafts and the close, which waits for them
// (docs/behaviour/settings.md, "Saving"). Each test uses a real settings store in a temporary
// folder. A WriteGate holds a write, so a test can see what waits for it.
@MainActor
@Suite("the Settings model", .serialized, .testTimeLimit)
struct SettingsModelTests {
    // The close adds a typed command one time. The field is empty before the save ends, so a second
    // close adds nothing.
    @Test func aSecondCloseAfterTheEndDoesNotAddTheCommandAgain() async throws {
        let p = try await SettingsParts()
        p.model.editDraft(1, row: newSlashRow, text: " /review ", save: slashDraft(p.model))
        await p.model.saveAndClose()
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context", "/review"])
        #expect(p.model.draftText(1).isEmpty)
        #expect(!p.isOpen)
        p.model.open()
        await p.model.saveAndClose()
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context", "/review"])
        #expect(!p.isOpen)
    }

    // A save that waits for its write keeps Settings open, and it closes when the write ends.
    @Test func aSuspendedStoreSaveKeepsSettingsOpenUntilItEnds() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let p = try await SettingsParts(steps: gate.steps)
        let flash = p.model.save(.general(.rowFlash)) { $0.rowFlash = false }
        try #require(await gate.waitUntilWriting())
        // The close runs at once to its wait.
        let save = Task.immediate { await p.model.saveAndClose() }
        #expect(p.model.isSaving)
        #expect(p.isOpen)
        gate.open()
        #expect(await flash.value)
        _ = await save.value
        #expect(!p.model.isSaving)
        #expect(!p.isOpen)
        #expect(!p.store.settings.rowFlash)
    }

    // A refused draft keeps Settings open with its reason on its row. A new text clears the
    // reason, and an empty field lets Settings close.
    @Test func aRefusedDraftKeepsSettingsOpen() async throws {
        let p = try await SettingsParts()
        p.model.editDraft(1, row: newSlashRow, text: "/compact", save: slashDraft(p.model))
        await p.model.saveAndClose()
        #expect(p.isOpen)
        expectEqual(p.model.error(of: newSlashRow), SettingsRefusal.slashCopy.message)
        expectEqual(p.model.draftText(1), "/compact")
        // Another refused text gives its own reason.
        let long = "/" + String(repeating: "a", count: 300)
        p.model.editDraft(1, row: newSlashRow, text: long, save: slashDraft(p.model))
        #expect(p.model.error(of: newSlashRow) == nil)
        await p.model.saveAndClose()
        #expect(p.isOpen)
        expectEqual(p.model.error(of: newSlashRow), SettingsRefusal.slashTooLong.message)
        p.model.editDraft(1, row: newSlashRow, text: " ", save: slashDraft(p.model))
        await p.model.saveAndClose()
        #expect(!p.isOpen)
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context"])
    }

    // The close first ends the edit of the focused field, so the save of its text starts before it
    // waits. The text then counts: a refused text keeps Settings open. The model keeps its
    // closures, so a closure holds the model weakly: else the parts never go, and their folder
    // stays in the temporary folder.
    @Test func theCloseEndsTheEditOfTheFocusedFieldFirst() async throws {
        let p = try await SettingsParts()
        let row = SettingsRowID.general(.escalation)
        var ends = 0
        p.model.endEditing = { [weak model = p.model] in
            ends += 1
            model?.save(row) { $0.escalationMinutes = 999 }
        }
        await p.model.saveAndClose()
        expectEqual(ends, 1)
        #expect(p.isOpen)
        expectEqual(
            p.model.error(of: row), SettingsError.refused(.field(.escalationMinutes)).message)
        p.model.endEditing = { [weak model = p.model] in
            model?.save(row) { $0.escalationMinutes = 20 }
        }
        await p.model.saveAndClose()
        #expect(!p.isOpen)
        expectEqual(p.store.settings.escalationMinutes, 20)
    }

    // One close runs at a time. A second one during the wait of the first does nothing, and the
    // draft fields take no new text until the first one ends.
    @Test func oneCloseRunsAtATime() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let p = try await SettingsParts(steps: gate.steps)
        p.model.editDraft(1, row: newSlashRow, text: "/review", save: slashDraft(p.model))
        let first = Task.immediate { await p.model.saveAndClose() }
        try #require(await gate.waitUntilWriting())
        var ends = 0
        p.model.endEditing = { ends += 1 }
        await p.model.saveAndClose()
        expectEqual(ends, 0)
        p.model.editDraft(1, row: newSlashRow, text: "/other", save: slashDraft(p.model))
        #expect(p.model.saveDraft(1) == nil)
        expectEqual(p.model.draftText(1), "/review")
        #expect(p.isOpen)
        gate.open()
        _ = await first.value
        #expect(!p.isOpen)
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context", "/review"])
    }

    // Enter saves a draft, and the close starts while that write still runs. The draft is out of
    // the drafts of the close, so it waits for the save of Enter and adds nothing more. The edit of
    // this draft does not check for a copy, so a second save would add the command again.
    @Test func theCloseDuringTheSaveOfEnterAddsTheCommandOneTime() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let p = try await SettingsParts(steps: gate.steps)
        let append: (String) -> TextSave = { text in .edit { $0.slashCommands.append(text) } }
        p.model.editDraft(1, row: newSlashRow, text: "/review", save: append)
        let enter = try #require(p.model.saveDraft(1))
        #expect(p.model.saveDraft(1) == nil)
        try #require(await gate.waitUntilWriting())
        let save = Task.immediate { await p.model.saveAndClose() }
        #expect(p.isOpen)
        gate.open()
        #expect(await enter.value)
        _ = await save.value
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context", "/review"])
        #expect(p.model.error(of: newSlashRow) == nil)
        #expect(!p.isOpen)
        expectEqual(gate.writes, 1)
    }

    // A save of Enter that fails puts the draft back, so a later close tries it again and keeps
    // Settings open with the reason.
    @Test func aFailedSaveOfEnterPutsTheDraftBack() async throws {
        let p = try await SettingsParts()
        let refused: (String) -> TextSave = { _ in .edit { $0.escalationMinutes = 999 } }
        p.model.editDraft(1, row: newSlashRow, text: "/review", save: refused)
        let enter = try #require(p.model.saveDraft(1))
        await expectEqual(enter.value, false)
        expectEqual(p.model.draftText(1), "/review")
        let reason = SettingsError.refused(.field(.escalationMinutes)).message
        expectEqual(p.model.error(of: newSlashRow), reason)
        await p.model.saveAndClose()
        #expect(p.isOpen)
        expectEqual(p.model.error(of: newSlashRow), reason)
    }

    // While the close waits, nothing opens Settings somewhere else, so a save that fails later
    // still keeps it open, at the row with the reason.
    @Test func nothingMovesWhileTheCloseWaits() async throws {
        let gate = WriteGate()
        defer { gate.openAll() }
        let p = try await SettingsParts(steps: gate.steps)
        let escalation = SettingsRowID.general(.escalation)
        p.model.save(.general(.rowFlash)) { $0.rowFlash = false }
        try #require(await gate.waitUntilWriting())
        // This edit waits for the held write, then the check refuses it.
        p.model.save(escalation) { $0.escalationMinutes = 999 }
        let save = Task.immediate { await p.model.saveAndClose() }
        p.model.open(SettingsTarget(SettingsPage.keyboard))
        expectEqual(p.model.navigator.page, .general)
        gate.open()
        await expectEqual(save.value, false)
        #expect(p.isOpen)
        let reason = SettingsError.refused(.field(.escalationMinutes)).message
        expectEqual(p.model.error(of: escalation), reason)
        expectEqual(p.model.navigator.marked?.row, .general(.escalation))
        p.model.open(SettingsTarget(SettingsPage.keyboard))
        expectEqual(p.model.navigator.page, .keyboard)
    }

    // The close shows a refused text once and then lets go: closing again closes, and the text is
    // still there with its reason at the next open. A new text is a new reason to stay.
    @Test func closingAgainClosesAndKeepsTheRefusedText() async throws {
        let p = try await SettingsParts()
        p.model.editDraft(1, row: newSlashRow, text: "/compact", save: slashDraft(p.model))
        await expectEqual(p.model.saveAndClose(), false)
        #expect(p.isOpen)
        p.model.editDraft(1, row: newSlashRow, text: "/clear", save: slashDraft(p.model))
        await expectEqual(p.model.saveAndClose(), false)
        #expect(p.isOpen)
        #expect(await p.model.saveAndClose())
        #expect(!p.isOpen)
        p.model.open()
        expectEqual(p.model.draftText(1), "/clear")
        expectEqual(p.model.error(of: newSlashRow), SettingsRefusal.slashCopy.message)
        expectEqual(p.store.settings.slashCommands, ["/compact", "/clear", "/context"])
    }

    // A good save of a row clears its error. A closed error no longer keeps Settings open. The
    // last save that a row started gives its state.
    @Test func theLastSaveOfARowGivesItsError() async throws {
        let p = try await SettingsParts()
        let row = SettingsRowID.general(.poll)
        let reason = SettingsError.refused(.field(.pollSeconds)).message
        let bad = p.model.save(row) { $0.pollSeconds = 0 }
        let good = p.model.save(row) { $0.pollSeconds = 5 }
        await expectEqual(bad.value, false)
        #expect(await good.value)
        #expect(p.model.error(of: row) == nil)
        await expectEqual(p.model.save(row) { $0.pollSeconds = 0 }.value, false)
        expectEqual(p.model.error(of: row), reason)
        p.model.closeError(row)
        #expect(p.model.error(of: row) == nil)
        await p.model.saveAndClose()
        #expect(!p.isOpen)
        expectEqual(p.store.settings.pollSeconds, 5)
    }

    // A refusal before a save, such as a text that is not a number, shows on its row and keeps
    // Settings open.
    @Test func aRefusalBeforeASaveShowsOnItsRow() async throws {
        let p = try await SettingsParts()
        let row = SettingsRowID.general(.snap)
        p.model.refuse(row, reason: NumberRow.notANumber(0...32))
        expectEqual(p.model.errorText(of: row), "Enter a whole number from 0 to 32.")
        // A text that's still in its field says so, until the row saves something.
        p.model.refuse(row, reason: NumberRow.notANumber(0...32), keepsText: true)
        expectEqual(p.model.errorText(of: row), "Not saved. Enter a whole number from 0 to 32.")
        await p.model.saveAndClose()
        #expect(p.isOpen)
        expectEqual(NumberRow.wholeNumber("12"), 12)
        expectEqual(NumberRow.wholeNumber("12.0"), 12)
        expectEqual(NumberRow.wholeNumber("1e1"), 10)
        #expect(NumberRow.wholeNumber("12.5") == nil)
        #expect(NumberRow.wholeNumber("twelve") == nil)
        #expect(NumberRow.wholeNumber("") == nil)
    }

    // The model reads the problem of the login item that the services keep, so General can show
    // its text under Start at login.
    @Test func theModelReadsTheProblemOfTheLoginItem() async throws {
        let p = try await SettingsParts()
        #expect(p.model.links.loginItemProblem() == nil)
        p.model.links.loginItemProblem = { .needsApproval }
        expectEqual(p.model.links.loginItemProblem()?.message, LoginItemError.needsApproval.message)
    }
}
