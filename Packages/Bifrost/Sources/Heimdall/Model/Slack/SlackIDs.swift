import Foundation

// The shapes of Slack's ids, which every id is checked against before it goes into a request or a
// file. A channel is C and 8 to 12 capital letters or digits, which leaves out direct messages
// (D) and group messages (G); a user is U or W and the same; a team is T and the same; and a
// message's ts is 10 digits, a dot and 6 digits.
package enum SlackIDs {
    package static func isChannel(_ id: String) -> Bool {
        id.wholeMatch(of: /C[A-Z0-9]{8,12}/) != nil
    }

    package static func isUser(_ id: String) -> Bool {
        id.wholeMatch(of: /[UW][A-Z0-9]{8,12}/) != nil
    }

    package static func isTeam(_ id: String) -> Bool {
        id.wholeMatch(of: /T[A-Z0-9]{8,12}/) != nil
    }

    package static func isTimestamp(_ ts: String) -> Bool {
        ts.wholeMatch(of: /[0-9]{10}\.[0-9]{6}/) != nil
    }
}
