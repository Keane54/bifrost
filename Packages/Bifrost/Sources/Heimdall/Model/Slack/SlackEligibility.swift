import Foundation

// Which conversations a module may read, and the only place that says so. It's a channel whose id
// starts with C and that Slack says is public. The wire takes an id of any letter, so what a
// module may read can change here without a change to the protocol, and nothing else in Heimdall
// may read anything into an id's first letter. The scopes Bifrost asks Slack for are the barrier
// behind this one.
enum SlackEligibility {
    // What an object in Slack's answers says about its conversation.
    enum Verdict: Equatable {
        case eligible
        case notEligible
        // It could be a public channel, but Slack left out is_private or is_mpim, so nothing
        // proves it.
        case unproven
    }

    // The flags Slack says to tell a public channel by, which have to be there and false.
    private static let proof = ["is_private", "is_mpim"]
    // The ones of the other conversations, which can be missing but not true.
    private static let others = ["is_im", "is_group"]

    // True for an id a module may read: one of Slack's shape that starts with C, so never a direct
    // message (D) or a group message (G). Every private channel made since 2021 starts with C too,
    // so this alone doesn't make a channel public.
    static func mayRead(_ id: String) -> Bool {
        SlackIDs.isConversation(id) && id.hasPrefix("C")
    }

    // A conversation is only taken on Slack's word that it's public, as a direct message can come
    // with none of the flags. Text or null for a flag is no word at all, while a 0 or a 1 counts as
    // false or true, as Foundation reads them from JSON the same way.
    static func verdict(_ object: [String: Any]) -> Verdict {
        guard let id = object["id"] as? String, mayRead(id),
            (proof + others).allSatisfy({ object[$0] == nil || object[$0] as? Bool == false }),
            object["is_channel"] == nil || object["is_channel"] as? Bool == true
        else { return .notEligible }
        return proof.allSatisfy { object[$0] != nil } ? .eligible : .unproven
    }
}
