import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// The files of a comparison as the review window lists them (docs/behaviour/review-window.md,
// "Files"): the order, what's still to view, and where the next change is.
@Suite("file list")
struct FileListTests {
    private func comparison(
        _ files: [ChangedFile], scope: ReviewScope = .all, changes: [String: [LineChange]] = [:],
        unread: Set<String> = []
    ) throws -> Comparison {
        let head = try #require(CommitID(String(repeating: "a", count: 40)))
        let shown = files.filter { $0.state != .unchanged }.map { file in
            var compared = ComparedFile(
                RawEntry(
                    path: file.path, old: scope == .all ? file.old : "reviewed", new: file.new,
                    oldMode: .file, newMode: .file, changedType: false), [])
            compared.changes = changes[file.path] ?? []
            compared.isRead = !unread.contains(file.path)
            return (file.path, compared)
        }
        return Comparison(
            scope: scope,
            bases: FullBases(
                head: head, tip: head, base: ReviewedBase(branch: "main", mergeBases: [head])),
            files: files, says: scope == .all ? .all : .since, target: .same, from: head.hex,
            shown: Dictionary(uniqueKeysWithValues: shown), unread: unread)
    }

    private func file(
        _ path: String, _ state: FileState = .changed, new: String? = "new",
        generated: String? = nil
    ) -> ChangedFile {
        ChangedFile(path: path, old: "old", new: new, state: state, generated: generated)
    }

    @Test func theReadingOrderIsSourceTestsDocsAndThenGenerated() throws {
        let files = [
            file("package-lock.json", generated: "Lockfile"), file("docs/guide.md"),
            file("src/gone.ts", .noLongerChanged), file("src/item10.ts"), file("src/item2.ts"),
            file("src/item2.test.ts"), file("src/deep/a.ts"), file("Tests/Fixture.swift"),
            file("README.md"),
        ]
        let list = FileList(try comparison(files))
        expectEqual(
            list.shown(viewed: [:]).rows.map(\.path),
            [
                "src/item2.ts", "src/item10.ts", "src/deep/a.ts", "src/item2.test.ts",
                "Tests/Fixture.swift", "README.md", "docs/guide.md", "package-lock.json",
                "src/gone.ts",
            ])
        let byPath = FileList(try comparison(files), order: .path)
        expectEqual(
            byPath.shown(viewed: [:]).rows.map(\.path),
            [
                "README.md", "docs/guide.md", "src/item2.test.ts", "src/item2.ts", "src/item10.ts",
                "src/deep/a.ts", "Tests/Fixture.swift", "package-lock.json", "src/gone.ts",
            ])
    }

    // Whatever hides a file, it's still to do.
    @Test func hidingAFileChangesNoNumber() throws {
        let files = [
            file("a.swift"), file("b.swift"), file("c.lock", generated: "Lockfile"),
            file("gone.swift", .noLongerChanged),
        ]
        let list = FileList(try comparison(files))
        let viewed = ["a.swift": files[0].mark]
        for shown in [
            list.shown(viewed: viewed), list.shown(viewed: viewed, filter: "A SWIFT"),
            list.shown(viewed: viewed, hidesViewed: true),
        ] {
            expectEqual(shown.total, 4)
            expectEqual(shown.toView, .init(files: 1, generated: 1, total: 3))
            expectEqual(shown.allToView, shown.toView)
        }
        expectEqual(list.shown(viewed: viewed, filter: "A SWIFT").rows.map(\.path), ["a.swift"])
        #expect(!list.shown(viewed: viewed, hidesViewed: true).rows.contains { $0.viewed == .yes })
        let staying = list.shown(viewed: viewed, hidesViewed: true, staying: "a.swift")
        expectEqual(staying.rows.first?.path, "a.swift")
    }

    @Test func aMarkHoldsForTheTwoVersionsItWasMadeOn() throws {
        func viewed(_ file: ChangedFile, _ mark: ViewedMark) throws -> FileList.Viewed? {
            FileList(try comparison([file])).shown(viewed: [file.path: mark]).rows.first?.viewed
        }
        try expectEqual(viewed(file("a"), ViewedMark(old: "old", new: "new")), .yes)
        try expectEqual(viewed(file("a"), ViewedMark(old: "old", new: "before")), .not(.changed))
        try expectEqual(viewed(file("a"), ViewedMark(old: "before", new: "new")), .not(.target))
        try expectEqual(
            viewed(
                file("a", .fullDiff(.notSeparated)), ViewedMark(old: "old", new: "before")),
            .not(.mayHaveChanged))
        // The contents are the same, and something else about the file isn't.
        try expectEqual(
            viewed(file("a"), ViewedMark(old: "old", new: "new", oldPath: "b")),
            .not(.moved))
        try expectEqual(
            viewed(file("a"), ViewedMark(old: "old", new: "new", newMode: "100755")),
            .not(.mode))
        // A deleted file has a mark too.
        try expectEqual(viewed(file("a", new: nil), ViewedMark(old: "old", new: nil)), .yes)
    }

    @Test func sinceTheReviewTheUntouchedFilesAreOneNumber() throws {
        let files = [
            file("a"), file("b", .unchanged), file("c", .unchanged), file("d", .noLongerChanged),
        ]
        let list = FileList(try comparison(files, scope: .sinceReview))
        let shown = list.shown(viewed: [
            "a": ViewedMark(old: "old", new: "reviewed"), "b": files[1].mark,
        ])
        // It was viewed in the version your review saw, so all that shows is new since then.
        #expect(shown.rows.map(\.path) == ["a", "d"] && shown.rows[0].viewed == .not(.changed))
        #expect(shown.rows[0].isAllNew)
        // Viewed after the review, there's less to look at than the scope shows.
        let later = list.shown(viewed: ["a": ViewedMark(old: "old", new: "later")])
        #expect(later.rows[0].viewed == .not(.changed) && !later.rows[0].isAllNew)
        #expect(shown.unchanged == 2 && shown.unchangedNotViewed == 1)
        // One of the two untouched files is still to view in the whole pull request.
        expectEqual(shown.toView, .init(files: 1, total: 1))
        expectEqual(shown.allToView, .init(files: 2, total: 3))
    }

    // Since your review it can be there under both names, and in the pull request it's one file.
    @Test func aFileThatMovedIsOneOfAllChanges() throws {
        var moved = file("b")
        moved.oldPath = "a"
        let list = FileList(try comparison([moved, file("a", new: nil)], scope: .sinceReview))
        let shown = list.shown(viewed: [:])
        #expect(shown.toView.files == 2 && shown.allToView.files == 1)
    }

    @Test func theNextFileIsOneYouHaveNotViewed() throws {
        let files = [
            file("a"), file("b"), file("c"), file("d.lock", generated: "Lockfile"),
            file("e", .noLongerChanged),
        ]
        let list = FileList(try comparison(files))
        func next(_ path: String?, _ viewed: [Int]) -> String? {
            list.shown(
                viewed: Dictionary(
                    uniqueKeysWithValues: viewed.map { (files[$0].path, files[$0].mark) })
            ).next(after: path)
        }
        #expect(next(nil, []) == "a" && next("a", [1]) == "c")
        // From the top again, and a generated one only when nothing else is left.
        #expect(next("c", [1, 2]) == "a" && next("b", [0, 1, 2]) == "d.lock")
        #expect(next("d.lock", [0, 1, 2, 3]) == nil)
        let shown = list.shown(viewed: [:])
        #expect(shown.neighbour(1, of: "a") == "b" && shown.neighbour(-1, of: "a") == nil)
        #expect(shown.neighbour(1, of: "e") == nil && shown.neighbour(1, of: nil) == "a")
    }

    // Its changes aren't known, so passing it by would leave something out.
    @Test func theNextChangeStopsAtAFileThatWasNotRead() throws {
        let change = LineChange(old: 5..<6, new: 5..<6)
        let comparison = try comparison(
            [file("a"), file("b"), file("c")], changes: ["a": [change], "c": [change]],
            unread: ["b"])
        let paths = ["a", "b", "c"]
        let here = LinePlace(path: "a", side: .right, line: 5)
        expectEqual(
            comparison.change(1, from: here, in: "a", of: paths),
            FindingPlace(path: "b", line: 1, side: .right))
        let diff = FileDiff(
            old: ["x", "y"], new: ["x", "z"], changes: [LineChange(old: 2..<3, new: 2..<3)])
        expectEqual(
            comparison.change(1, from: here, in: "a", of: paths) { $0 == "b" ? diff : nil },
            FindingPlace(path: "b", line: 2, side: .right))
    }

    @Test func theNextChangeGoesOnInTheNextFile() throws {
        let comparison = try comparison(
            [file("a"), file("b"), file("c")],
            changes: [
                "a": [
                    LineChange(old: 5..<6, new: 5..<8), LineChange(old: 20..<22, new: 22..<22),
                ],
                "c": [LineChange(old: 1..<1, new: 1..<3)],
            ])
        func next(_ step: Int, _ line: Int?, in path: String) -> FindingPlace? {
            comparison.change(
                step, from: line.map { LinePlace(path: path, side: .right, line: $0) }, in: path,
                of: ["a", "b", "c"])
        }
        let first = FindingPlace(path: "a", line: 5, side: .right)
        let gone = FindingPlace(path: "a", line: 20, side: .left)
        let last = FindingPlace(path: "c", line: 1, side: .right)
        #expect(next(1, nil, in: "a") == first && next(1, 1, in: "a") == first)
        // From inside a change it's the one after that.
        #expect(next(1, 7, in: "a") == gone && next(1, 30, in: "a") == last)
        #expect(next(1, nil, in: "b") == last && next(1, 2, in: "c") == nil)
        #expect(next(-1, 2, in: "c") == gone && next(-1, 10, in: "a") == first)
        #expect(next(-1, 5, in: "a") == nil)
    }
}
