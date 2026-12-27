// What Files says about a comparison, a file and what's left to view, as plain values
// (docs/behaviour/review-window.md, "Files").
import BifrostFoundation
import BifrostReviews

// What's looked for in the changes, and what was found.
package struct FilesFind: Sendable, Equatable {
    package var text = ""
    // In the files that show, from top to bottom.
    package var matches: [LineMatch] = []
    package var at: Int?
    // There are more in files that a filter or Hide Viewed leaves out.
    package var hasOthers = false
    // Some files couldn't be searched, or only one side of them.
    package var isPart = false
    package var isSearching = false
    package var problem: String?

    package init(text: String = "", isSearching: Bool = false) {
        self.text = text
        self.isSearching = isSearching
    }
}

package enum FilesText {
    package static func copying(_ progress: CloneProgress?) -> String {
        let text = "Copying the repository\u{2026}"
        return switch progress {
        case .waiting: "Waiting to copy the repository\u{2026}"
        case nil, .starting: text
        case .receiving(let percent): "\(text) \(percent)%"
        case .finishing: "\(text) almost done"
        }
    }

    // A page with nothing to list, and the button that gets you on.
    package struct Page: Sendable, Equatable {
        package enum Way: Sendable, Equatable {
            case allChanges, reviewChanges, showAll

            package var title: String {
                switch self {
                case .allChanges: FilesText.allChanges
                case .reviewChanges: "Review changes"
                case .showAll: "Show all files"
                }
            }
        }

        package var title: String
        package var detail: String?
        package var way: Way?
    }

    // What happened to the pull request while you were reading.
    package struct News: Sendable, Equatable {
        package struct Target: Sendable, Equatable {
            package var from: String
            package var to: String
        }

        // The newest commit, in short.
        package var commit: String?
        package var target: Target?

        package var text: String {
            let moved = target.map {
                "Target changed from \(clean($0.from)) to \(clean($0.to))."
            }
            guard let commit else { return moved ?? "" }
            return moved.map { "New commit \(commit). \($0)" } ?? "New commit \(commit)"
        }
        package var button: String { commit == nil ? "Review changes" : "View latest commit" }
    }

    // What's still to view in one comparison, for every place that says so (FilesPage.leftLines).
    package struct Left: Sendable, Equatable {
        // The comparison that's counted. nil when there's only one, as nobody asks which then.
        package var scope: ReviewScope?
        // "9 of 11 files remaining, 2 generated", beside the name of the comparison.
        package var text: String
        // "9 of 11 left", for the bar.
        package var brief: String
        // "9 of 11 files remaining since your review", for where that name isn't.
        package var whole: String
        // The same in short: "9 files remaining since your review".
        package var full: String
        package var isDone: Bool
    }

    // Both numbers, the one since your review first.
    package static func left(_ left: FilesLeft?, hasReviewed: Bool) -> [Left] {
        guard let left else { return [] }
        func line(_ scope: ReviewScope?, _ count: FilesLeft.Count) -> Left? {
            let place =
                switch scope {
                case .sinceReview: " since your review"
                case .all: " in all changes"
                case nil: ""
                }
            guard count.total > 0 else {
                // With nothing new there's nothing to view, and that's worth saying.
                guard scope == .sinceReview else { return nil }
                let none = "No changes" + place
                return Left(
                    scope: scope, text: "No changes", brief: "No changes", whole: none,
                    full: none, isDone: true)
            }
            let short = count.isDone ? viewedAll : files(count.remaining) + " remaining"
            return Left(
                scope: scope, text: remaining(count) ?? "",
                brief: count.isDone ? "All viewed" : brief(count), whole: some(count) + place,
                full: short + place, isDone: count.isDone)
        }
        let since = left.sinceReview.flatMap { line(.sinceReview, $0) }
        return [since, line(hasReviewed ? .all : nil, left.all)].compactMap(\.self)
    }

    // nil with nothing to view. It says nothing about which comparison it is, so it only goes right
    // beside that name.
    package static func remaining(_ left: FilesLeft.Count) -> String? {
        guard left.total > 0 else { return nil }
        let text = some(left)
        return left.generated == 0 ? text : "\(text), \(left.generated) generated"
    }

    private static let viewedAll = "All files viewed"

    private static func some(_ left: FilesLeft.Count) -> String {
        left.isDone ? viewedAll : part(left) + " remaining"
    }

    private static func part(_ left: FilesLeft.Count) -> String {
        left.remaining < left.total
            ? "\(left.remaining) of \(files(left.total))" : files(left.total)
    }

    private static func brief(_ left: FilesLeft.Count) -> String {
        left.remaining < left.total
            ? "\(left.remaining) of \(left.total) left" : "\(left.remaining) left"
    }

    private static func files(_ number: Int) -> String { count(number, "file") }

    package static let sinceReview = "Since your review"
    package static let allChanges = "All changes"

    package static func hidden(_ shown: FileList.Shown) -> String {
        "Showing \(shown.rows.count) of \(shown.total)"
    }

    // The files your review saw as they are now.
    package static func unchanged(_ shown: FileList.Shown) -> String? {
        guard shown.unchanged > 0 else { return nil }
        let text = "\(count(shown.unchanged, "file")) unchanged"
        return shown.unchangedNotViewed == 0
            ? text : "\(text), \(shown.unchangedNotViewed) not viewed"
    }

    package static func scope(_ comparison: Comparison?, isSince: Bool) -> String {
        guard isSince, let comparison else { return allChanges }
        return comparison.says == .sinceWithoutTarget
            ? "\(sinceReview), without changes from \(clean(comparison.bases.base.branch))"
            : sinceReview
    }

    // Why everything's shown when you asked for what's new, or nil when it isn't so.
    package static func whyAll(_ says: ComparisonSays) -> String? {
        switch says {
        case .versionGone:
            "The version you reviewed isn\u{2019}t available. Showing all changes."
        case .couldntCompare:
            "Couldn\u{2019}t compare with your review. Showing all changes."
        case .since, .sinceWithoutTarget, .noChanges, .noNewCommits, .empty, .all: nil
        }
    }

    // What became of the target. That the changes are the same is only said when nothing was
    // pushed either.
    package static func target(_ comparison: Comparison) -> String? {
        let branch = clean(comparison.bases.base.branch)
        switch comparison.target {
        case .same, .unknown: return nil
        case .rewritten: return "\(branch) was rewritten."
        case .renamed(let from, let sameDiff):
            let text = "Target changed from \(clean(from)) to \(branch)."
            return sameDiff && comparison.says == .noNewCommits
                ? text + " The changes are the same." : text
        }
    }

    // With no file to show: because there's none, or because they're all hidden.
    package static func empty(_ comparison: Comparison, _ shown: FileList.Shown, filter: String)
        -> Page
    {
        if shown.total > 0 {
            let isFiltered = !filter.allSatisfy(\.isWhitespace)
            return Page(title: isFiltered ? "No files found" : viewedAll, way: .showAll)
        }
        switch comparison.says {
        case .noChanges: return Page(title: "No changes since your review", way: .allChanges)
        case .noNewCommits:
            return Page(
                title: "No new commits", detail: target(comparison), way: .reviewChanges)
        case .empty: return Page(title: "This pull request has no changes now")
        case .since, .sinceWithoutTarget:
            return Page(title: "No changes since your review", way: .allChanges)
        case .versionGone, .couldntCompare, .all: return Page(title: "No changes")
        }
    }

    // The one state a file is in, the same in its header and in the list. It never says two.
    package enum ViewedState: Sendable, Hashable {
        case notViewed, viewed
        // It isn't what you viewed any more.
        case updated

        package init(_ viewed: FileList.Viewed) {
            self =
                switch viewed {
                case .no: .notViewed
                case .yes: .viewed
                case .not: .updated
                }
        }

        package var word: String {
            switch self {
            case .notViewed: "Not viewed"
            case .viewed: "Viewed"
            case .updated: "Updated since viewed"
            }
        }
        // Where there's little room.
        package var short: String { self == .updated ? "Updated" : word }
        // What a click on it does.
        package var act: String { self == .viewed ? "Mark as not viewed" : "Mark as viewed" }
    }

    // What happened to a file you viewed before, for the tip.
    package static func why(_ why: FileList.Why, branch: String) -> String {
        let branch = clean(branch)
        return switch why {
        case .changed: "Changed since viewed."
        case .mayHaveChanged:
            "May have changed since viewed. Couldn\u{2019}t tell it apart from \(branch)."
        case .target: "Unchanged since viewed. Only \(branch) changed."
        case .moved: "Same contents, moved."
        case .mode: "Same contents, new file mode."
        }
    }

    // A change that no line shows.
    package static func mode(_ change: ModeChange) -> String {
        switch change.new {
        case .executable: "Now executable"
        case .link: "Now a symbolic link"
        case .submodule: "Now a submodule"
        case .file: change.old == .executable ? "No longer executable" : "Now an ordinary file"
        }
    }

    // A file whose changes since your review couldn't be told apart is shown whole.
    package static func fullDiff(_ state: FileState, branch: String) -> String? {
        switch state {
        case .fullDiff(.notSeparated):
            "Couldn\u{2019}t separate changes from \(clean(branch)). Showing the whole file diff."
        case .fullDiff(.targetChanged): "In this pull request since the target changed."
        case .changed, .noLongerChanged, .unchanged: nil
        }
    }

    // The same for a file that can't show only what changed since you viewed it.
    package static let noUpdate =
        "Couldn\u{2019}t load the update. Showing the whole file diff."

    package static func matches(_ find: FilesFind) -> String {
        if find.text.isEmpty { return "" }
        if let problem = find.problem { return problem }
        if let at = find.at { return "\(at + 1) of \(find.matches.count)" }
        if find.isSearching { return "Searching\u{2026}" }
        if find.matches.isEmpty {
            return find.hasOthers ? "No matches in the files shown" : "No matches"
        }
        return count(find.matches.count, "match", "matches")
    }

    // Said beside the matches, as a file it names can have some too.
    package static func part(_ find: FilesFind) -> String? {
        find.isPart && !find.isSearching ? "Some files couldn\u{2019}t be searched completely" : nil
    }

    // A name that turns the direction of the text round would read as another one.
    private static func clean(_ name: String) -> String { withoutHiddenCharacters(name) }

    private static func count(_ count: Int, _ one: String, _ many: String? = nil) -> String {
        count == 1 ? "1 \(one)" : "\(count) \(many ?? one + "s")"
    }
}
