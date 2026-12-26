// Request review: whom you can ask to look again, of the people who wanted changes. The buttons in
// Overview and the menu go by this (docs/behaviour/review-window.md, "Overview"), and all they do
// is open the sheet that submits.
import BifrostReviews

extension ReviewPage {
    package enum AskOffer: Sendable, Equatable {
        case offered([AskedReviewer])
        // Why not, for the menu to say.
        case held(String)

        package var people: [AskedReviewer] {
            if case .offered(let people) = self { people } else { [] }
        }
        package var why: String? { if case .held(let why) = self { why } else { nil } }
    }

    // It has the people the sheet will have, so that never opens with nobody on it.
    package var askOffer: AskOffer {
        if let whyNoSubmit { return .held(whyNoSubmit) }
        guard links.sendsFixes else { return .held("off in this version") }
        guard let pr, facts.hasAllTalk, let talk = facts.talk?.value else {
            return .held("not loaded")
        }
        guard talk.state == .open, mergedInto == nil else { return .held("not open") }
        guard writing.isOwn else { return .held("not your pull request") }
        if ready.isDraft { return .held("a draft") }
        // With a fix in your draft it's about the commit that makes.
        let asked =
            links.saved(pr).draft.fixes.isEmpty ? links.askedAlready(pr, talk.headSHA) : []
        let people = ReviewerRules.reviewersToOffer(talk, viewer: viewer).filter {
            !asked.contains($0.login)
        }
        return people.isEmpty ? .held("nobody to ask") : .offered(people)
    }
}
