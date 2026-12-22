import Foundation

// The shapes of Slack's ids, which every id is checked against before it goes into a request or a
// file. A user is U or W and 8 to 30 capital letters or digits, a team is T and the same, and a
// message's ts is 10 digits, a dot and 6 digits. All but the team are slack.json's formats, which
// match a string's UTF-8 bytes, so a look-alike such as a Kelvin sign for a K is never an id.
package enum SlackIDs {
    // The shape of a channel's id. It says nothing about whether a module may read it, which is
    // SlackEligibility's to say.
    package static func isConversation(_ id: String) -> Bool {
        SlackFormats.isChannel(id)
    }

    package static func isUser(_ id: String) -> Bool {
        SlackFormats.isUser(id)
    }

    package static func isTeam(_ id: String) -> Bool {
        id.wholeMatch(of: /T[A-Z0-9]{8,30}/) != nil
    }

    package static func isTimestamp(_ ts: String) -> Bool {
        SlackFormats.isTs(ts)
    }
}
