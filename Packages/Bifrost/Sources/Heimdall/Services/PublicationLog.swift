import BifrostFoundation
import OSLog

// Where a dev module's folder that reads as anything but a whole build is told, for the author
// to find with Console or `log stream`, as the hub keeps it out of the Event log: a publication
// part way is normal while a build runs, and one that stays that way is the author's to look into.
// Each line is a change of state, so a folder that stays as it is says it once.
package enum PublicationLog {
    private static let logger = Logger(bifrost: "modules")

    package static func record(_ id: String, _ state: PublicationState) {
        switch state {
        case .unsupported(let format):
            logger.notice(
                """
                The dev module \(id, privacy: .private) has a publication record of format \
                \(format, privacy: .public), which this Bifrost doesn't read.
                """)
        default:
            logger.notice(
                """
                The dev module \(id, privacy: .private)'s folder reads as \
                \(state.word, privacy: .public).
                """)
        }
    }
}
