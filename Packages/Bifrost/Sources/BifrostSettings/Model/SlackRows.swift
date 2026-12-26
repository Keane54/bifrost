// Where Slack's connection stands, as the Slack group at the top of Settings > Modules shows it,
// and the group's texts, as the user approved them with the 1D plan on 2026-12-09. Settings knows
// nothing of Heimdall's account, so the shell maps the account's state to a SlackRow
// (HeimdallRows.slackRow), with the text of why the last Connect didn't work already filled in.
import BifrostFoundation

package enum SlackRow: Equatable, Sendable {
    // No connection, with why the last Connect didn't work, or nil.
    case notConnected(problem: String?)
    // A sign-in is waiting for the user to press Allow in the browser.
    case waiting
    // Connected to the workspace with this name, as Slack gave it, with why the last Disconnect
    // didn't go through, or nil.
    case connected(workspace: String, problem: String? = nil)
    // Slack turned down a refresh, so the user needs to connect again.
    case signedOut

    // Why the last Connect didn't work, which shows under the button, or nil.
    var problem: String? {
        switch self {
        case .notConnected(let problem), .connected(_, let problem): problem
        case .waiting, .signedOut: nil
        }
    }
}

package enum SlackRows {
    package static let hint =
        "Connect Slack so the modules you allow can read the public channels you choose. Bifrost "
        + "never reads direct messages."
    package static let connectButton = "Connect Slack"
    package static let cancelButton = "Cancel"
    package static let disconnectButton = "Disconnect"
    package static let waiting = "Allow Bifrost in your browser to finish connecting."
    package static let signedOut =
        "Slack has signed Bifrost out, so connect again to keep reading channels."

    // Why the last Connect didn't work.
    package static let denied = "Slack didn't connect, as Allow wasn't pressed."
    package static let timedOut = "Slack didn't connect in time, so try again."
    package static let offline =
        "Bifrost couldn't reach Slack, so check your connection and try again."
    package static let tooMuchAccess =
        "Slack gave Bifrost more access than it asked for, so Bifrost disconnected straight away."
    package static let keychain =
        "Bifrost couldn't save the Slack sign-in in your keychain, so it didn't connect."
    package static let noRotation =
        "Token rotation is off in your Slack app, so turn it on and connect again."
    // Why the last Disconnect didn't go through: the keychain wouldn't hand over the sign-in, so
    // Bifrost couldn't cancel it at Slack and stays connected until a Disconnect can.
    package static let disconnectFailed =
        "Couldn't disconnect, the keychain didn't open. Try again."
    // The line for a workspace whose name has nothing left to show once it's cleaned.
    package static let connectedToSlack = "Connected to Slack."
    // The most of a workspace's name the line shows, as for a session's name.
    package static let nameLength = 64

    // The user's own Slack app, under the arrow at the foot of the group (Task 12).
    package static let ownApp = "Use your own Slack app"
    package static let clientIDLabel = "Client ID"
    package static let useThisAppButton = "Use this app"
    package static let useBifrostsAppButton = "Use Bifrost's app"
    package static let usingOwnApp = "Using your own Slack app."
    package static let changingAppDisconnects =
        "Changing the app disconnects Slack, so you'll connect again afterwards."
    package static let notAClientID =
        "That isn't a Slack client ID, which is two numbers with a dot between them."

    // What the user's own app needs, with this build's redirect URL, as Bifrost and Bifrost Dev
    // each have their own.
    package static func ownAppHint(redirect: String) -> String {
        "For a Slack app you've made for your workspace, with PKCE and token rotation on and "
            + "\(redirect) as a redirect URL. Bifrost then reads at your app's own limits."
    }

    // Slack turned the sign-in down with this error code, which the account has already cut to
    // Slack's own lower-case form.
    package static func refused(_ code: String) -> String {
        "Slack didn't connect (\(code))."
    }

    // The workspace's name comes from Slack and sits in slack.json, which anyone can edit, so it
    // loses any character that could change how the line reads or that shows nothing, the way
    // text from another program does (cleanText), and is trimmed and cut to nameLength. The cut
    // counts Unicode scalars, so a letter piled with marks can't stay whole however many it has,
    // and the text is cut to four times that before cleaning, so a long name costs no more to
    // draw than a short one. A name with nothing left says Slack instead. The group keeps the line
    // on one line.
    package static func connected(_ workspace: String) -> String {
        let clean = withoutHiddenCharacters(cleanText(scalars(workspace, nameLength * 4)))
        let name = scalars(clean.trimmed(), nameLength).trimmed()
        return name.isEmpty ? connectedToSlack : "Connected to \(name)."
    }

    private static func scalars(_ text: String, _ count: Int) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.prefix(count)))
    }
}
