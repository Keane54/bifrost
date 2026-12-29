// The colours and the type that the rebuilt windows and panels share, by what each is for
// (docs/behaviour/look.md, "The rebuilt windows and panels"). The user approved the look on
// 23 December 2026. A panel that isn't rebuilt keeps using ThemeTokens by itself. Where a role has
// the colour of a token it takes the token, so the two can't drift apart.
package enum Look {
    // MARK: - Surfaces

    // The page you read and work on: the darkest one.
    package static let page = ThemeTokens.bg
    // A side bar, a list beside the page, a sheet, and what sits between lines of code.
    package static let sideBar = TokenColour.rgb(0x12, 0x12, 0x12)
    // The heading of a group, from edge to edge.
    package static let band = TokenColour.rgb(0x16, 0x16, 0x16)
    // What stands above the page: the strip with the title, and a button.
    package static let raised = TokenColour.rgb(0x1f, 0x1f, 0x1f)
    // A button under the pointer.
    package static let raisedMore = TokenColour.rgb(0x2a, 0x2a, 0x2a)
    // Where you type. It's darker than the page.
    package static let field = TokenColour.rgb(0x05, 0x05, 0x05)

    // MARK: - Lines, all 1 wide

    // Between two surfaces.
    package static let hairline = ThemeTokens.panelEdge
    // Between the rows of one group.
    package static let rowLine = TokenColour.rgb(255, 255, 255, alpha: 0.06)
    // Round a button or a field. A field with the keyboard has the accent instead.
    package static let controlEdge = TokenColour.rgb(255, 255, 255, alpha: 0.17)

    // MARK: - Text

    // A heading, and the text of the row that's selected.
    package static let strong = ThemeTokens.textStrong
    package static let text = TokenColour.rgb(0xd8, 0xd8, 0xd8)
    // The second line, a description, a unit.
    package static let second = TokenColour.rgb(0x9a, 0x9a, 0x9a)
    // The number of a line of code, and what an empty field says. On a selected row use second.
    package static let faint = TokenColour.rgb(0x84, 0x84, 0x84)

    // MARK: - Where you are

    // The accent is at full strength where the keyboard is, and at 45 % where it isn't: the line
    // on top of a window, and the stripe at the left of the selected row.
    package static let accent = ThemeTokens.accent
    package static let accentQuiet = ThemeTokens.accent.opacity(0.45)
    package static let stripe = 2.0
    // The selected row, with the keyboard in its list and without.
    package static let selected = ThemeTokens.select
    package static let selectedQuiet = TokenColour.rgb(255, 255, 255, alpha: 0.07)
    package static let hover = ThemeTokens.hover

    // MARK: - States

    package static let passed = ThemeTokens.icon(4)
    package static let failed = ThemeTokens.boxRed
    // Something waits for the person: an answer, a tool, a draft that isn't sent.
    package static let needsYou = ThemeTokens.boxYellow
    // Somebody asked the person for it, such as a review.
    package static let asked = ThemeTokens.icon(5)
    // Not seen yet, or changed by the person: a square of newSize.
    package static let new = ThemeTokens.accent
    package static let newSize = 5.0
    // What the agent wrote.
    package static let agent = TokenColour.rgb(0xb5, 0xa3, 0xee)
    // A pull request that has merged, as on GitHub.
    package static let merged = TokenColour.rgb(0xa3, 0x71, 0xf7)
    // Somebody else's move, and what you've reviewed. They're only for a group of the list.
    package static let waiting = TokenColour.rgb(0xd9, 0x8e, 0x5f)
    package static let reviewed = TokenColour.rgb(0x3f, 0xb1, 0xc4)
    // The size of a change and the sign of a line, and the tint behind the line.
    package static let added = passed
    package static let removed = failed
    package static let addedLine = ThemeTokens.diffAddTint
    package static let removedLine = ThemeTokens.diffRemoveTint
}

// MARK: - The softer dark

// The surfaces and the text of the PR Workspace, and since 28 December 2026 of the Overview and
// Selected Item too. You read in them for a long time, so their dark is softer than Bifrost's own,
// and everything else about them is in Look (user decisions). Each has the use of the one in Look
// with its name.
package enum SoftLook {
    package static let page = TokenColour.rgb(0x14, 0x14, 0x14)
    package static let sideBar = TokenColour.rgb(0x1a, 0x1a, 0x1a)
    package static let band = TokenColour.rgb(0x1e, 0x1e, 0x1e)
    package static let raised = TokenColour.rgb(0x27, 0x27, 0x27)
    package static let raisedMore = TokenColour.rgb(0x32, 0x32, 0x32)
    package static let field = TokenColour.rgb(0x0f, 0x0f, 0x0f)
    // A tile of an Overview that can wait.
    package static let quietTile = TokenColour.rgb(0x17, 0x17, 0x17)
    // The edge of a folder tab that can wait.
    package static let quietEdge = TokenColour.rgb(0x6d, 0x6d, 0x6d)
    // Between two pull requests in the list, which have to be told apart at a glance.
    package static let listLine = TokenColour.rgb(0x38, 0x38, 0x38)
    // Between two groups of it.
    package static let listGap = TokenColour.rgb(0x0f, 0x0f, 0x0f)
    package static let strong = TokenColour.rgb(0xf2, 0xf2, 0xf2)
    package static let text = TokenColour.rgb(0xd6, 0xd6, 0xd6)
    package static let second = TokenColour.rgb(0xa0, 0xa0, 0xa0)
    package static let faint = TokenColour.rgb(0x8c, 0x8c, 0x8c)
    // The second line on the agent's card.
    package static let agentText = TokenColour.rgb(0xc3, 0xb9, 0xe2)
}

// MARK: - Type

extension Look {
    // What a piece of text is for. Fonts.look gives its font. Names, values and controls are in
    // Geist Mono, and whole sentences are in the system font. The sizes are in layout units.
    package enum Role: CaseIterable, Sendable {
        // The title of a page, such as the one of a pull request.
        case title
        // The title of a window or a part of a page. The heading in a band is a name in semibold.
        case heading
        // A name, a value, a button, a tab.
        case name
        // The line under a name: a repository, an age, a count.
        case second
        // Text somebody wrote and reads in full: a description, a comment, an explanation.
        case prose
        // A sentence beside a control, or one line about a finding.
        case note
        case code

        package var size: Double {
            switch self {
            case .title: 19
            case .heading: 14
            case .prose: 13
            case .name, .note, .code: 12
            case .second: 11
            }
        }

        // The height of a line.
        package var line: Double {
            switch self {
            case .title: 28
            case .heading, .prose, .code: 20
            case .name: 18
            case .note: 16
            case .second: 15
            }
        }

        // Names are set a little tighter, and a title more so, or they fall apart. Code isn't, as
        // its columns have to line up.
        package var tracking: Double {
            switch self {
            case .title: -0.5
            case .heading: -0.14
            case .name, .second: -0.12
            case .prose, .note, .code: 0
            }
        }
        // True for what's in the system font.
        package var isProse: Bool { self == .prose || self == .note }
    }
}
