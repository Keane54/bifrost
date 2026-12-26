// The settings of Reviews in the types of the rules and the services (docs/behaviour/reviews.md,
// "The rows"). The app makes it from the settings. The defaults are the defaults of the settings.
import BifrostFoundation

package struct ReviewsConfig: Sendable, Equatable {
    package var watch: Bool
    // "Address comments on my PRs automatically".
    package var autoFix: Bool
    // "Resolve merge conflicts automatically".
    package var resolveConflicts: Bool
    // "Push resolved merges automatically".
    package var pushMerges: Bool
    // "Fix failed checks automatically".
    package var fixCI: Bool
    package var teamRequests: Bool
    package var signedCommits: Bool
    // "Add an AI co-author line to commits".
    package var aiCoAuthor: Bool
    // The Row flash setting of the look. The panel applies it to the flash of a row.
    package var rowFlash: Bool
    package var notifications: Bool
    package var maxSessions: Int
    package var pause: Duration
    package var pollInterval: Duration
    package var requestModel: ModelChoice
    package var reviewModel: ModelChoice
    package var ignore: [IgnoreEntry]
    // "Folders that rounds may read", as the settings keep them ("~/.foo").
    package var folders: [String]

    package init(
        watch: Bool = false, autoFix: Bool = true, resolveConflicts: Bool = false,
        pushMerges: Bool = false, fixCI: Bool = false, teamRequests: Bool = true,
        signedCommits: Bool = false, aiCoAuthor: Bool = false, rowFlash: Bool = true,
        notifications: Bool = true,
        maxSessions: Int = 3, pause: Duration = .seconds(3600),
        pollInterval: Duration = .seconds(120),
        requestModel: ModelChoice = .standard, reviewModel: ModelChoice = .standard,
        ignore: [IgnoreEntry] = [], folders: [String] = []
    ) {
        self.watch = watch
        self.autoFix = autoFix
        self.resolveConflicts = resolveConflicts
        self.pushMerges = pushMerges
        self.fixCI = fixCI
        self.teamRequests = teamRequests
        self.signedCommits = signedCommits
        self.aiCoAuthor = aiCoAuthor
        self.rowFlash = rowFlash
        self.notifications = notifications
        self.maxSessions = maxSessions
        self.pause = pause
        self.pollInterval = pollInterval
        self.requestModel = requestModel
        self.reviewModel = reviewModel
        self.ignore = ignore
        self.folders = folders
    }

    // The co-author of each commit of a round, which runs on the model for request sessions: the
    // model with the setting on, else nobody.
    package var coAuthor: CoAuthor? { aiCoAuthor ? CoAuthor(requestModel) : nil }
}
