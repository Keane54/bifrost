// How many files you still have to view, since your last review and in the whole pull request
// (docs/behaviour/review-window.md, "Files"). Every place that shows a number takes it from here,
// with the name of its comparison, so two of them can't look as if they disagree.

package struct FilesLeft: Sendable, Equatable {
    package struct Count: Sendable, Equatable {
        // The ones you haven't viewed, apart from what a tool wrote.
        package var files = 0
        package var generated = 0
        // Everything that can be viewed, generated or not.
        package var total = 0

        package init(files: Int = 0, generated: Int = 0, total: Int = 0) {
            self.files = files
            self.generated = generated
            self.total = total
        }

        package var remaining: Int { files + generated }
        package var isDone: Bool { remaining == 0 }

        mutating func add(_ part: FileList.Part, isViewed: Bool) {
            total += 1
            if isViewed { return }
            if part == .generated { generated += 1 } else { files += 1 }
        }
    }

    // nil: you haven't reviewed it, or what's changed since isn't known.
    package var sinceReview: Count?
    package var all = Count()

    package init(sinceReview: Count? = nil, all: Count = Count()) {
        self.sinceReview = sinceReview
        self.all = all
    }
}
