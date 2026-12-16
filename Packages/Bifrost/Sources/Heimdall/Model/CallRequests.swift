import BifrostModuleHostCore

// The requests two capabilities hand on once a call or a press has been read: a job to the queue
// and a Discuss request to the desk. Every call itself is a ModuleCall, which the generator writes
// from the specs.

// A module job as the jobs service hands it to the queue, with its text already cleaned, which
// JobsCall.parse does: a job's prompt and input are the one text that's cleaned rather than
// refused, as they often come from pasted text, and nothing Bifrost shows the user reads them.
// json asks for one JSON value back rather than text.
package struct JobRequest: Sendable, Equatable {
    package let prompt: String
    package let input: String
    package let json: Bool
}

// What a module asks Discuss to show: a title and the cards the user can copy from. The call and
// a press of the DiscussButton block both come through discuss.json's generated checks, the call
// through DiscussCall and the press through parse, with the block's cards prop through cards, and
// nothing else builds a request outside the tests, so the card rules live in the spec alone.
package struct DiscussRequest: Sendable, Equatable {
    package let title: String
    package let cards: [DiscussCard]

    // A DiscussButton's title and cards, read exactly as the call's args are, either left out
    // when it's nil.
    package static func parse(title: WireValue?, cards: WireValue?, limits: CallLimits)
        -> DiscussRequest?
    {
        var args: [String: WireValue] = [:]
        args["title"] = title
        args["cards"] = cards
        guard
            case .success(.discuss(let title, let cards)) = DiscussCall.parse(
                .discuss, args: .object(args), limits: limits)
        else { return nil }
        return DiscussRequest(title: title, cards: cards)
    }

    // No cards when they're left out, otherwise up to discussCards cards, each as DiscussCard's
    // generated check takes it: exactly a label on one line and a text where LF and tab can go,
    // neither empty and each within its cap. Anything else, null included, is nil.
    package static func cards(_ value: WireValue?, limits: CallLimits) -> [DiscussCard]? {
        wireList(value ?? .array([]), most: limits.discussCards) {
            DiscussCard(wire: $0, limits: limits)
        }
    }
}
