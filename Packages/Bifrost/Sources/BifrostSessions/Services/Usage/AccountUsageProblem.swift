// Why account usage gets no updates until the user does something. Settings and the Setup dialog
// show the message under account usage.
package enum AccountUsageProblem: Sendable, Equatable {
    // The user refused the Keychain read, or nobody answered the question of macOS. That can also
    // come after good reads, when the access was taken away again. The polls have stopped.
    case notAllowed
    // The Keychain has no Claude Code login, for example after a sign-out. The polls go on, so a
    // new login needs nothing more.
    case noLogin

    package var message: String {
        switch self {
        case .notAllowed:
            "Bifrost didn't get permission to read your Claude Code login, so updates have stopped "
                + "until you turn this off and on again."
        case .noLogin:
            "Bifrost can't find a Claude Code login, so there are no updates until you sign in to "
                + "Claude Code with your Claude plan."
        }
    }
}
