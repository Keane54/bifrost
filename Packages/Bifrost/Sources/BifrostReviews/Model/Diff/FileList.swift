// The files of a comparison as the review window lists them (docs/behaviour/review-window.md,
// "Files"): in which order, what a filter or Hide Viewed leaves out, and how many you still have to
// view. The list and the numbers come from one place, so they can't disagree.
import Foundation

package struct FileList: Sendable, Equatable {
    package enum Order: String, Sendable, CaseIterable {
        // Source, tests, docs, then what a tool wrote.
        case reading
        case path
    }

    package enum Part: Int, Sendable, CaseIterable {
        case source, tests, docs, generated
        // The comparison with your review leaves nothing of it, so it doesn't count.
        case noLongerChanged
    }

    package enum Viewed: Sendable, Equatable {
        case no, yes
        // It has a mark, but for something else than what's there now.
        case not(Why)
    }

    // Why a mark doesn't hold any more.
    package enum Why: Sendable, Equatable {
        case changed
        // What changed couldn't be told from the target's own changes.
        case mayHaveChanged
        // The file is what you viewed. The target's version of it is another, git says it was moved
        // from somewhere else, or its mode changed.
        case target, moved, mode
    }

    package struct Row: Sendable, Equatable {
        package var file: ChangedFile
        package var part: Part
        package var viewed = Viewed.no
        // What's shown of it is just what changed since you viewed it, so there's no smaller part
        // to look at.
        package var isAllNew = false
        package var added = 0
        package var removed = 0
        package var path: String { file.path }
        // Only these count, and only these can be marked.
        package var counts: Bool { part != .noLongerChanged }
    }

    package struct Shown: Sendable, Equatable {
        // What the list and the code show, in their order.
        package var rows: [Row] = []
        // All of them, whatever the filter and Hide Viewed leave out.
        package var total = 0
        // What's still to view in this comparison, and in the whole pull request. Nothing you do
        // to the list changes them.
        package var toView = FilesLeft.Count()
        package var allToView = FilesLeft.Count()
        // Files nobody has touched since your review. They have no row.
        package var unchanged = 0
        package var unchangedNotViewed = 0

        package init() {}

        // The file to view after this one, from the top again after the last. The generated ones
        // come once the rest is done.
        package func next(after path: String?) -> String? {
            let start = path.flatMap(index).map { $0 + 1 } ?? 0
            let round = (rows[start...] + rows[..<start]).filter {
                $0.path != path && $0.viewed != .yes && $0.counts
            }
            return (round.first { $0.part != .generated } ?? round.first)?.path
        }

        // The file before or after this one, or nil at the end.
        package func neighbour(_ step: Int, of path: String?) -> String? {
            guard let at = path.flatMap(index) else { return rows.first?.path }
            return rows.indices.contains(at + step) ? rows[at + step].path : nil
        }

        private func index(_ path: String) -> Int? { rows.firstIndex { $0.path == path } }
    }

    private let rows: [Row]
    private let unchanged: [ChangedFile]
    private let movedFrom: Set<String>
    // The left side of each file in this scope.
    private let before: [String: String]

    package init(_ comparison: Comparison, order: Order = .reading) {
        var rows: [Row] = []
        for file in comparison.files {
            guard let part = Part(file) else { continue }
            let changes = comparison.shown[file.path]?.changes ?? []
            rows.append(
                Row(
                    file: file, part: part, added: changes.reduce(0) { $0 + $1.new.count },
                    removed: changes.reduce(0) { $0 + $1.old.count }))
        }
        self.rows = rows.map { (row: $0, parts: $0.path.split(separator: "/")) }
            .sorted { left, right in
                let (one, two) = (left.row.part.place(order), right.row.part.place(order))
                return one == two ? Self.isBefore(left.parts, right.parts) : one < two
            }.map(\.row)
        unchanged = comparison.files.filter { $0.state == .unchanged }
        movedFrom = Set(
            comparison.files.filter { $0.state != .noLongerChanged }.compactMap(\.oldPath))
        before =
            comparison.scope == .sinceReview ? comparison.shown.compactMapValues(\.old) : [:]
    }

    // staying: a viewed file that Hide Viewed leaves in place, as you're still at it.
    package func shown(
        viewed: [String: ViewedMark], filter: String = "", hidesViewed: Bool = false,
        staying: String? = nil
    ) -> Shown {
        var shown = Shown()
        let words = filter.split(whereSeparator: \.isWhitespace)
        shown.total = rows.count
        for var row in rows {
            row.viewed = Self.viewed(row.file, viewed[row.path])
            row.isAllNew = before[row.path].map { viewed[row.path]?.new == $0 } ?? false
            let isViewed = row.viewed == .yes
            if row.counts { shown.toView.add(row.part, isViewed: isViewed) }
            // The old name of a file that moved has a row, but the pull request has it only once.
            if row.counts, row.file.new != nil || !movedFrom.contains(row.path) {
                shown.allToView.add(row.part, isViewed: isViewed)
            }
            let isHidden = hidesViewed && row.viewed == .yes && row.path != staying
            if !isHidden, words.allSatisfy({ row.path.localizedCaseInsensitiveContains($0) }) {
                shown.rows.append(row)
            }
        }
        shown.unchanged = unchanged.count
        for file in unchanged {
            let isViewed = file.mark == viewed[file.path]
            if !isViewed { shown.unchangedNotViewed += 1 }
            shown.allToView.add(file.generated == nil ? .source : .generated, isViewed: isViewed)
        }
        return shown
    }

    private static func viewed(_ file: ChangedFile, _ mark: ViewedMark?) -> Viewed {
        guard let mark else { return .no }
        if mark == file.mark { return .yes }
        if mark.new == file.new {
            if mark.old != file.old { return .not(.target) }
            return .not(mark.oldPath == file.oldPath ? .mode : .moved)
        }
        return .not(file.state == .fullDiff(.notSeparated) ? .mayHaveChanged : .changed)
    }

    // A folder's own files come before its folders, and a number in a name counts as a number.
    private static func isBefore(_ left: [Substring], _ right: [Substring]) -> Bool {
        for (first, second) in zip(left.dropLast(), right.dropLast()) where first != second {
            return first.localizedStandardCompare(second) == .orderedAscending
        }
        if left.count != right.count { return left.count < right.count }
        return (left.last ?? "").localizedStandardCompare(right.last ?? "") == .orderedAscending
    }
}

extension FileList.Part {
    // nil for a file that nobody has touched since your review.
    fileprivate init?(_ file: ChangedFile) {
        switch file.state {
        case .unchanged: return nil
        case .noLongerChanged: self = .noLongerChanged
        case .changed, .fullDiff:
            if file.generated != nil {
                self = .generated
            } else if Self.isTest(file.path) {
                self = .tests
            } else {
                self = Self.isDoc(file.path) ? .docs : .source
            }
        }
    }

    // By path, only what a tool wrote and what doesn't count still go last.
    fileprivate func place(_ order: FileList.Order) -> Int {
        order == .path && rawValue < Self.generated.rawValue ? 0 : rawValue
    }

    private static let testFolders: Set = [
        "test", "tests", "spec", "specs", "__tests__", "testdata", "fixtures",
    ]

    private static func isTest(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        let isInTests = parts.dropLast().contains {
            testFolders.contains($0.lowercased()) || $0.hasSuffix("Tests")
        }
        let stem = parts.last?.split(separator: ".").dropLast().joined(separator: ".") ?? ""
        return isInTests || stem.hasPrefix("test_")
            || ["Tests", "Test", ".test", ".spec", "_test", "_spec"].contains {
                stem.hasSuffix($0)
            }
    }

    private static func isDoc(_ path: String) -> Bool {
        let parts = path.lowercased().split(separator: "/")
        let ending = parts.last?.split(separator: ".").last ?? ""
        return ["md", "mdx", "rst", "adoc", "txt"].contains(ending)
            || parts.dropLast().contains { $0 == "docs" || $0 == "doc" }
    }
}

extension Comparison {
    // The first line of the change before or after a place, in the files given and in their order,
    // or nil at the end. Without a place, it's from the top of the file. A change with nothing new
    // is its old line. A file git was too slow for has its changes only once it's loaded, and until
    // then the step stops at its first line rather than passing it by.
    package func change(
        _ step: Int, from place: LinePlace?, in path: String?, of paths: [String],
        loaded: (String) -> FileDiff? = { _ in nil }
    ) -> FindingPlace? {
        guard let start = path.flatMap({ paths.firstIndex(of: $0) }) else { return nil }
        func isLeft(_ path: String) -> Bool { shown[path]?.isRead == false }
        func all(_ path: String) -> [LineChange] {
            (isLeft(path) ? loaded(path)?.changes : shown[path]?.changes) ?? []
        }
        let here = all(paths[start])
        let next = Self.index(step, from: place, in: here)
        if here.indices.contains(next) { return Self.first(here[next], paths[start]) }
        var at = start + step
        while paths.indices.contains(at) {
            let changes = all(paths[at])
            if let change = step > 0 ? changes.first : changes.last {
                return Self.first(change, paths[at])
            }
            if isLeft(paths[at]), loaded(paths[at]) == nil {
                let isGone = files.first { $0.path == paths[at] }?.new == nil
                return FindingPlace(path: paths[at], line: 1, side: isGone ? .left : .right)
            }
            at += step
        }
        return nil
    }

    private static func index(
        _ step: Int, from place: LinePlace?, in changes: [LineChange]
    ) -> Int {
        guard let place else { return step > 0 ? 0 : -1 }
        func side(_ change: LineChange) -> Range<Int> {
            place.side == .left ? change.old : change.new
        }
        if let at = changes.firstIndex(where: { side($0).contains(place.line) }) {
            return at + step
        }
        let below =
            changes.firstIndex { side($0).lowerBound > place.line } ?? changes.endIndex
        return step > 0 ? below : below - 1
    }

    private static func first(_ change: LineChange, _ path: String) -> FindingPlace {
        change.new.isEmpty
            ? FindingPlace(path: path, line: change.old.lowerBound, side: .left)
            : FindingPlace(path: path, line: change.new.lowerBound, side: .right)
    }
}
