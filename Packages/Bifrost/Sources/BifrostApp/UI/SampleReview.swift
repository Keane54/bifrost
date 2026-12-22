#if DEBUG
// Made-up changes for the review window of a Debug build, until it can read real ones. The list
// beside them is the real one.
import BifrostReviews
import BifrostWindows
import Foundation

@MainActor
enum SampleReview {
    struct NotThere: Error {}

    static func fill(_ links: ReviewPageLinks) {
        links.now = { pr in
            guard let head = CommitID(String(repeating: "a", count: 40)),
                let tip = CommitID(String(repeating: "b", count: 40))
            else { throw NotThere() }
            return PRNow(key: pr, head: head, target: "main", tip: tip)
        }
        links.compare = { now, scope in
            Comparison(
                scope: scope,
                bases: FullBases(
                    head: now.head, tip: now.tip,
                    base: ReviewedBase(branch: now.target, mergeBases: [now.tip])),
                files: paths.map {
                    ChangedFile(
                        path: $0, old: String(repeating: "c", count: 40),
                        new: String(repeating: "d", count: 40))
                }, says: .all, target: .same)
        }
        links.diff = { file, _ in
            guard file.path != unloaded else { throw NotThere() }
            let old = (1...40).map { "let sample\($0) = \($0)" }
            var new = old
            new[9] = "let sample10 = 100"
            new.insert("let added = true", at: 10)
            let changes = [LineChange(old: 10..<11, new: 10..<12)]
            guard let diff = FileDiff(old: old, new: new, changes: changes) else {
                throw NotThere()
            }
            return diff
        }
    }

    private static let unloaded = "Sample/Unavailable.swift"
    private static let paths = ["Sample/First.swift", unloaded] + (2...12).map {
        "Sample/File\($0).swift"
    }
}
#endif
