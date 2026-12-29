// The Panel menu of a frame (docs/behaviour/menu.md, "The Panel menu"): a Bifrost menu, 208 units
// wide, below the menu button at its right edge. Its rows: the check box Lock, which keeps the
// menu open. A frame has no opacity control. The menu of an Overview also has the check box
// Details above it, and Restore dismissed while something is. When the title bar hasn't room for
// some of the active panel's actions, such as Update and Refresh on a narrow module panel, those
// actions are the first rows, in order, with a line under them. It is not a context menu: a press
// outside closes it and goes on to its view (BifrostMenu.OutsidePress.goesOn).
import AppKit
import BifrostLayout

// The Overview part of the Panel menu.
@MainActor
struct OverviewMenuItems {
    // How many are under Dismissed now.
    let dismissed: () -> Int
    let restore: () -> Void
    // nil when it has no room for them, as with folder tabs.
    let showsDetails: () -> Bool?
    let toggleDetails: () -> Void
}

@MainActor
enum FrameMenu {
    // The width of the menu, in layout units.
    static let width = 208.0

    // The IDs of the rows.
    enum Row: String {
        case restore, details, lock, minimise, close
    }

    // The ID of an action's row: its key after "action:", so a choice finds the same action even
    // when its label has changed since the menu read it.
    static func actionRow(_ key: String) -> String { "action:\(key)" }

    // The key of the action an ID names, or nil for a row that isn't an action's.
    static func actionKey(_ id: String) -> String? {
        let prefix = actionRow("")
        return id.hasPrefix(prefix) ? String(id.dropFirst(prefix.count)) : nil
    }

    // The rows for a frame. overview is nil for another panel, and actions are the actions the
    // title bar hasn't room for, in order.
    static func rows(
        locked: Bool, overview: (dismissed: Int, showsDetails: Bool?)? = nil,
        actions: [ActionLabel] = [], hasButtons: Bool = false
    ) -> [MenuRow] {
        var rows: [MenuRow] = actions.map {
            .item(MenuItemSpec(id: actionRow($0.key), label: $0.text))
        }
        if !rows.isEmpty { rows.append(.separator) }
        if let overview {
            if overview.dismissed > 0 {
                let label = "Restore dismissed (\(overview.dismissed))"
                rows += [.item(MenuItemSpec(id: Row.restore.rawValue, label: label)), .separator]
            }
            if let showsDetails = overview.showsDetails {
                rows.append(
                    .checkbox(
                        MenuItemSpec(id: Row.details.rawValue, label: "Details"),
                        checked: showsDetails))
            }
        }
        rows.append(.checkbox(MenuItemSpec(id: Row.lock.rawValue, label: "Lock"), checked: locked))
        if hasButtons {
            rows += [
                .separator, .item(MenuItemSpec(id: Row.minimise.rawValue, label: "Minimise")),
                .item(MenuItemSpec(id: Row.close.rawValue, label: "Close")),
            ]
        }
        return rows
    }

    // Show the Panel menu of a frame on the menu, below its button or at the pointer. locked
    // gives the lock of the frame now, and setLocked changes it. overview gives the items of an
    // Overview, or nil for another panel, and actions gives the actions the title bar hasn't room
    // for now. After a change, the menu shows the new rows: the check boxes, and the actions as
    // they are then, as a Lock can move them into the menu or out. Choosing an action runs it as it
    // is at the choice and closes the menu, and does nothing when it has left the menu since.
    // minimise and close are for a frame with no buttons for them.
    static func show(
        on menu: BifrostMenu, at place: BifrostMenu.Placement, in window: NSWindow,
        locked: @escaping () -> Bool, setLocked: @escaping (Bool) -> Void,
        overview: OverviewMenuItems?, actions: @escaping () -> [TitleAction] = { [] },
        minimise: (() -> Void)? = nil, close: (() -> Void)? = nil
    ) {
        let rows = {
            Self.rows(
                locked: locked(),
                overview: overview.map { ($0.dismissed(), $0.showsDetails()) },
                actions: actions().map(ActionLabel.init), hasButtons: close != nil)
        }
        menu.show(
            rows(), width: width, at: place, in: window,
            outsidePress: .goesOn,
            onChoose: { [weak menu] id in
                if let key = Self.actionKey(id) {
                    actions().first { $0.key == key }?.run()
                    return
                }
                switch Row(rawValue: id) {
                case .lock:
                    setLocked(!locked())
                    menu?.update(rows())
                case .details:
                    overview?.toggleDetails()
                    menu?.update(rows())
                case .restore: overview?.restore()
                case .minimise: minimise?()
                case .close: close?()
                case nil: break
                }
            })
    }
}
