import Foundation

// The shapes of Slack's ids, which every id is checked against before it goes into a request or a
// file. A channel is C and 8 to 30 capital letters or digits. C stays the only letter one can start
// with, as that's what leaves out direct messages (D) and group messages (G). A user is U or W and
// the same, a team is T and the same, and a message's ts is 10 digits, a dot and 6 digits. All but
// the team are slack.json's formats, which match a string's UTF-8 bytes, so a look-alike such as a
// Kelvin sign for a K is never an id.
package enum SlackIDs {
    package static func isChannel(_ id: String) -> Bool {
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
