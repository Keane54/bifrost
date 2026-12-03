// How the main window arranges its content: today's free panels on the canvas, or the Fixed
// layout's three set columns (docs/specs/2026-11-20-fixed-layout.md). It lives in ui-state.json,
// much as Display mode lives in window-state.json, and a switch never touches the panel layout.
public enum LayoutMode: String, Sendable, CaseIterable, Codable {
    case panels, fixed
}
