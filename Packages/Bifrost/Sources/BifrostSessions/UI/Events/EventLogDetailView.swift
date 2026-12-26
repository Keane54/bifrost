// What an open row of the Event log shows under it (LogDetail): each line with its label, then the
// buttons. The view keeps its parts while the entry says the same, so new entries above it never
// take a click away.
import AppKit
import BifrostFoundation
import BifrostLook

// Where the panel leads. The shell sets them, and a test only the ones it needs.
@MainActor
package struct EventLogLinks {
    // Whether the thing is still there to open, and the open.
    package var canOpen: (LogSubject) -> Bool
    package var open: (LogSubject) -> Void
    // One row of Settings by its label.
    package var openSetting: (String) -> Void
    // Live details in Settings, for a log with no events.
    package var openLiveDetails: () -> Void
    // Asks first, then empties the log.
    package var clear: () -> Void

    package init(
        canOpen: @escaping (LogSubject) -> Bool = { _ in false },
        open: @escaping (LogSubject) -> Void = { _ in },
        openSetting: @escaping (String) -> Void = { _ in },
        openLiveDetails: @escaping () -> Void = {}, clear: @escaping () -> Void = {}
    ) {
        self.canOpen = canOpen
        self.open = open
        self.openSetting = openSetting
        self.openLiveDetails = openLiveDetails
        self.clear = clear
    }
}

// One button of the details. The titles are the words of the panel.
package enum LogAction: Equatable, Sendable {
    case go(LogSubject, String)
    case setting(String)
    case around, copy

    package var title: String {
        switch self {
        case .go(_, let label): "Go to \(label)"
        case .setting: "Open in Settings"
        case .around: "Show around this time"
        case .copy: "Copy"
        }
    }
}

@MainActor
package final class EventLogDetailView: NSView {
    package private(set) var detail: LogDetail?
    package private(set) var actions: [LogAction] = []
    package private(set) var buttons: [LookButton] = []
    package var onAction: (LogAction) -> Void = { _ in }
    private var labels: [NSTextField] = []
    private var texts: [NSTextField] = []
    private var metrics = CanvasMetrics(interfaceScale: 100)
    // Whether the row above says the first line in full at a width.
    private var isInRow: (CGFloat) -> Bool = { _ in false }

    override package var isFlipped: Bool { true }

    package func show(
        _ new: LogDetail, actions: [LogAction], metrics: CanvasMetrics,
        isInRow: @escaping (CGFloat) -> Bool = { _ in false }
    ) {
        self.isInRow = isInRow
        guard new != detail || actions != self.actions || metrics != self.metrics else { return }
        (detail, self.actions, self.metrics) = (new, actions, metrics)
        subviews.forEach { $0.removeFromSuperview() }
        labels = new.lines.map {
            Self.text($0.label ?? "", Fonts.look(.second, metrics: metrics), Look.second)
        }
        texts = new.lines.map { line in
            let (role, colour) = Self.look(line.kind)
            return Self.text(line.text, Fonts.look(role, metrics: metrics), colour)
        }
        buttons = actions.enumerated().map { index, action in
            let button = LookButton(
                action.title, small: true, target: self, action: #selector(pressed(_:)))
            button.metrics = metrics
            button.tag = index
            button.refusesFirstResponder = true
            button.lineBreakMode = .byTruncatingMiddle
            return button
        }
        (labels + texts + buttons).forEach(addSubview)
        needsLayout = true
    }

    // Sentences are in the system font, and what another program said is in the font of code. The
    // facts are smaller, as they're for whoever looks further.
    private static func look(_ kind: LogDetail.Line.Kind) -> (Look.Role, TokenColour) {
        switch kind {
        case .title: (.name, Look.strong)
        case .sentence: (.note, Look.text)
        case .fact: (.second, Look.text)
        case .said: (.code, Look.text)
        }
    }

    private static func text(
        _ value: String, _ font: NSFont, _ colour: TokenColour
    ) -> NSTextField {
        let text = NSTextField(wrappingLabelWithString: value)
        text.font = font
        text.textColor = colour.nsColor
        text.isSelectable = false
        text.refusesFirstResponder = true
        return text
    }

    @objc private func pressed(_ button: NSButton) {
        guard actions.indices.contains(button.tag) else { return }
        onAction(actions[button.tag])
    }

    // The height it needs at a width. The same steps put the parts in place.
    package func height(width: CGFloat) -> CGFloat { place(width: width, set: false) }

    override package func layout() {
        super.layout()
        _ = place(width: bounds.width, set: true)
    }

    // The labels are under the time and the values under the text of the row. A narrow panel has
    // each label above its value.
    private func place(width: CGFloat, set: Bool) -> CGFloat {
        let columns = LogColumns(width: width, metrics: metrics)
        let (padding, inset) = (columns.padding, EventLogLook.labelInset)
        let gap = metrics.points(EventLogLook.gap)
        let lineGap = metrics.points(EventLogLook.lineGap)
        let start = columns.isNarrow ? padding : columns.text
        let room = max(1, min(width - padding - start, metrics.points(620)))
        let isInRow = isInRow(width)
        var y = metrics.points(EventLogLook.detailGap)
        for (label, text) in zip(labels, texts) {
            let isTitle = label.stringValue.isEmpty
            if set, isTitle { text.isHidden = isInRow }
            if isTitle, isInRow { continue }
            let labelHeight = label.intrinsicContentSize.height.rounded(.up)
            if columns.isNarrow, !isTitle {
                if set {
                    label.frame = NSRect(
                        x: padding - inset, y: y, width: room + 2 * inset, height: labelHeight)
                }
                y += labelHeight
            }
            let fit = text.sizeThatFits(
                NSSize(width: room + 2 * inset, height: .greatestFiniteMagnitude))
            let height = fit.height.rounded(.up)
            if set {
                text.frame = NSRect(
                    x: start - inset, y: y, width: room + 2 * inset, height: height)
                if !columns.isNarrow {
                    // On the first line of its value.
                    let down = text.firstBaselineOffsetFromTop - label.firstBaselineOffsetFromTop
                    label.frame = NSRect(
                        x: padding - inset, y: y + down,
                        width: start - padding - gap + 2 * inset, height: labelHeight)
                }
            }
            y += height + lineGap
        }
        // The buttons go on to a next line when they don't fit on one.
        y += lineGap
        let most = max(1, width - padding - start)
        var x = start
        for button in buttons {
            let size = button.intrinsicContentSize
            let own = min(size.width.rounded(.up), most)
            if x > start && x + own > width - padding { (x, y) = (start, y + size.height + gap) }
            if set { button.frame = NSRect(x: x, y: y, width: own, height: size.height) }
            x += own + gap
        }
        let last = buttons.last?.intrinsicContentSize.height ?? 0
        return y + last + metrics.points(EventLogLook.detailGap + 4)
    }
}
