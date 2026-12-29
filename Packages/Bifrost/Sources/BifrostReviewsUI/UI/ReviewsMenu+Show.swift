// The row menu of the Reviews panel on screen (docs/behaviour/reviews.md, "The panel"). It shows
// the row of now and follows it, as the row menu of a session does (FollowingMenu): each change of
// the rows gives it the items of the row of now, and it closes when the row leaves its tab. A
// choice acts on the row of now (ReviewsPanelModel.choose), and it's the click of the user.
import AppKit
import BifrostFoundation
import BifrostReviews
import BifrostWindows

extension ReviewsMenu {
    package static func rows(
        _ items: [ReviewsMenuItem], of row: ReviewRow? = nil,
        isOn: (ReviewsMenuItem) -> Bool = { _ in true }
    ) -> [MenuRow] {
        items.map { .item(MenuItemSpec(id: $0.rawValue, label: label($0, row), enabled: isOn($0))) }
    }

    // Show the menu of the row of the PR at the placement over the window. The menu follows the
    // row (FollowingMenu). A row that went shows no menu.
    static func show(
        _ pr: PRKey, model: ReviewsPanelModel, at placement: BifrostMenu.Placement,
        in window: NSWindow, menu: BifrostMenu
    ) {
        FollowingMenu.show(
            { [weak model] in model?.menuRows(pr) }, rows: \.self, at: placement, in: window,
            menu: menu,
            onChoose: { [weak model] id, _ in
                guard let model, let item = ReviewsMenuItem(rawValue: id) else { return }
                // Approve writes to GitHub: the choice of the user is its click.
                if item == .approve {
                    model.approve(pr, click: UserClick())
                } else {
                    model.choose(item, for: pr)
                }
            })
    }
}
