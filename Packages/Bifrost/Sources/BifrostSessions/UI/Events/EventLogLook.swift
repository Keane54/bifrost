// The sizes, fonts and colours of the Event log panel, all in one place (docs/behaviour/look.md,
// "The rebuilt windows and panels"). The colours and the type are roles of Look, and only what's
// about this panel is here. The sizes are in layout units.
import AppKit
import BifrostLook

@MainActor
package enum EventLogLook {
    // The bar: the menus on one line, the search and the count on the next.
    package static let controlHeight = 24.0
    package static let barGap = 6.0
    package static let menuGap = 16.0
    package static let chevronSize = 8.0
    package static let leastMenu = 34.0
    package static let gap = 8.0
    // The space between the edge of the search and what's in it.
    package static let inset = 4.0
    // Below this height the search and the count make room for the rows, and below this width a
    // menu that leaves nothing out says so in one word.
    package static let shortHeight = 160.0
    package static let narrowBar = 420.0
    // A label of AppKit starts its text this far inside its frame.
    package static let labelInset = 2.0

    package static let rowHeight = 24.0
    package static let markWidth = 16.0
    package static let markSize = 12.0
    // Under an open row.
    package static let lineGap = 4.0
    package static let detailGap = 8.0

    package static let bar = Look.sideBar
    package static let edge = Look.hairline
    package static let rowLine = Look.rowLine
    package static let dim = Look.second
    package static let event = Look.text
    package static let line = Look.strong
    // The table never has the keyboard, so the open row has the quiet stripe.
    package static let open = Look.selectedQuiet
    package static let stripe = Look.accentQuiet
    package static let detail = Look.sideBar

    // A shape as well as a colour. What works again has a tick and needs no colour.
    static func mark(_ mark: LogMark) -> (symbol: String, colour: TokenColour)? {
        switch mark {
        case .none: nil
        case .error: ("xmark.circle.fill", Look.failed)
        case .warning: ("exclamationmark.triangle.fill", Look.needsYou)
        case .over: ("checkmark", Look.second)
        }
    }

    // The sign in front of a row: the shape in its colour, with the cross or the exclamation mark
    // cut out of it.
    static func sign(_ mark: LogMark, metrics: CanvasMetrics, word: String) -> NSImage? {
        guard let (name, colour) = Self.mark(mark) else { return nil }
        let isFilled = name.hasSuffix(".fill")
        return symbol(
            name, size: markSize, colours: isFilled ? [Look.page, colour] : [colour],
            metrics: metrics, word: word)
    }

    static func symbol(
        _ name: String, size: Double, colours: [TokenColour], metrics: CanvasMetrics,
        word: String? = nil
    ) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: word)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: metrics.points(size), weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: colours.map(\.nsColor))))
    }
}

// Where the parts of a row go at a width of the panel. A narrow panel gives the text what it can:
// the session gets less, and then the time goes, which the details still have.
@MainActor
package struct LogColumns {
    package var padding: CGFloat
    // nil when it has no room.
    package var time: CGFloat?
    package var session: CGFloat
    // The start of the mark, and of what comes after it: the session, or the text without one. The
    // values of the details start there too.
    package var mark: CGFloat
    package var text: CGFloat
    package let isNarrow: Bool

    package init(width: CGFloat, metrics: CanvasMetrics) {
        let units = width / metrics.points(1)
        isNarrow = units < 320
        padding = metrics.points(isNarrow ? 8 : 12)
        session = metrics.points(units < 320 ? 72 : units < 480 ? 88 : 144)
        time = isNarrow ? nil : metrics.points(84)
        mark = padding + (time.map { $0 + metrics.points(EventLogLook.gap) } ?? 0)
        text = mark + metrics.points(EventLogLook.markWidth + EventLogLook.gap)
    }
}
