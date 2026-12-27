// How the code of a review looks: every size, colour and font of it, and nothing that decides
// anything. What it shares with the other windows comes from Look, and what's only about code is
// here. The rows are worked out from these sizes (CodeRows), so any of them can be another number.
import AppKit
import BifrostLook
import BifrostReviews

@MainActor
struct CodeLook {
    // MARK: - Sizes

    // The size of the text in points, from the window (codeSize).
    let size: Double
    let font: NSFont
    let numberFont: NSFont
    // How wide one character is. All of the font's own are the same.
    let character: Double
    // One row of text, and where its letters stand in it.
    let row: Double
    let baseline: Double

    // The columns to the next tab stop.
    let tab = 4
    let header = 38.0
    let gap = 28.0
    // "Loading", or what there is instead of lines.
    let message = 56.0
    // What a comment is taken to be until it's near enough to be measured.
    let card = 120.0
    // A long line goes on this many characters further in than it began, up to mostHang, so it's
    // clear what belongs to it.
    let hang = 4
    let mostHang = 24
    // Under the last file: what's left to view, and some free space.
    let end = 120.0
    let foot = 78.0
    // How many rows stay to be read ahead of the caret, in the direction it's going.
    let ahead = 3.0
    let caret = 2.0
    // Between the last selected line and the menu under it.
    let menuGap = 4.0
    // From the last letter that fits to the edge of its side.
    let margin = 16.0
    // A side is never narrower than this many characters, however small the window gets.
    let fewest = 12

    // From the left edge of a side: each number ends at its place, all of them have their own tint
    // up to column, and then come the sign and the code, which starts at the gutter. What's said
    // about the code starts at column too.
    let numbers: [Double]
    let column: Double
    let sign: Double
    let gutter: Double

    init(size: Double, layout: DiffLayout) {
        self.size = size
        font = Fonts.ui(size, weight: .regular)
        numberFont = Fonts.ui(size - 1, weight: .regular)
        character = Double(("0" as NSString).size(withAttributes: [.font: font]).width)
        row = (size * 5 / 3).rounded()
        baseline = ((row + font.ascender + font.descender) / 2).rounded()
        // Five digits for each number. Unified has both of them, and side by side one on each side.
        let number = 5 * character + (layout == .unified ? 8 : 6)
        let all = layout == .unified ? [number, number * 2] : [number]
        numbers = all.map { $0 - 9 }
        column = all.last ?? 0
        let signs = (size * (layout == .unified ? 22 : 18) / 12).rounded()
        sign = column + (signs - character) / 2
        gutter = column + signs
    }

    // MARK: - Colours

    // Any text can be read on whatever is behind it, by 4.5 to 1 (CodeLookTests). The window is
    // always dark for now, so the light ones are only seen in a test.
    static let background = pair(SoftLook.page, .rgb(0xff, 0xff, 0xff))
    static let text = pair(SoftLook.text, .rgb(0x1f, 0x1f, 0x1f))
    // Over a selection or a mark of find's, where the colours of the code can't all be read.
    static let marked = pair(.rgb(0xff, 0xff, 0xff), .rgb(0, 0, 0))
    // What stands behind a line without being a part of it.
    static let note = comment
    static let number = pair(SoftLook.faint, .rgb(0x5f, 0x64, 0x6b))
    // The number of a changed line, on its deeper tint.
    static let changedNumber = pair(.rgb(0xb8, 0xb8, 0xb8), .rgb(0x3f, 0x44, 0x4b))
    static let gapText = pair(SoftLook.second, .rgb(0x5f, 0x64, 0x6b))
    static let gapEdge = pair(Look.rowLine, .rgb(0, 0, 0, alpha: 0.08))
    static let hover = pair(Look.hover, .rgb(0, 0, 0, alpha: 0.05))
    // Between the two sides, and the lines across an empty one.
    static let hairline = pair(Look.hairline, .rgb(0, 0, 0, alpha: 0.1))
    static let added = pair(Look.addedLine, .rgb(0x2e, 0xa0, 0x43, alpha: 0.10))
    static let removed = pair(Look.removedLine, .rgb(0xcf, 0x22, 0x2e, alpha: 0.10))
    // Behind the numbers of the line, over its own tint.
    static let addedNumber = pair(green.opacity(0.15), .rgb(0x2e, 0xa0, 0x43, alpha: 0.12))
    static let removedNumber = pair(red.opacity(0.15), .rgb(0xcf, 0x22, 0x2e, alpha: 0.12))
    static let addedSign = pair(Look.added, .rgb(0x17, 0x60, 0x2a))
    static let removedSign = pair(Look.removed, .rgb(0xa4, 0x0e, 0x26))
    // The words that differ, over the tint of their line. The green is a little weaker than the
    // red, as a keyword couldn't be read on more of it.
    static let addedWord = pair(green.opacity(0.2), .rgb(0x2e, 0xa0, 0x43, alpha: 0.16))
    static let removedWord = pair(red.opacity(0.25), .rgb(0xcf, 0x22, 0x2e, alpha: 0.16))
    // The line the caret's on.
    static let current = pair(SoftLook.strong.opacity(0.04), .rgb(0, 0, 0, alpha: 0.05))
    // The lines you're writing about, with a stripe of this width at their left.
    static let picked = pair(Look.accent.opacity(0.17), .rgb(0x1f, 0x9d, 0xb8, alpha: 0.14))
    static let pickedStripe = pair(Look.accent, .rgb(0x1f, 0x7d, 0x93))
    static let stripe = 3.0
    // The lines something's said about: behind their numbers, the numbers, and the line down to the
    // card. Purple is Huginn's.
    private static let agentBehind = pair(
        Look.agent.opacity(0.28), .rgb(0x7a, 0x5c, 0xc8, alpha: 0.2))
    private static let agentNumber = pair(.rgb(0xd9, 0xd0, 0xf7), .rgb(0x3f, 0x44, 0x4b))
    private static let agentStripe = pair(Look.agent, .rgb(0x7a, 0x5c, 0xc8))
    private static let commentBehind = pair(
        .rgb(0xff, 0xff, 0xff, alpha: 0.08), .rgb(0, 0, 0, alpha: 0.08))
    private static let commentNumber = pair(SoftLook.strong, .rgb(0x1f, 0x1f, 0x1f))
    private static let commentStripe = pair(.rgb(0xb8, 0xb8, 0xb8), .rgb(0x6b, 0x70, 0x78))
    // What's selected: while the code has the keyboard, and while something else does.
    static let selected = pair(Look.accent.opacity(0.26), .rgb(0x8f, 0xdc, 0xec, alpha: 0.6))
    static let selectedAside = pair(SoftLook.strong.opacity(0.14), .rgb(0, 0, 0, alpha: 0.12))
    // What find has found, and the one you're at.
    static let found = NSColor.systemYellow.withAlphaComponent(0.25)
    static let foundNow = pair(.rgb(0x9a, 0x52, 0x00), .rgb(0xff, 0xb3, 0x5c))
    // The + beside the line under the pointer.
    static let plus = SoftLook.page.nsColor
    static let plusBackground = Look.accent.nsColor

    // The code itself. Comments are the quiet ones, and a lighter grey where what's behind them is
    // stronger than a line's own tint.
    static let comment = pair(.rgb(0x95, 0x9d, 0xa7), .rgb(0x4d, 0x53, 0x5a))
    static let lightComment = pair(.rgb(0xc4, 0xcb, 0xd4), .rgb(0x4d, 0x53, 0x5a))
    static let string = pair(.rgb(0xdf, 0xb0, 0x8c), .rgb(0x17, 0x60, 0x2a))
    static let digits = pair(.rgb(0xd9, 0xc8, 0x8a), .rgb(0x7a, 0x42, 0x00))
    static let keyword = pair(.rgb(0xe6, 0xa6, 0xc4), .rgb(0x8f, 0x1d, 0x5b))
    static let type = pair(.rgb(0x9b, 0xd0, 0xc6), .rgb(0x17, 0x50, 0x8a))
    static let function = pair(.rgb(0xb4, 0xc4, 0xf3), .rgb(0x4a, 0x35, 0x9c))
    private static let green = TokenColour.rgb(0x5f, 0xc0, 0x7a)
    private static let red = TokenColour.rgb(0xec, 0x6a, 0x5f)

    static func colour(_ kind: CodeKind) -> NSColor {
        switch kind {
        case .comment: comment
        case .string: string
        case .number: digits
        case .keyword: keyword
        case .type: type
        case .function: function
        }
    }

    static func behindNumber(_ mark: LineMark) -> NSColor {
        mark == .agent ? agentBehind : commentBehind
    }

    static func number(_ mark: LineMark) -> NSColor {
        mark == .agent ? agentNumber : commentNumber
    }

    static func stripe(_ mark: LineMark) -> NSColor {
        mark == .agent ? agentStripe : commentStripe
    }

    private static func pair(_ dark: TokenColour, _ light: TokenColour) -> NSColor {
        let (dark, light) = (dark.nsColor, light.nsColor)
        return NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? light : dark
        }
    }
}
