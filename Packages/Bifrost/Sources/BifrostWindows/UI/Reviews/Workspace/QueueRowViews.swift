// The rows, the headings and the foot of the queue, and the rows of the table of all pull requests
// (docs/behaviour/review-window.md, "The list"). A row's height is worked out from its text, so the
// table never has to lay out one that's out of sight.
import AppKit
import BifrostLook
import BifrostReviews
import BifrostSessions
import SwiftUI

// The measurements of the queue, in points.
@MainActor
enum QueueLook {
    static let style = PanelStyle(metrics: CanvasMetrics(interfaceScale: 100), transparency: 0)
    static let heading: CGFloat = 32
    static let smallHeading: CGFloat = 30
    static let above: CGFloat = 7
    static let below: CGFloat = 8
    static let left: CGFloat = 18
    static let right: CGFloat = 10
    static let step: CGFloat = 67
    static let gap: CGFloat = 8
    static let badge: CGFloat = 14
    static let titleLine: CGFloat = 17
    static let whyLine: CGFloat = 16
    static let lastLine: CGFloat = 15
    static let between: CGFloat = 2
    static let tableLine: CGFloat = 18
    static let marker: CGFloat = 7
    static let separator = " \u{00b7} "
    // The dot has less room around it than two whole characters. Tracking comes after a character
    // and the dot is in the middle of its own, so it takes three numbers to have it in the middle.
    static let separatorTracking = [-4.0, -0.4, -2.2]
    static let tracking = Look.Role.name.tracking

    static func font(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> Font {
        style.font(role, weight: weight)
    }
}

// How wide a text is. The same ones come back at every look at the list, so they're kept.
@MainActor
enum TextWidth {
    private struct Key: Hashable {
        var text: String
        var isMedium: Bool
    }

    private static var known: [Key: CGFloat] = [:]
    private static let regular = Fonts.look(.name)
    private static let medium = Fonts.look(.name, weight: .medium)

    static func of(_ text: String, isMedium: Bool = false) -> CGFloat {
        let key = Key(text: text, isMedium: isMedium)
        if let width = known[key] { return width }
        let font = isMedium ? medium : regular
        let width = (text as NSString).size(withAttributes: attributes(font)).width.rounded(.up)
        if known.count > 4000 { known = [:] }
        known[key] = width
        return width
    }

    static var separator: CGFloat {
        QueueLook.separatorTracking.reduce(of(QueueLook.separator)) {
            $0 + $1 - QueueLook.tracking
        }
    }

    private static func attributes(_ font: NSFont) -> [NSAttributedString.Key: Any] {
        [.font: font, .kern: QueueLook.tracking]
    }

    // How many lines the text takes in the width.
    static func lines(_ text: String, isMedium: Bool = false, in width: CGFloat) -> Int {
        guard of(text, isMedium: isMedium) > width else { return 1 }
        let font = isMedium ? medium : regular
        let box = (text as NSString).boundingRect(
            with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: attributes(font))
        let line = ("X" as NSString).boundingRect(
            with: NSSize(width: 100, height: 100), options: [.usesLineFragmentOrigin],
            attributes: [.font: font])
        return max(2, Int((box.height / line.height).rounded()))
    }
}

// MARK: - A row of the queue

struct QueueRowShape: Hashable {
    let row: QueueRow
    let titleLines: Int
    // How many of the reasons are there. The rest is "+2".
    let reasons: Int
    let height: CGFloat

    @MainActor
    init(_ row: QueueRow, width: CGFloat) {
        self.row = row
        let front =
            row.step != nil
            ? QueueLook.step + QueueLook.gap
            : row.wait == nil ? QueueLook.badge + QueueLook.gap : 0
        let room = width - QueueLook.left - QueueLook.right - front
        let isLong = TextWidth.of(row.title, isMedium: row.isNew) > room
        titleLines = isLong ? 2 : 1
        reasons = QueueRow.fitting(
            row.reasons.map { TextWidth.of($0.inQueue) }, gap: TextWidth.separator,
            more: TextWidth.of("+9"), in: room)
        height =
            QueueLook.above + CGFloat(titleLines) * QueueLook.titleLine
            + (row.reasons.isEmpty ? 0 : QueueLook.between + QueueLook.whyLine)
            + QueueLook.between + QueueLook.lastLine + QueueLook.below + 1
    }
}

struct QueueRowView: View {
    let shape: QueueRowShape

    var body: some View {
        let row = shape.row
        let titleHeight = CGFloat(shape.titleLines) * QueueLook.titleLine
        HStack(alignment: .top, spacing: QueueLook.gap) {
            if let step = row.step {
                StepWord(step: step, row: row)
                    .frame(width: QueueLook.step, alignment: .leading)
            } else if row.wait == nil {
                PRBadgeIcon(badge: row.badge).frame(height: QueueLook.titleLine)
            }
            VStack(alignment: .leading, spacing: QueueLook.between) {
                Text(row.title)
                    .font(QueueLook.font(.name, row.isNew ? .medium : nil))
                    .foregroundStyle(RowTitle.colour(row))
                    .lineLimit(shape.titleLines)
                    .lineHeight(.exact(points: QueueLook.titleLine))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: titleHeight, alignment: .top)
                if !row.reasons.isEmpty {
                    Text(ReasonText.make(row.reasons, shown: shape.reasons) { $0.inQueue })
                        .font(QueueLook.font(.name))
                        .lineLimit(1)
                        .frame(height: QueueLook.whyLine)
                }
                last(row).frame(height: QueueLook.lastLine)
            }
        }
        .tracking(QueueLook.tracking)
        .padding(.leading, QueueLook.left)
        .padding(.trailing, QueueLook.right)
        .padding(.top, QueueLook.above)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if row.isNew { NewSquare(size: QueueLook.marker).offset(x: 6, y: 12) }
        }
        .help(row.tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    // The author gives way first and then the repository. The number and the age always stay.
    private func last(_ row: QueueRow) -> some View {
        HStack(spacing: QueueLook.gap) {
            if !row.author.isEmpty { Text(row.author).lineLimit(1) }
            HStack(spacing: 6) {
                Text(row.repo).lineLimit(1)
                Text(row.number).fixedSize()
            }
            .layoutPriority(1)
            if let unsent = row.unsent { UnsentMark(unsent: unsent) }
            Spacer(minLength: 0)
            if row.isWorking { WorkingMark() }
            Text(row.age).monospacedDigit().fixedSize()
        }
        .font(QueueLook.font(.second))
        .foregroundStyle(Look.second.color)
    }
}

struct StepWord: View {
    let step: String
    let row: QueueRow

    var body: some View {
        Text(step)
            .font(QueueLook.font(.name, .semibold))
            .foregroundStyle(colour.color)
            .lineLimit(1)
            .fixedSize()
            .frame(height: QueueLook.titleLine)
    }

    private var colour: TokenColour {
        row.isBad ? Look.failed : row.isReady ? Look.passed : Look.text
    }
}

@MainActor
enum RowTitle {
    static func colour(_ row: QueueRow) -> Color {
        (row.isNew || row.isOpen ? Look.strong : Look.text).color
    }
}

// New since you last had it open. It has a place of its own, so it works without its colour too.
struct NewSquare: View {
    var size: CGFloat = 6

    var body: some View {
        Rectangle().fill(Look.new.color).frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct WorkingMark: View {
    var body: some View {
        Image(systemName: "gearshape.arrow.triangle.2.circlepath").imageScale(.small)
            .help("Agent working")
    }
}

private struct UnsentMark: View {
    let unsent: QueueRow.Unsent

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "pencil").fontWeight(.bold)
            if unsent.ready > 0 { Text("\(unsent.ready)") }
        }
        .fixedSize()
        .help(unsent.tip)
    }
}

@MainActor
enum ReasonText {
    // Only the space after the dot lets a line end there.
    static let separator = "\u{00a0}\u{00b7} "

    static func make(
        _ reasons: [QueueRow.Reason], shown: Int, text: (QueueRow.Reason) -> String
    ) -> AttributedString {
        var all = AttributedString()
        func addSeparator() {
            for (character, tracking) in zip(separator, QueueLook.separatorTracking) {
                var part = AttributedString(String(character))
                part.foregroundColor = Look.second.color
                part.tracking = tracking
                all += part
            }
        }
        func add(_ text: String, _ colour: TokenColour) {
            var part = AttributedString(text)
            part.foregroundColor = colour.color
            all += part
        }
        for (index, reason) in reasons.prefix(shown).enumerated() {
            if index > 0 { addSeparator() }
            add(text(reason), colour(reason.tone))
        }
        if shown < reasons.count {
            addSeparator()
            add("+\(reasons.count - shown)", Look.second)
        }
        return all
    }

    // A reason that fits on a line stays on one, so a line only ends between two of them.
    static func unbroken(_ reason: QueueRow.Reason, in width: CGFloat) -> String {
        guard TextWidth.of(reason.text) <= width else { return reason.text }
        return reason.text.replacing(" ", with: "\u{00a0}").replacing("-", with: "-\u{2060}")
    }

    private static func colour(_ tone: QueueRow.Reason.Tone) -> TokenColour {
        switch tone {
        case .plain: Look.second
        case .strong: Look.text
        case .new: Look.new
        case .bad: Look.failed
        }
    }
}

// MARK: - A row of the table

struct AllRowShape: Hashable {
    let row: QueueRow
    let columns: TableColumns
    let lines: Int
    let reasons: Int
    let height: CGFloat

    @MainActor
    init(_ row: QueueRow, columns: TableColumns) {
        self.row = row
        self.columns = columns
        // SwiftUI breaks a line a little earlier than AppKit now and then.
        let lines = TextWidth.lines(
            row.title, isMedium: row.isNew, in: CGFloat(columns.title) - 2)
        self.lines = lines
        // The reasons can be as high as the title.
        var shown = row.reasons.count
        func text() -> String {
            let more = shown < row.reasons.count ? ["+\(row.reasons.count - shown)"] : []
            let said = row.reasons.prefix(shown).map {
                ReasonText.unbroken($0, in: CGFloat(columns.reasons) - 2)
            }
            return (said + more).joined(separator: ReasonText.separator)
        }
        while shown > 1, TextWidth.lines(text(), in: CGFloat(columns.reasons) - 2) > lines {
            shown -= 1
        }
        reasons = shown
        height =
            QueueLook.above + CGFloat(lines) * QueueLook.tableLine + QueueLook.below + 1
    }
}

struct AllRowView: View {
    let shape: AllRowShape

    var body: some View {
        let row = shape.row
        let columns = shape.columns
        HStack(alignment: .top, spacing: TableColumns.gap) {
            StepWord(step: row.step ?? "", row: row)
                .frame(width: TableColumns.step, alignment: .leading)
            HStack(alignment: .top, spacing: TableColumns.badge - QueueLook.badge) {
                PRBadgeIcon(badge: row.badge).frame(height: QueueLook.tableLine)
                Text(row.title)
                    .font(QueueLook.font(.name, row.isNew ? .medium : nil))
                    .foregroundStyle(RowTitle.colour(row))
                    .lineLimit(shape.lines)
                    .frame(width: columns.title, alignment: .leading)
            }
            Text(
                ReasonText.make(row.reasons, shown: shape.reasons) {
                    ReasonText.unbroken($0, in: CGFloat(columns.reasons) - 2)
                }
            )
            .lineLimit(shape.lines)
            .frame(width: columns.reasons, alignment: .leading)
            HStack(spacing: 6) {
                Text(row.repo).foregroundStyle(Look.text.color).lineLimit(1)
                Text(row.number).fixedSize()
            }
            .frame(width: TableColumns.repo, alignment: .leading)
            if columns.hasAuthorAndSize {
                Text(row.isYours ? "You" : row.author).lineLimit(1)
                    .frame(width: TableColumns.author, alignment: .leading)
                // A very large one goes into the gap at its left, and is never cut off.
                SizeText(size: row.size).fixedSize()
                    .frame(width: TableColumns.size, alignment: .trailing)
            }
            Text(row.age).monospacedDigit().lineLimit(1)
                .frame(width: TableColumns.age, alignment: .trailing)
        }
        .font(QueueLook.font(.name))
        .foregroundStyle(Look.second.color)
        .tracking(QueueLook.tracking)
        .lineHeight(.exact(points: QueueLook.tableLine))
        .padding(.leading, TableColumns.left)
        .padding(.top, QueueLook.above)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if row.isNew { NewSquare(size: QueueLook.marker).offset(x: 8, y: 12) }
        }
        .help(row.tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }
}

// "+12 −3" in green and red, without the one that's nothing.
struct SizeText: View {
    let size: PRQueueRow.Size?

    init(size: PRQueueRow.Size?) { self.size = size }

    init(added: Int, removed: Int) {
        size = PRQueueRow.Size(added: added, removed: removed)
    }

    var body: some View {
        HStack(spacing: 6) {
            if let added = size?.added, added > 0 {
                Text("+\(added.formatted(Self.number))").foregroundStyle(Look.added.color)
            }
            if let removed = size?.removed, removed > 0 {
                Text("\u{2212}\(removed.formatted(Self.number))")
                    .foregroundStyle(Look.removed.color)
            }
        }
        .monospacedDigit()
    }

    // The app's own texts are English.
    static let number = IntegerFormatStyle<Int>(locale: Locale(identifier: "en_GB"))
}

// MARK: - A heading

struct QueueHeading: Hashable {
    var group: PRGroup
    var count: String
    var new: Int
    var isFolded: Bool
}

struct QueueHeadingView: View {
    let heading: QueueHeading
    // In the table the number of new ones is beside the count, as the end of the row is far away.
    var isWide = false
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            HStack(spacing: 8) {
                Group {
                    if let symbol = heading.group.symbol {
                        Image(systemName: symbol).fontWeight(.medium)
                            .foregroundStyle(heading.group.colour.color)
                    } else {
                        PRBadgeIcon(badge: .draft)
                    }
                }
                .frame(width: 16)
                Text(heading.group.title).font(QueueLook.font(.name, .semibold))
                    .foregroundStyle(Look.strong.color)
                Text("(\(heading.count))").foregroundStyle(Look.second.color)
                if isWide { new.padding(.leading, 4) }
                Spacer(minLength: 0)
                if !isWide { new }
                Image(systemName: heading.isFolded ? "chevron.right" : "chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(Look.faint.color)
                    .frame(width: 12)
            }
            .font(QueueLook.font(.name))
            .tracking(QueueLook.tracking)
            .monospacedDigit()
            .padding(.leading, isWide ? 18 : 14)
            .padding(.trailing, isWide ? 20 : 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(heading.isFolded ? "Collapsed" : "Expanded")
    }

    @ViewBuilder private var new: some View {
        if heading.new > 0 {
            Text("\(heading.new) new").foregroundStyle(Look.new.color)
        }
    }
}

// A small heading in Waiting, for what all the rows under it wait for. It doesn't fold.
struct WaitHeading: Hashable {
    var wait: PRWait
    var count: String
}

struct WaitHeadingView: View {
    let heading: WaitHeading
    var isWide = false

    var body: some View {
        HStack(spacing: 8) {
            mark.frame(width: 16)
            Text(heading.wait.title).foregroundStyle(Look.text.color)
            Text("(\(heading.count))").foregroundStyle(Look.second.color).monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(QueueLook.font(.name))
        .tracking(QueueLook.tracking)
        .lineLimit(1)
        .padding(.top, 6)
        .padding(.leading, isWide ? 18 : 14)
        .padding(.trailing, isWide ? 20 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var mark: some View {
        switch heading.wait {
        case .review: StateIcon(state: .approval, size: 13)
        case .changes: StateIcon(state: .failed, size: 13)
        case .checks: StateIcon(state: .running, size: 13)
        case .conflicts: StateIcon(state: .running, size: 13)
        case .blocked: StateIcon(state: .warning, size: 13)
        }
    }
}

extension PRGroup {
    // nil: it has the shape of a draft.
    var symbol: String? {
        switch self {
        case .forReview: "eye"
        case .needsAttention: "wrench"
        case .readyToMerge: "arrow.triangle.merge"
        case .waiting: "clock"
        case .drafts: nil
        case .reviewed: "checkmark"
        case .snoozed: "moon"
        case .closed: "archivebox"
        }
    }

    var colour: TokenColour {
        switch self {
        case .forReview: Look.asked
        case .needsAttention: Look.needsYou
        case .readyToMerge: Look.passed
        case .waiting, .drafts, .reviewed, .snoozed, .closed: Look.second
        }
    }
}

// MARK: - The foot

// The groups that start further down than you can see, so none is out of reach.
@MainActor
@Observable
final class QueueBelow {
    var headings: [QueueHeading] = []
    @ObservationIgnored var go: (PRGroup) -> Void = { _ in }
}

struct QueueFoot: View {
    let page: ReviewPage
    let below: QueueBelow

    var body: some View {
        VStack(spacing: 0) {
            if !below.headings.isEmpty { groups }
            if let trouble = Self.trouble(page.list) { line(trouble) }
        }
        .font(QueueLook.font(.second))
        .tracking(QueueLook.tracking)
        .foregroundStyle(Look.second.color)
        .frame(maxWidth: .infinity)
        .background(Look.raised.color)
    }

    private var groups: some View {
        // Four don't fit beside each other.
        let columns = below.headings.count > 3 ? 2 : below.headings.count
        let rows = stride(from: 0, to: below.headings.count, by: columns).map {
            Array(below.headings[$0..<min($0 + columns, below.headings.count)])
        }
        return Grid(
            alignment: .leading, horizontalSpacing: rows.count > 1 ? 18 : 11, verticalSpacing: 2
        ) {
            ForEach(rows, id: \.self) { row in
                GridRow { ForEach(row, id: \.self, content: button) }
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: rows.count > 1 ? 50 : 32)
        .overlay(alignment: .top) { HairLine() }
    }

    private func button(_ heading: QueueHeading) -> some View {
        Button {
            below.go(heading.group)
        } label: {
            HStack(spacing: 5) {
                Text(heading.group.title).font(QueueLook.font(.second, .semibold))
                    .foregroundStyle((heading.group.isYourMove ? Look.text : Look.second).color)
                Text("(\(heading.count))").monospacedDigit()
                if heading.new > 0 { NewSquare() }
            }
            .lineLimit(1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(heading.new > 0 ? "\(heading.new) new" : "")
        .accessibilityLabel(
            "\(heading.group.title), \(heading.count)"
                + (heading.new > 0 ? ", \(heading.new) new" : ""))
    }

    private func line(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.needsYou.color)
            Text(text).lineLimit(1)
            if page.list.problem != nil, let poll = page.list.lastPoll {
                Text("Showing \(page.clock(poll))").lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Try again") { page.links.run(.refresh) }
                .buttonStyle(.plain)
                .foregroundStyle(Look.text.color)
                .disabled(page.list.isRefreshing)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .overlay(alignment: .top) { HairLine() }
        .help(Self.updated(page.list, now: page.now, zone: page.zone) ?? "")
    }

    // Only when what you see isn't all there is. When Bifrost last looked is in Refresh's tooltip.
    static func trouble(_ list: ReviewList) -> String? {
        guard list.phase == .on, list.lastPoll != nil else { return nil }
        if list.problem != nil { return "Couldn\u{2019}t refresh" }
        return list.queue.isPart ? "Couldn\u{2019}t load the whole list" : nil
    }

    static func updated(_ list: ReviewList, now: Date, zone: TimeZone) -> String? {
        guard list.phase == .on, let poll = list.lastPoll else { return nil }
        let time = TimeText.clockOrDay(
            poll.millisecondsSince1970, now: now.millisecondsSince1970, zone: zone)
        return "Updated \(time)"
    }
}

struct HairLine: View {
    var body: some View {
        Rectangle().fill(Look.hairline.color).frame(height: 1).accessibilityHidden(true)
    }
}
