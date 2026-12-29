// Every new text of the Fixed layout's columns, each as one constant or function so a reword is
// one line. The texts it reuses stay where they are (the panel titles, the action labels and tips,
// the Settings button and the Starting text), and the Layout row of Settings keeps its texts in
// BifrostSettings with the other rows. None of them names the provider, since others may come.
package enum FixedTexts {
    // MARK: - The sessions column

    package static let noSessions = "No sessions yet."

    // MARK: - The middle

    package static let moreActions = "More actions"

    // The context tip, with the percent as OverviewFormat.percent writes it: "Context 40%".
    package static func context(_ percent: String) -> String { "Context \(percent)" }

    package static let hideRight = "Hide Reviews and usage"
    package static let showRight = "Show Reviews and usage"
    package static let emptyMiddle = "No session selected."
    package static let chatTab = "Chat"

    // MARK: - The right column

    package static let usage = "Usage"
}
