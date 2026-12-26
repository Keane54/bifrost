// The form of the New session dialog (docs/behaviour/actions.md, "New session"): the first
// values, the suggested name, the changes of the fields, the spec and the worktree option.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

private func form(_ history: History = .empty) -> NewSessionForm {
    NewSessionForm.initial(history, suffix: "a1b2")
}

private func applying(_ action: FormAction, to form: NewSessionForm) -> NewSessionForm {
    var form = form
    form.apply(action)
    return form
}

// A generator that gives the same value each time.
private struct FixedGenerator: RandomNumberGenerator {
    var value: UInt64
    mutating func next() -> UInt64 { value }
}

@Suite("the New session form")
struct NewSessionFormTests {
    @Test func theSuggestedNameIsTheFolderNameAndTheSuffix() {
        expectEqual(
            NewSessionForm.suggestName("/Users/o/Developer/bifrost", suffix: "a1b2"),
            "bifrost-a1b2")
        expectEqual(NewSessionForm.suggestName("/p/app/", suffix: "a1b2"), "app-a1b2")
        expectEqual(NewSessionForm.suggestName("/", suffix: "a1b2"), "session-a1b2")
        expectEqual(NewSessionForm.suggestName("", suffix: "a1b2"), "session-a1b2")
    }

    // The folder part has at most 40 Characters, so an emoji counts as one.
    @Test func theFolderPartOfTheSuggestedNameHasAtMost40Characters() {
        let long = String(repeating: "x", count: 60)
        expectEqual(
            NewSessionForm.suggestName("/\(long)", suffix: "a1b2"),
            String(repeating: "x", count: 40) + "-a1b2")
        let emoji = String(repeating: "🚀", count: 50)
        expectEqual(
            NewSessionForm.suggestName("/p/\(emoji)", suffix: "a1b2"),
            String(repeating: "🚀", count: 40) + "-a1b2")
    }

    @Test func aNewSuffixIsFourLowerCaseHexDigits() {
        var generator = FixedGenerator(value: 0xAB0F)
        expectEqual(NewSessionForm.newSuffix(using: &generator), "ab0f")
        generator.value = 0x0001
        expectEqual(NewSessionForm.newSuffix(using: &generator), "0001")
        let suffix = NewSessionForm.newSuffix()
        expectEqual(suffix.count, 4)
        #expect(suffix.allSatisfy { "0123456789abcdef".contains($0) })
    }

    // The folder part loses the hidden characters of a name, so the spec check accepts the
    // suggestion. A folder name of only hidden characters counts as no part.
    @Test func theSuggestedNameHasNoHiddenCharacters() {
        let name = NewSessionForm.suggestName("/p/a\u{202E}p\u{200B}p\u{7}", suffix: "a1b2")
        expectEqual(name, "app-a1b2")
        let spec = NewSessionSpec.check(
            cwd: "/p", name: name, model: .standard, permissionMode: nil, prompt: "",
            worktree: false)
        expectEqual((try? spec.get())?.name, "app-a1b2")
        expectEqual(
            NewSessionForm.suggestName("/p/\u{200B}\u{202E}", suffix: "a1b2"), "session-a1b2")
    }

    @Test func theFirstValuesComeFromTheHistory() {
        let history = History(recentDirs: ["/p/app", "/q"], model: .haiku, permissionMode: .plan)
        let first = form(history)
        expectEqual(first.cwd, "/p/app")
        expectEqual(first.model, .haiku)
        expectEqual(first.permissionMode, .plan)
        expectEqual(first.name, "app-a1b2")
        #expect(!first.nameEdited)
        #expect(first.prompt.isEmpty)
        #expect(!first.worktree)
    }

    // Its prompt comes back too, and it must not run in the folder of the last good start.
    @Test(arguments: [("rainbow-09ff", "rainbow-a1b2"), ("fix-a", "fix-a")])
    func theFirstValuesAfterAFailedStartAreItsOwn(name: String, shown: String) throws {
        let failed = try NewSessionSpec.check(
            cwd: "/p/rainbow", name: name, model: .haiku, permissionMode: nil, prompt: "p",
            worktree: true
        ).get()
        let history = History(recentDirs: ["/p/app"], model: .opus, permissionMode: .plan)
        var form = NewSessionForm.initial(history, failed: failed, suffix: "a1b2")
        expectEqual(form.cwd, "/p/rainbow")
        expectEqual(form.name, shown)
        expectEqual(form.model, .haiku)
        #expect(form.permissionMode == nil)
        #expect(form.worktree)
        // Only a name of the user's own stays with another folder.
        form.apply(.cwd("/p/other"))
        expectEqual(form.name, shown == name ? name : "other-a1b2")
    }

    @Test func anEmptyHistoryGivesNoFolderAndTheDefaults() {
        let first = form()
        #expect(first.cwd.isEmpty)
        expectEqual(first.name, "session-a1b2")
        expectEqual(first.model, .standard)
        #expect(first.permissionMode == nil)
    }

    @Test func aNewFolderChangesASuggestedNameButNotAnEditedName() {
        let start = form(History(recentDirs: ["/p/app"]))
        expectEqual(applying(.cwd("/p/web"), to: start).name, "web-a1b2")
        let edited = applying(.name("mine"), to: start)
        #expect(edited.nameEdited)
        expectEqual(applying(.cwd("/p/web"), to: edited).name, "mine")
        expectEqual(applying(.cwd("/p/app"), to: start), start)
    }

    // A name that the user types counts as edited, also when it ends as the suggested name: each
    // key changes the text before the last key.
    @Test func eachNameChangeMarksTheNameAsEdited() {
        let start = form(History(recentDirs: ["/p/app"]))
        let typed = applying(.name("app-a1b2"), to: applying(.name("app-a1b"), to: start))
        #expect(typed.nameEdited)
        expectEqual(applying(.cwd("/p/web"), to: typed).name, "app-a1b2")
    }

    // The name field writes its text again when it gets the focus or a Tab moves through it. The
    // same name is no change, so the suggested name still follows the folder.
    @Test func aWriteOfTheSameNameKeepsTheSuggestedName() {
        let start = form(History(recentDirs: ["/p/app"]))
        let same = applying(.name("app-a1b2"), to: start)
        #expect(!same.nameEdited)
        expectEqual(applying(.cwd("/p/web"), to: same).name, "web-a1b2")
    }

    @Test func aNewFolderTurnsTheWorktreeOptionOff() {
        let on = applying(.worktree(true), to: form())
        #expect(on.worktree)
        #expect(!applying(.cwd("/x"), to: on).worktree)
        // The same folder changes nothing.
        let sameFolder = applying(.worktree(true), to: form(History(recentDirs: ["/x"])))
        #expect(applying(.cwd("/x"), to: sameFolder).worktree)
    }

    @Test func theOtherActionsChangeOneField() {
        let start = form()
        expectEqual(applying(.model(.opus), to: start).model, .opus)
        expectEqual(applying(.mode(.plan), to: start).permissionMode, .plan)
        #expect(applying(.mode(nil), to: applying(.mode(.plan), to: start)).permissionMode == nil)
        expectEqual(applying(.prompt("hi"), to: start).prompt, "hi")
        expectEqual(applying(.model(.standard), to: start), start)
        expectEqual(applying(.worktree(false), to: start), start)
    }

    @Test func theSpecRefusesABadFormWithItsReason() {
        expectEqual(form().spec(), .failure(.noFolder))
        expectEqual(ActionRefusal.noFolder.message, "Choose a project folder.")
        let folder = applying(.cwd("/p/app"), to: form())
        expectEqual(applying(.name(" "), to: folder).spec(), .failure(.noName))
    }

    @Test func aGoodFormGivesItsSpec() throws {
        var good = applying(.cwd("/p/app"), to: form())
        good.apply(.prompt("fix the tests"))
        good.apply(.worktree(true))
        let spec = try good.spec().get()
        expectEqual(spec.cwd, "/p/app")
        expectEqual(spec.name, "app-a1b2")
        expectEqual(spec.prompt, "fix the tests")
        #expect(spec.worktree)
    }

    // The folder check and the worktree reason use the same rule.
    @Test func anAbsoluteFolderStartsWithASlashAfterTheTrim() {
        #expect(NewSessionForm.isAbsoluteDir("/p/app"))
        #expect(NewSessionForm.isAbsoluteDir(" /p/app"))
        #expect(!NewSessionForm.isAbsoluteDir("relative/path"))
        #expect(!NewSessionForm.isAbsoluteDir("  "))
        #expect(!NewSessionForm.isAbsoluteDir(""))
    }
}

@Suite("the worktree option of the New session form")
struct WorktreeOptionTests {
    private func reason(_ check: FolderCheck, cwd: String = "/p/app") -> String? {
        let state = NewSessionForm.worktreeState(cwd: cwd, check)
        expectEqual(state.enabled, (state.reason == nil))
        return state.reason
    }

    @Test func eachReasonAndOnForAGitFolder() {
        expectEqual(reason(.checking), "Checking the folder...")
        expectEqual(reason(.failed), "Bifrost couldn't check this folder.")
        expectEqual(
            reason(.done(DirInfo(kind: .missing, git: false))), "This folder doesn't exist.")
        expectEqual(reason(.done(DirInfo(kind: .other, git: false))), "This folder doesn't exist.")
        expectEqual(
            reason(.done(DirInfo(kind: .dir, git: false))),
            "This folder isn't in a git repository, so it can't use a worktree.")
        #expect(reason(.done(DirInfo(kind: .dir, git: true))) == nil)
    }

    // No folder check runs for a folder that does not start with "/", so the reason must not
    // stay "Checking the folder...".
    @Test(arguments: ["relative/path", ".m0-sandbox", "", "  "])
    func aFolderThatIsNotAbsoluteGivesTheFolderReason(cwd: String) {
        for check in [FolderCheck.checking, .failed, .done(DirInfo(kind: .dir, git: true))] {
            expectEqual(reason(check, cwd: cwd), "Choose a project folder.")
        }
    }

    @Test func aFolderWithSpaceBeforeItIsChecked() {
        expectEqual(reason(.checking, cwd: " /p/app"), "Checking the folder...")
    }
}
