// What an Overview says when something went wrong (docs/behaviour/overview.md, "When something goes
// wrong"). The tiles have a line at the bottom for it. A strip of folder tabs has no room for a
// line, so there it's a tab.
import BifrostSessions

package struct OverviewProblem: Sendable, Equatable {
    package var text: String
    // Or else it's only something to know.
    package var isError: Bool
    // True when it has an error of the actions, which the user can close.
    package var closes: Bool

    package var title: String { isError ? "Error" : "Notice" }

    package static func failed(updatedAt: Int?) -> String {
        "Couldn't refresh sessions, retrying."
            + (updatedAt.map { " Last updated at \(TimeText.clock($0))." } ?? "")
    }
}
