import BifrostFoundation
import Foundation

// The Slack app Bifrost signs in through: Bifrost's own shared app, which anyone can connect with
// one Allow, or an app the user has made for their workspace (Task 12). A client ID is public, so
// it's fine in code and in slack.json, and there's no client secret anywhere, as the sign-in is
// PKCE.
package struct SlackApp: Sendable, Equatable {
    package let clientID: String
    package let isOwn: Bool

    private init(clientID: String, isOwn: Bool) {
        self.clientID = clientID
        self.isOwn = isOwn
    }

    package static let bifrost = SlackApp(clientID: "12849962029716.12874651354464", isOwn: false)

    // The user scopes, in the order the authorize URL asks for them. They're the only access
    // Bifrost ever asks for: public channels' messages and names, and people's names, and never
    // a direct message. A grant with anything else is revoked.
    package static let userScopes = ["channels:history", "channels:read", "users:read"]

    // The user's own app, from a client ID they've typed, which Slack writes as two numbers with
    // a dot between them, so nothing else is taken: each number is 1 to 20 ASCII digits, matched
    // a scalar at a time so a digit with a mark on it doesn't pass as one. The ID goes into
    // slack.json and to Slack as it is. Bifrost's own client ID gives Bifrost's app, so it keeps
    // that app's limits rather than an own app's.
    package static func own(_ clientID: String) -> SlackApp? {
        let rule = /[0-9]{1,20}\.[0-9]{1,20}/.matchingSemantics(.unicodeScalar)
        guard clientID.wholeMatch(of: rule) != nil else { return nil }
        guard clientID != bifrost.clientID else { return bifrost }
        return SlackApp(clientID: clientID, isOwn: true)
    }
}

// Where Slack sends the browser back to after the Allow: each build's own URL scheme, which its
// Info.plist claims, so a sign-in in Bifrost Dev never lands in Bifrost.
package enum SlackRedirect {
    package static func uri(for variant: AppVariant) -> String {
        switch variant {
        case .release: "bifrost://slack-auth"
        case .development: "bifrost-dev://slack-auth"
        }
    }
}
