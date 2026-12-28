// The rows, the bands and the foot of the list, and the rows and the headings of the table of all
// pull requests (docs/behaviour/review-window.md, "The list"). A row's height is worked out from
// its text, so nothing has to be laid out that's out of sight.
import AppKit
import BifrostLook
import BifrostReviews
import BifrostSessions
import SwiftUI

// The measurements of the list and of the table, in points.
@MainActor
enum QueueLook {
    static let style = PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: 0, isSoft: true)
    static let gap: CGFloat = 8
    static let titleLine: CGFloat = 17

    // The list. The first and the last line of a row are small ones, with the title between them.
    static let band: CGFloat = 36
    // The line before a heading, whether a row or a folded group is above it.
    static let groupLine: CGFloat = 1
    static let top: CGFloat = 12
    static let bottom: CGFloat = 13
    static let left: CGFloat = 22
    static let right: CGFloat = 14
    static let smallLine: CGFloat = 15
    static let overTitle: CGFloat = 3
    static let underTitle: CGFloat = 4
    static let icon: CGFloat = 12

    // The table.
    static let heading: CGFloat = 32
    static let smallHeading: CGFloat = 30
    static let above: CGFloat = 7
    static let below: CGFloat = 8
    static let badge: CGFloat = 14
    static let tableLine: CGFloat = 18
    static let marker: CGFloat = 7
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

    // In whole points, for what has to have room for all of it.
    static func of(_ text: String, isMedium: Bool = false) -> CGFloat {
        exact(text, isMedium: isMedium).rounded(.up)
    }

    // SwiftUI breaks a line at the exact width, so a rounded one gives a title a line too many.
    static func isOneLine(_ text: String, in width: CGFloat) -> Bool {
        exact(text, isMedium: false) <= width
    }

    private static func exact(_ text: String, isMedium: Bool) -> CGFloat {
        let key = Key(text: text, isMedium: isMedium)
        if let width = known[key] { return width }
        let font = isMedium ? medium : regular
        let width = (text as NSString).size(withAttributes: attributes(font)).width
        if known.count > 4000 { known = [:] }
        known[key] = width
        return width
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

// MARK: - A row of the list

struct QueueRowShape: Hashable {
    let row: QueueRow
    let titleLines: Int
    let height: CGFloat

    @MainActor
    init(_ row: QueueRow, width: CGFloat) {
        self.row = row
        // One you haven't seen is brighter and never heavier, so a title keeps its lines once you
        // have.
        let room = width - QueueLook.left - QueueLook.right
        titleLines = TextWidth.isOneLine(row.title, in: room) ? 1 : 2
        height =
            QueueLook.top + QueueLook.smallLine + QueueLook.overTitle
            + CGFloat(titleLines) * QueueLook.titleLine
            + QueueLook.underTitle + QueueLook.smallLine + QueueLook.bottom + 1
    }
}

// Where it is and since when, its title, and who wrote it with the first reason it's there.
struct QueueRowView: View {
    let shape: QueueRowShape

    var body: some View {
        let row = shape.row
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(row.repo).lineLimit(1)
                Text(row.number).fixedSize()
                Spacer(minLength: 2)
                Text(row.age).monospacedDigit().fixedSize()
            }
            .frame(height: QueueLook.smallLine)
            Text(row.title)
                .font(QueueLook.font(.name))
                .foregroundStyle(RowTitle.colour(row))
                .lineLimit(shape.titleLines)
                .lineHeight(.exact(points: QueueLook.titleLine))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(
                    height: CGFloat(shape.titleLines) * QueueLook.titleLine, alignment: .top
                )
                .padding(.top, QueueLook.overTitle)
                .padding(.bottom, QueueLook.underTitle)
            last(row).frame(height: QueueLook.smallLine)
        }
        .font(QueueLook.font(.second))
        .foregroundStyle(SoftLook.second.color)
        .tracking(QueueLook.tracking)
        .padding(.top, QueueLook.top)
        .padding(.leading, QueueLook.left)
        .padding(.trailing, QueueLook.right)
        // The line under the row is the last point.
        .padding(.bottom, QueueLook.bottom + 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if row.isNew { NewSquare().offset(x: 9, y: 17) }
        }
        .help(row.tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }

    // The author gives way before the reason does.
    private func last(_ row: QueueRow) -> some View {
        HStack(spacing: QueueLook.gap) {
            if !row.author.isEmpty { Text(row.author).lineLimit(1) }
            if let lead = row.lead { LeadView(lead: lead, badge: row.badge).layoutPriority(1) }
            Spacer(minLength: 0)
            if let unsent = row.unsent { UnsentMark(unsent: unsent) }
            if row.isWorking { WorkingMark() }
        }
    }
}

// The first reason, in its colour and with its icon.
private struct LeadView: View {
    let lead: QueueRow.Lead
    let badge: PRBadge

    var body: some View {
        HStack(spacing: 4) {
            icon.frame(width: QueueLook.icon, height: QueueLook.icon)
            Text(lead.text).lineLimit(1)
        }
        .foregroundStyle(lead.tone.colour.color)
    }

    @ViewBuilder private var icon: some View {
        switch lead.icon {
        case .failed: symbol("xmark.circle")
        case .branch: symbol("arrow.triangle.branch")
        case .commits: CommitMark().stroke(lineWidth: QueueLook.icon * 0.09)
        case .talk: symbol("bubble.left")
        case .fix, .agent: symbol("terminal")
        case .approved: symbol("checkmark.circle")
        case .person: symbol("person")
        case .clock: symbol("clock")
        case .running: StateIcon(state: .running, size: 11)
        case .state: PRBadgeIcon(badge: badge, size: QueueLook.icon, colour: lead.tone.colour)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 10, weight: .medium))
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
        row.isBad ? Look.failed : row.isReady ? Look.passed : SoftLook.text
    }
}

@MainActor
enum RowTitle {
    static func colour(_ row: QueueRow) -> Color {
        (row.isNew || row.isOpen ? SoftLook.strong : SoftLook.text).color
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
            .foregroundStyle(Look.agent.color)
            .help("Huginn working")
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
                part.foregroundColor = SoftLook.second.color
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
            add(text(reason), reason.tone.colour)
        }
        if shown < reasons.count {
            addSeparator()
            add("+\(reasons.count - shown)", SoftLook.second)
        }
        return all
    }

    // A reason that fits on a line stays on one, so a line only ends between two of them.
    static func unbroken(_ reason: QueueRow.Reason, in width: CGFloat) -> String {
        guard TextWidth.of(reason.text) <= width else { return reason.text }
        return reason.text.replacing(" ", with: "\u{00a0}").replacing("-", with: "-\u{2060}")
    }
}

extension QueueRow.Reason.Tone {
    var colour: TokenColour {
        switch self {
        case .plain: SoftLook.second
        case .strong: SoftLook.text
        case .new: Look.new
        case .bad: Look.failed
        case .ready: Look.passed
        case .agent: Look.agent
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
                Text(row.repo).foregroundStyle(SoftLook.text.color).lineLimit(1)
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
        .foregroundStyle(SoftLook.second.color)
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

// A group of the list: its name and how many rows it has. The colour behind it is the table's.
struct QueueBand: View {
    let heading: QueueHeading
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            HStack(spacing: 9) {
                Text(heading.group.title).font(QueueLook.font(.name, .semibold))
                    .foregroundStyle(SoftLook.strong.color)
                Text(heading.count).foregroundStyle(SoftLook.second.color)
                Spacer(minLength: 0)
                // The rows of an open one say it themselves.
                if heading.isFolded, heading.new > 0 {
                    Text("\(heading.new) new").foregroundStyle(Look.new.color)
                }
                Image(systemName: heading.isFolded ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(SoftLook.second.color)
                    .frame(width: 12)
            }
            .font(QueueLook.font(.name))
            .tracking(QueueLook.tracking)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, QueueLook.right)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(heading.isFolded ? "Collapsed" : "Expanded")
    }
}

// The heading of a group in the table, with its icon.
struct QueueHeadingView: View {
    let heading: QueueHeading
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            HStack(spacing: 8) {
                Group {
                    if let symbol = heading.group.symbol {
                        Image(systemName: symbol).fontWeight(.medium)
                            .foregroundStyle(heading.group.colour.color)
                    } else {
                        PRBadgeIcon(badge: heading.group.badge)
                    }
                }
                .frame(width: 16)
                Text(heading.group.title).font(QueueLook.font(.name, .semibold))
                    .foregroundStyle(SoftLook.strong.color)
                Text(heading.count).foregroundStyle(SoftLook.second.color)
                // Beside the count, as the end of the row is far away.
                if heading.new > 0 {
                    Text("\(heading.new) new").foregroundStyle(Look.new.color)
                        .padding(.leading, 4)
                }
                Spacer(minLength: 0)
                Image(systemName: heading.isFolded ? "chevron.right" : "chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(SoftLook.faint.color)
                    .frame(width: 12)
            }
            .font(QueueLook.font(.name))
            .tracking(QueueLook.tracking)
            .monospacedDigit()
            .padding(.leading, 18)
            .padding(.trailing, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(heading.isFolded ? "Collapsed" : "Expanded")
    }
}

// A small heading in Waiting in the table, for what the rows under it wait for. It doesn't fold.
struct WaitHeading: Hashable {
    var wait: PRWait
    var count: String
}

struct WaitHeadingView: View {
    let heading: WaitHeading

    var body: some View {
        HStack(spacing: 8) {
            mark.frame(width: 16)
            Text(heading.wait.title).foregroundStyle(SoftLook.text.color)
            Text(heading.count).foregroundStyle(SoftLook.second.color).monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(QueueLook.font(.name))
        .tracking(QueueLook.tracking)
        .lineLimit(1)
        .padding(.top, 6)
        .padding(.leading, 18)
        .padding(.trailing, 20)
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
    // nil: it has the shape of its badge.
    var symbol: String? {
        switch self {
        case .forReview: "eye"
        case .needsAttention: "wrench"
        case .readyToMerge: "arrow.triangle.merge"
        case .waiting: "clock"
        case .reviewed: "checkmark"
        case .snoozed: "moon"
        case .drafts, .merged, .closed: nil
        }
    }

    var badge: PRBadge { self == .merged ? .merged : self == .closed ? .closed : .draft }

    var colour: TokenColour {
        switch self {
        case .forReview: Look.asked
        case .needsAttention: Look.needsYou
        case .readyToMerge: Look.passed
        case .waiting: Look.waiting
        case .reviewed: Look.reviewed
        case .merged: Look.merged
        case .closed: Look.failed
        case .drafts, .snoozed: SoftLook.second
        }
    }

    // The groups where it's your move come first to the eye. The others are quieter, and the two
    // that were put aside have no colour.
    var tint: HeadingTint {
        switch self {
        case .forReview, .needsAttention, .readyToMerge:
            HeadingTint(colour: colour, edge: 1, start: 0.22, end: 0.07)
        case .waiting, .reviewed, .merged, .closed:
            HeadingTint(colour: colour, edge: 0.8, start: 0.17, end: 0.05)
        case .drafts, .snoozed:
            HeadingTint(colour: colour, edge: 0.6, start: 0.12, end: 0.05)
        }
    }
}

// MARK: - The foot

// Only there when what you see isn't all there is.
struct QueueFoot: View {
    let page: ReviewPage

    var body: some View {
        VStack(spacing: 0) {
            if let trouble = Self.trouble(page.list, now: page.now, zone: page.zone) {
                line(trouble)
            }
        }
        .font(QueueLook.font(.second))
        .tracking(QueueLook.tracking)
        .foregroundStyle(SoftLook.second.color)
        .frame(maxWidth: .infinity)
        .background(SoftLook.raised.color)
    }

    private func line(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Look.needsYou.color)
            Text(text).lineLimit(1)
            Spacer(minLength: 0)
            Button("Try again") { page.links.run(.refresh) }
                .buttonStyle(.plain)
                .foregroundStyle(SoftLook.text.color)
                .disabled(page.list.isRefreshing)
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .overlay(alignment: .top) { HairLine() }
        // The narrowest list cuts it off.
        .help(
            [text, Self.updated(page.list, now: page.now, zone: page.zone)]
                .compactMap(\.self).joined(separator: "\n"))
    }

    static func trouble(_ list: ReviewList, now: Date, zone: TimeZone) -> String? {
        guard list.phase == .on, let poll = list.lastPoll else { return nil }
        if list.problem != nil {
            return "Couldn\u{2019}t refresh, \(time(poll, now, zone))"
        }
        return list.queue.isPart ? "Couldn\u{2019}t load the whole list" : nil
    }

    static func updated(_ list: ReviewList, now: Date, zone: TimeZone) -> String? {
        guard list.phase == .on, let poll = list.lastPoll else { return nil }
        return "Updated \(time(poll, now, zone))"
    }

    private static func time(_ poll: Date, _ now: Date, _ zone: TimeZone) -> String {
        TimeText.clockOrDay(
            poll.millisecondsSince1970, now: now.millisecondsSince1970, zone: zone)
    }
}
