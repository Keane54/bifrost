// A button with words for one action of a session, in the header of a chat in Fixed mode
// (docs/behaviour/window.md, "Fixed mode").
import BifrostSessions

// Its label for accessibility, its tooltip, its state, the reason of a button that is off (the hint
// for accessibility) and the warning colour of Hand over.
package struct ActionButtonItem: Identifiable, Equatable {
    package var action: ActionID
    package var label: String
    package var tip: String
    package var enabled: Bool
    package var hint: String?
    package var warn: Bool
    package var id: ActionID { action }

    // The button of the action for the row, with the context of the runner now.
    package static func of(
        _ action: ActionID, _ row: SessionRow, _ ctx: ActionContext
    ) -> ActionButtonItem {
        let state = ActionModel.state(action, row, ctx)
        return ActionButtonItem(
            action: action, label: action.label, tip: ActionModel.buttonTip(action, state),
            enabled: state.enabled, hint: state.enabled ? nil : state.reason,
            warn: action == .handOver && ActionModel.handOverWarning(row))
    }
}
