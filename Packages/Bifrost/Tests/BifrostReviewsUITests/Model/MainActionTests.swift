// The one main button of the review window (docs/behaviour/review-window.md, "The main button").
import BifrostTestSupport
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@Suite("the main button")
struct MainActionTests {
    private func next(_ change: (inout MainAction.Facts) -> Void) -> MainAction? {
        var facts = MainAction.Facts()
        facts.isRead = true
        change(&facts)
        return MainAction.next(facts)
    }

    private func yours(_ change: (inout MainAction.Facts) -> Void) -> MainAction? {
        next {
            $0.isOwn = true
            change(&$0)
        }
    }

    // MARK: - Each line

    @Test(arguments: [true, false])
    func aSubmissionThatIsntFinishedComesFirst(isOwn: Bool) {
        let action = next {
            $0.isOwn = isOwn
            $0.sending = "2 sent, 1 not confirmed"
            $0.inDraft = 1
            $0.merge = .here(nil)
        }
        expectEqual(
            action, MainAction(text: "2 sent, 1 not confirmed", press: .go(.submit)))
    }

    @Test func somebodyElsesCanBeMerged() {
        expectEqual(next { $0.merge = .here(nil) }?.press, .go(.mergePR))
        // What you've written comes first, and so does what you're reading.
        expectEqual(next { ($0.merge, $0.inDraft) = (.here(nil), 1) }?.press, .go(.submit))
        expectEqual(next { ($0.merge, $0.isInFiles) = (.here(nil), true) }?.press, .go(.submit))
    }

    @Test func aReviewIsSubmittedFromFilesWithADraftOrWithNothingLeft() {
        let submit = MainAction(text: "Submit review", press: .go(.submit))
        expectEqual(next { $0.isInFiles = true }, submit)
        expectEqual(next { ($0.hasStarted, $0.isAllViewed) = (true, true) }, submit)
        expectEqual(
            next { $0.inDraft = 3 },
            MainAction(text: "Submit review", press: .go(.submit), count: 3))
    }

    @Test func aReviewStartsAndGoesOnInFiles() {
        expectEqual(next { _ in }, MainAction(text: "Review", press: .go(.review)))
        expectEqual(
            next { ($0.hasStarted, $0.isAllViewed) = (true, false) },
            MainAction(text: "Continue review", press: .go(.review)))
        expectEqual(
            next { ($0.hasStarted, $0.hasReview, $0.isAllViewed) = (true, true, false) }?.press,
            .go(.sinceReview))
        #expect(next { $0.isOpen = false } == nil)
    }

    @Test func yourCommentsAreSubmitted() {
        #expect(yours { _ in } == nil)
        expectEqual(
            yours { $0.inDraft = 2 },
            MainAction(text: "Submit comments", press: .go(.submit), count: 2))
    }

    @Test func yourDraftIsMadeReady() {
        expectEqual(
            yours { $0.ready = .offered("Asks user-b", isRunning: false) },
            MainAction(text: "Ready for review", press: .go(.makeReady), tip: "Asks user-b"))
        #expect(yours { $0.ready = .offered(nil, isRunning: true) }?.isOn == false)
        // One that may have worked is only looked up.
        expectEqual(
            yours { $0.ready = .inDoubt("Not confirmed", isChecking: false) },
            MainAction(text: "Check draft status", press: .checkAgain, tip: "Not confirmed"))
        expectEqual(
            yours { $0.ready = .unread("Offline", isReading: false) },
            MainAction(text: "Reload reviewers", press: .readAgain, tip: "Offline"))
    }

    // A press on either of them shows at once, under the name it was pressed by. What comes next is
    // the same one again, or the one that opens the sheet.
    @Test(arguments: [
        (MainAction.Ready.unread("Offline", isReading: true), "Reload reviewers"),
        (.inDoubt("Not confirmed", isChecking: true), "Check draft status"),
    ])
    func aPressToLookAgainShows(_ ready: MainAction.Ready, _ name: String) {
        let action = yours { $0.ready = ready }
        #expect(action?.text == name && action?.isOn == false && action?.tip == "Loading")
        #expect(yours { ($0.ready, $0.inDraft) = (ready, 1) }?.press == .go(.submit))
    }

    @Test func aResolvedMergeIsLookedAt() {
        expectEqual(
            yours { $0.hasMerge = true },
            MainAction(text: "View merge", press: .go(.merge), look: .agents))
        // It's up already.
        #expect(yours { ($0.hasMerge, $0.isMergeOpen, $0.canAsk) = (true, true, true) } == nil)
    }

    @Test func theAgentResolvesConflicts() {
        expectEqual(
            yours { $0.canResolve = true },
            MainAction(
                text: "Resolve conflicts", press: .agent(.item(.resolveNow)), look: .startsAgent))
    }

    @Test func yoursIsMergedHereOrOnGitHub() {
        expectEqual(
            yours { $0.merge = .here("Not confirmed") },
            MainAction(
                text: MergeWay.here(nil).button, press: .go(.mergePR), tip: "Not confirmed"))
        expectEqual(
            yours { $0.merge = .onGitHub("main has a merge queue") },
            MainAction(text: "Open on GitHub", press: .go(.github), tip: "main has a merge queue"))
    }

    @Test func yourBranchIsUpdated() {
        expectEqual(
            yours { ($0.canUpdate, $0.updateNote) = (true, "Updating\u{2026}") },
            MainAction(text: "Update branch", press: .go(.updateBranch), tip: "Updating\u{2026}"))
    }

    @Test func somebodyIsAskedToLookAgain() {
        expectEqual(
            yours { $0.canAsk = true },
            MainAction(text: "Request review", press: .go(.requestReview)))
    }

    // MARK: - All of them

    // Everything applies, and then each time without the one that came first.
    @Test func theFirstThatAppliesWins() {
        var facts = MainAction.Facts(
            isOwn: true, sending: "1 of 2 sent", inDraft: 1, isRead: true, merge: .here(nil),
            ready: .offered(nil, isRunning: false), hasMerge: true, canResolve: true,
            canUpdate: true, canAsk: true)
        var order: [MainAction.Press?] = []
        let without: [(inout MainAction.Facts) -> Void] = [
            { $0.sending = nil }, { $0.inDraft = 0 }, { $0.ready = nil }, { $0.hasMerge = false },
            { $0.canResolve = false }, { $0.merge = nil }, { $0.canUpdate = false },
            { $0.canAsk = false },
        ]
        for take in without {
            order.append(MainAction.next(facts)?.press)
            take(&facts)
        }
        order.append(MainAction.next(facts)?.press)
        expectEqual(
            order,
            [
                .go(.submit), .go(.submit), .go(.makeReady), .go(.merge),
                .agent(.item(.resolveNow)), .go(.mergePR), .go(.updateBranch),
                .go(.requestReview), nil,
            ])
    }

    // In every state there is, a press only goes somewhere, looks something up or starts the agent.
    // What writes to GitHub has a sheet of its own first, so a second click on a button that has
    // become another one can't send anything.
    @Test func noPressWritesToGitHubByItself() {
        let places: [ReviewGoal] = [.review, .sinceReview, .merge, .github]
        let sheets: [ReviewGoal] = [
            .submit, .mergePR, .updateBranch, .requestReview, .makeReady,
        ]
        func isHarmless(_ press: MainAction.Press) -> Bool {
            switch press {
            case .checkAgain, .readAgain: true
            case .agent(let action): action == .item(.resolveNow)
            case .go(let goal): (places + sheets).contains(goal)
            }
        }
        let ready: [MainAction.Ready?] = [
            nil, .loading, .unread(nil, isReading: false), .unread(nil, isReading: true),
            .inDoubt(nil, isChecking: false), .inDoubt(nil, isChecking: true),
            .offered(nil, isRunning: false), .offered(nil, isRunning: true),
        ]
        let yesOrNo: [WritableKeyPath<MainAction.Facts, Bool>] = [
            \.isOwn, \.isOpen, \.isInFiles, \.isRead, \.hasStarted, \.hasReview, \.hasMerge,
            \.isMergeOpen, \.canResolve, \.canUpdate, \.canAsk,
        ]
        var presses: [MainAction.Press] = []
        for bits in 0..<(1 << yesOrNo.count) {
            var facts = MainAction.Facts()
            for (at, fact) in yesOrNo.enumerated() { facts[keyPath: fact] = bits >> at & 1 == 1 }
            for one in ready {
                for merge in [nil, MergeWay.here(nil), .onGitHub(nil)] {
                    for (sending, inDraft) in [(nil, 0), (nil, 1), ("1 of 2 sent", 0)] {
                        (facts.ready, facts.merge) = (one, merge)
                        (facts.sending, facts.inDraft) = (sending, inDraft)
                        let main = MainAction.next(facts)
                        var actions = MainAction.others(than: main, facts)
                        if let main { actions.append(main) }
                        for action in actions where !presses.contains(action.press) {
                            presses.append(action.press)
                        }
                    }
                }
            }
        }
        #expect(presses.allSatisfy(isHarmless), "\(presses)")
        // Each of them came up, so none was left out.
        expectEqual(presses.count, places.count + sheets.count + 3)
    }

    // Grey under the name it'll have, or not there at all while even that isn't known.
    @Test func itWaitsForWhatNobodyKnowsYet() {
        func waits(_ action: MainAction?, _ press: MainAction.Press) -> Bool {
            action?.press == press && action?.isOn == false && action?.tip == "Loading"
        }
        #expect(waits(next { $0.hasStarted = true }, .go(.review)))
        #expect(waits(yours { $0.ready = .loading }, .go(.makeReady)))
        #expect(waits(yours { ($0.merge, $0.isRead) = (.here(nil), false) }, .go(.mergePR)))
        #expect(yours { ($0.canAsk, $0.isRead) = (true, false) } == nil)
        // These don't depend on the read.
        #expect(next { $0.isRead = false }?.isOn == true)
        #expect(yours { ($0.canResolve, $0.isRead) = (true, false) }?.isOn == true)
    }

    // Nothing else in the window does these two.
    @Test func moreHasWhatYourDraftIsBefore() {
        func others(_ change: (inout MainAction.Facts) -> Void) -> [MainAction.Press] {
            var facts = MainAction.Facts()
            (facts.isRead, facts.isOwn) = (true, true)
            change(&facts)
            return MainAction.others(than: MainAction.next(facts), facts).map(\.press)
        }
        let ready = MainAction.Ready.offered(nil, isRunning: false)
        expectEqual(others { ($0.ready, $0.inDraft) = (ready, 1) }, [.go(.makeReady)])
        expectEqual(others { ($0.merge, $0.inDraft) = (.here(nil), 1) }, [.go(.mergePR)])
        expectEqual(
            others { ($0.isOwn, $0.merge, $0.isInFiles) = (false, .here(nil), true) },
            [.go(.mergePR)])
        expectEqual(others { $0.ready = ready }, [])
        expectEqual(others { $0.merge = .here(nil) }, [])
        // More has Open on GitHub anyway.
        expectEqual(others { ($0.merge, $0.inDraft) = (.onGitHub(nil), 1) }, [])
    }

    @Test func itSaysWhyNothingCanBeSubmitted() {
        let action = next { ($0.isInFiles, $0.submitHold) = (true, "Off in this version") }
        #expect(action?.isOn == false && action?.tip == "Off in this version")
    }
}
