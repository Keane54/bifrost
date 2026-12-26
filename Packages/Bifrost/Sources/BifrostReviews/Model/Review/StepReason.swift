// Why a step before the session of a round failed (docs/behaviour/reviews.md, "Why something
// failed"). The Event log gets the whole reason, which can be a line of git or of Claude Code. The
// row gets it only when Bifrost has words for it that a person can use, so a path or git's own
// wording never shows there.
import BifrostFoundation
import BifrostSessions

package struct StepReason: Sendable, Equatable {
    // The most characters of a reason.
    package static let max = 300

    // One line for the Event log, or "" when nothing is known.
    package let log: String
    // The same in words for the row, or nil.
    package let words: String?
    // What a person can do about it. A reason that Bifrost doesn't know may be gone the next time.
    package let next: NextStep
    // True when the words are Claude Code's own and not Bifrost's.
    package let isQuoted: Bool

    // GitHub couldn't be reached or git was too slow, so the same step can work a while later with
    // nobody doing anything. A reason that Bifrost doesn't know isn't one of those.
    package var passes: Bool { words != nil && next == .again && !isQuoted }

    // words: nil looks for them in the reason itself.
    package init(_ reason: String, words: String? = nil) {
        self.init(reason, words: words, next: Self.known(reason)?.next ?? .again)
    }

    private init(_ reason: String, words: String?, next: NextStep, isQuoted: Bool = false) {
        log = Self.line(reason)
        self.words = (words ?? Self.words(reason)).map(Self.line)
        self.next = next
        self.isQuoted = isQuoted
    }

    // A claude command that failed. What Claude Code wrote is for a person to read, as in the
    // notices of the other actions. The other refusals say nothing that the row doesn't.
    package init(_ failure: ActionRefusal) {
        if case .claudeReported = failure {
            self.init(
                failure.message, words: Self.ended(failure.message),
                next: Self.known(failure.message)?.next ?? .again, isQuoted: true)
        } else if case .claudeNotFound = failure {
            self.init(failure.message, words: failure.message, next: .afterChange)
        } else {
            self.init(failure.message)
        }
    }

    package static let unknown = StepReason("")

    // The failures of git and of the disk that a person can do something about.
    package static func words(_ reason: String) -> String? { known(reason)?.words }

    private static func known(_ reason: String) -> (words: String, next: NextStep)? {
        let text = reason.lowercased()
        func says(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        if says(
            "could not resolve host", "failed to connect", "couldn't connect",
            "network is unreachable", "timed out", "connection reset", "operation too slow")
        {
            return ("GitHub couldn't be reached.", .again)
        }
        if says("could not read username", "authentication failed", "invalid username") {
            return ("git couldn't sign in to GitHub.", .afterChange)
        }
        if says("repository not found") {
            return (
                "GitHub says the repository isn't there, or that you can't see it.", .afterChange
            )
        }
        if says("couldn't find remote ref") {
            return ("GitHub doesn't have one of its branches any more.", .onGitHub)
        }
        if says("no name or email for commits") {
            return (
                "git has no name or email for commits, so set user.name and user.email first.",
                .afterChange
            )
        }
        if says("bifrost needs git") {
            return ("Bifrost needs git 2.40 or newer.", .afterChange)
        }
        if says("no space left on device") { return ("The disk is full.", .afterChange) }
        if says("git took too long") { return ("git took too long.", .again) }
        return nil
    }

    // One line with each secret hidden, and ~ for a home folder, as people share a log.
    private static func line(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).map { $0.trimmed() }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let masked = TokenMask.mask(line, token: nil).replacing(/\/Users\/[^\/\s]+\//, with: "~/")
        return masked.count > max ? String(masked.prefix(max - 1)) + "…" : masked
    }

    // The text with a full stop, so the next sentence of the row can follow it.
    private static func ended(_ text: String) -> String {
        let text = line(text)
        return [".", "!", "?", "…"].contains { text.hasSuffix($0) } ? text : text + "."
    }
}
