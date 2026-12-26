// Where you are in Settings, and the way back (docs/behaviour/settings.md, "Links and
// Back"). The window and its pages read it, and nothing here knows how either looks.
//
// A link, a search result and a "Needs" line all lead to one row: they end the search, open what
// the row is folded into and mark it. Back returns to what you left, a page, a search or another
// part of Bifrost, and that part is never closed or changed meanwhile, so nothing in it is lost.
// Picking a page in the sidebar is a new start, so Back goes then.
import BifrostFoundation
import Foundation
import Observation

// What a link was opened from, outside Settings.
package struct SettingsOrigin {
    // As Back names it, for example "stock-sync #64".
    package var title: String
    package var goBack: @MainActor () -> Void

    package init(title: String, goBack: @escaping @MainActor () -> Void) {
        self.title = title
        self.goBack = goBack
    }
}

@MainActor
@Observable
package final class SettingsNavigator {
    private enum Step {
        case inside(Place)
        case outside(SettingsOrigin)
    }

    private struct Place {
        var page: SettingsPage
        var query: String
        var listed: Set<SettingsEntry.Lead>?
        var choice: SettingsEntry.Lead?
        // The row that had the link.
        var row: SettingsTarget?
    }

    // The page that shows. During a search it's the one the search started on.
    package private(set) var page: SettingsPage {
        didSet { if page != oldValue { remember(page) } }
    }
    // The row that a link led to, until you go somewhere else.
    package private(set) var marked: SettingsTarget?
    // Goes up with each link, so a second link to the same row scrolls there again.
    package private(set) var arrivals = 0
    package private(set) var query = ""
    // The rows of the list of what isn't on its default, while that's in the place of the page. A
    // row stays until you leave the list, so a Reset never moves another one under the pointer.
    private var listed: Set<SettingsEntry.Lead>?
    // The result that Return opens, once somebody moved off the first.
    private var choice: SettingsEntry.Lead?

    private var steps: [Step] = []
    @ObservationIgnored private let remember: @MainActor (SettingsPage) -> Void
    // Opens what the target is folded into, such as the details of a module. The model sets it.
    @ObservationIgnored package var unfold: @MainActor (SettingsTarget) -> Void = { _ in }
    // What the search looks at. It reads observed values, so the results follow them.
    @ObservationIgnored package var entries: @MainActor () -> [SettingsEntry] = { [] }
    // Changed settings, together with the rows it's given.
    @ObservationIgnored package var changes:
        @MainActor (Set<SettingsEntry.Lead>) -> [SettingsEntry] = { _ in [] }

    package init(
        page: SettingsPage = .general,
        remember: @escaping @MainActor (SettingsPage) -> Void = { _ in }
    ) {
        self.page = page
        self.remember = remember
    }

    // The matches, the best first, or the changed rows, or nil when the page shows.
    package var results: [SettingsEntry]? {
        if !isSearching { return listed.map { changes($0) } }
        return SettingsFinder.results(query, in: entries())
    }

    package var isSearching: Bool { !query.trimmed().isEmpty }

    // A search goes over the list, which is there again after it.
    package var listsChanges: Bool { listed != nil }

    package func chosen(in results: [SettingsEntry]) -> SettingsEntry? {
        results.first { $0.lead == choice } ?? results.first
    }

    // Down and Up in the search field.
    package func moveChoice(by step: Int) {
        guard let results, let chosen = chosen(in: results),
            let index = results.firstIndex(of: chosen), results.indices.contains(index + step)
        else { return }
        choice = results[index + step].lead
    }

    // What Back says, or nil when there's nowhere to go back to.
    package var backTitle: String? {
        switch steps.last {
        case .outside(let origin): origin.title
        case .inside(let place) where !place.query.trimmed().isEmpty:
            "\"\(place.query.trimmed())\""
        case .inside(let place) where place.listed != nil: Self.changesTitle
        case .inside(let place): place.page.title
        case nil: nil
        }
    }

    package static let changesTitle = "Changed"

    // MARK: - Going somewhere

    // The button at the foot of the sidebar.
    package func listChanges() {
        steps = []
        show(page)
        listed = Set(changes([]).map(\.lead))
    }

    // A page picked in the sidebar.
    package func pick(_ page: SettingsPage) {
        steps = []
        show(page)
    }

    package func search(_ text: String) {
        guard text != query else { return }
        query = text
        choice = nil
        marked = nil
    }

    // Settings opened from outside, at a page or a row. With no origin there's no Back, as there's
    // nothing to go back to but the window behind.
    package func open(_ target: SettingsTarget, from origin: SettingsOrigin? = nil) {
        steps = origin.map { [.outside($0)] } ?? []
        arrive(target)
    }

    // A link inside Settings: a search result, or what a row needs. row: the row that has the link,
    // which Back goes to, as the two can be far apart on one page.
    package func follow(_ target: SettingsTarget, from row: SettingsTarget? = nil) {
        steps.append(
            .inside(Place(page: page, query: query, listed: listed, choice: choice, row: row)))
        arrive(target)
    }

    // A row that the close stopped at, or something in it. Back stays what it was.
    package func reveal(_ row: SettingsRow, item: String? = nil) {
        arrive(SettingsTarget(row, item: item))
    }

    package func back() {
        switch steps.popLast() {
        case .inside(let place):
            if let row = place.row, place.query.trimmed().isEmpty, place.listed == nil {
                arrive(row)
                return
            }
            show(place.page)
            query = place.query
            listed = place.listed
            choice = place.choice
        case .outside(let origin):
            marked = nil
            origin.goBack()
        case nil: break
        }
    }

    // The window closed. What you typed and where you were stay, but Back would lead to something
    // you've long left.
    package func closed() {
        steps = []
        marked = nil
        query = ""
        listed = nil
        choice = nil
    }

    private func show(_ page: SettingsPage) {
        query = ""
        listed = nil
        choice = nil
        marked = nil
        self.page = page
    }

    private func arrive(_ target: SettingsTarget) {
        show(target.page)
        guard target.row != nil else { return }
        unfold(target)
        marked = target
        arrivals += 1
    }
}

// The page that Settings opens on again. It's a choice of this Mac and not a setting, so it isn't
// in the settings file, and a test home keeps none.
package enum RememberedPage {
    package static let key = "settings-page"

    package static func read(_ defaults: UserDefaults?) -> SettingsPage {
        defaults?.string(forKey: key).flatMap(SettingsPage.init) ?? .general
    }

    package static func write(_ page: SettingsPage, _ defaults: UserDefaults?) {
        defaults?.set(page.rawValue, forKey: key)
    }
}
