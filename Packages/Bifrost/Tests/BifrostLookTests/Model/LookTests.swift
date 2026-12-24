import BifrostLook
import Testing

// The colours of the look the rebuilt windows share can be read where they're used: text by 4.5 to
// 1, and a mark or a stripe by 3 to 1.
@Suite("the look: colours")
struct LookTests {
    private func over(_ tint: TokenColour, _ under: RGB) -> RGB { mix(RGB(tint), tint.a, under) }

    private let page = RGB(Look.page)
    private let sideBar = RGB(Look.sideBar)

    private var plain: [RGB] {
        [page, sideBar, RGB(Look.band), RGB(Look.raised), RGB(Look.field)]
    }

    // A row on the page and in the side bar, in each state it can have.
    private var rows: [RGB] {
        [page, sideBar].flatMap { under in
            [Look.selected, Look.selectedQuiet, Look.hover].map { over($0, under) }
        }
    }

    private var lines: [RGB] { [Look.addedLine, Look.removedLine].map { over($0, page) } }

    @Test(arguments: [
        Look.strong, Look.text, Look.second, Look.accent, Look.passed, Look.failed, Look.needsYou,
        Look.asked, Look.agent,
    ])
    func textCanBeReadOnEverySurface(_ colour: TokenColour) {
        for under in plain + rows + lines {
            #expect(contrast(RGB(colour), under) >= 4.5, "\(RGB(colour)) on \(under)")
        }
    }

    // A merged pull request's badge is only ever on the page.
    @Test func mergedCanBeReadOnThePage() {
        #expect(contrast(RGB(Look.merged), page) >= 4.5)
    }

    // It's for the numbers beside the code and for what an empty field says.
    @Test func faintTextCanBeReadWhereItIsUsed() {
        for under in [page, sideBar, RGB(Look.field)] + lines {
            #expect(contrast(RGB(Look.faint), under) >= 4.5, "faint on \(under)")
        }
    }

    // The stripe of a selected row is told from the row without the keyboard too.
    @Test func theStripeCanBeSeen() {
        for under in [page, sideBar] {
            #expect(contrast(RGB(Look.accent), over(Look.selected, under)) >= 3)
            let quiet = over(Look.selectedQuiet, under)
            #expect(contrast(over(Look.accentQuiet, quiet), quiet) >= 3)
        }
    }
}
