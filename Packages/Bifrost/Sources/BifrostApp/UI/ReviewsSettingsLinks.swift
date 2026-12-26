// What Settings > Pull requests shows of Reviews (docs/behaviour/reviews.md, "Settings > Pull
// requests"), as the plain values and calls of its rows, so Settings doesn't need Reviews itself.
import BifrostReviews
import BifrostSettings

extension SavedCopyRow {
    init(_ copy: SavedCopy) {
        self.init(
            id: copy.id, title: copy.title, why: copy.why, shown: copy.shown,
            hasFolder: copy.folder != nil)
    }
}

extension ExplainLinks {
    // The card and Settings share the store, so a repository you take off the list there asks
    // again at once.
    init(_ store: ExplainStore) {
        self.init(
            always: { store.choices.always.sorted() },
            remove: { store.choices.always.remove($0) })
    }
}
