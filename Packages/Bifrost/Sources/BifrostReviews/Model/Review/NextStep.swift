// What a person can do after something failed (docs/behaviour/reviews.md, "What to do after a
// failure"). Each failure gives one step, and everything that offers a way on goes by it: the
// button and the last sentence of the row, the CI card and the record in the Event log.
package enum NextStep: String, Sendable, Equatable, CaseIterable {
    // The same again can work now.
    case again
    // The same again can work once some time has passed.
    case later
    // The same again fails until somebody changes something: a sign-in, a setting, a full disk.
    case afterChange = "after-change"
    // Bifrost can't tell or can't do it, and GitHub can.
    case onGitHub = "on-github"
    // It fails in the same way each time, so it's the user's to do.
    case byHand = "by-hand"

    // True when Try again can help as things are. Where it can't, the ordinary way to start
    // (Review, Address comments or Resolve conflicts) stays in the menu, as nothing tells Bifrost
    // that the user has put it right somewhere else.
    package var offersTryAgain: Bool { self == .again || self == .later }

    // The step as the last sentence of a reason, or nil when the reason says it all. action: the
    // name of the button, in place of the one of the kind.
    package func sentence(for kind: PRSessionKind, action: String? = nil) -> String? {
        let (again, start) =
            switch kind {
            case .review: ("Try again", "Review")
            case .request: ("Try again", "Address comments")
            case .conflict: ("Resolve conflicts", "Resolve conflicts")
            case .ci: ("Try again", "Try again")
            }
        switch self {
        case .again where kind == .conflict: return "Choose \(action ?? again) to try again."
        case .again: return "Choose \(action ?? again)."
        case .later: return "Choose \(action ?? again) in a while."
        case .afterChange: return "Choose \(action ?? start) once that's sorted."
        case .onGitHub: return "Look at the pull request on GitHub."
        case .byHand: return nil
        }
    }

    // The sentence with a space before it, to follow another one.
    func ending(for kind: PRSessionKind, action: String? = nil) -> String {
        sentence(for: kind, action: action).map { " " + $0 } ?? ""
    }
}
