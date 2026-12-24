// What people read where the review window opens: the menu bar, the keys, the Reviews panel, the
// side bar and Settings. A new name for the window is a change here and in the label of its switch
// (ReviewsSettingsRow.button), which has to be a literal.
package enum ReviewWindowText {
    package static let name = "PR Workspace"
    package static let open = "Open \(name)"
    package static let openRow = "Open in Bifrost"
    package static let openInWindow = "Open in \(name)"
    package static let openAsPanel = "Open as panel"
    package static let settingHelp =
        "When this is off, the Reviews button opens the panel. You can still open the \(name) "
        + "from there."

    // The window's name in the Dock and the Window menu, which are as wide as the longest name in
    // them. So only the first words of the pull request's title are in it, or its number until the
    // title is known.
    package static func title(_ pr: String?, number: String?) -> String {
        guard let what = pr.map(start) ?? number else { return name }
        return "\(name) - \(what)"
    }

    private static let mostOfATitle = 30

    private static func start(_ title: String) -> String {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard title.count > mostOfATitle else { return title }
        let some = title.prefix(mostOfATitle)
        let end = some.lastIndex { !$0.isWhitespace && !$0.isPunctuation }
        return "\(end.map { some[...$0] } ?? some)\u{2026}"
    }

    // The tip of a button that opens it, with its key while it has one.
    package static func tip(key: String?) -> String {
        key.map { "\(open) (\($0))" } ?? open
    }
}
