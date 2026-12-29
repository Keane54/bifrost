// The labels of the General rows (docs/behaviour/settings.md, "Where each row lives").
import BifrostTestSupport
import Testing

@testable import BifrostSettings

@Suite("the labels of the General rows")
struct SettingsRowsTests {
    // The labels in the order of the rows in Settings > General. A change of a label is a
    // change that the user sees.
    @Test func eachGeneralRowHasItsExactLabel() {
        expectEqual(
            GeneralRow.allCases.map(\.rawValue),
            [
                "Terminal app", #"Default app for "Open project""#, "Escalation time",
                "Row flash", "macOS notification", "Sound for red alerts", "Start at login",
                "Account usage from Anthropic", "Poll interval", "Snap distance",
                "Panel transparency", "Animated background", "Interface scale", "Terminal font",
                "Display mode", "Layout", "Style", "Position", "Size", "Introduction",
            ])
    }
}
