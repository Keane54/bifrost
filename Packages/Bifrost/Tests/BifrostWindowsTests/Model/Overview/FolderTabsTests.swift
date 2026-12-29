import BifrostTestSupport
import Testing

@testable import BifrostLayout
@testable import BifrostLook
@testable import BifrostWindows

// Where the folder tabs of an Overview go (docs/behaviour/overview.md, "Folder tabs"), in all four
// forms.
@Suite("folder tabs")
struct FolderTabsTests {
    private static let forms = TabsPosition.allCases.flatMap { position in
        TabsSize.allCases.map { OverviewLook(style: .tabs, position: position, size: $0) }
    }
    private static let others: [FolderTabs.Label] = [
        .init(.heading(.newResponse), nameWidth: 101, countWidth: 7),
        .init(.heading(.working), nameWidth: 51, countWidth: 14),
        .init(.heading(.pulls), nameWidth: 94, countWidth: 14),
        .init(.heading(.idle), nameWidth: 29, countWidth: 7),
        .init(.heading(.parked), nameWidth: 43, countWidth: 7),
    ]

    private static func urgent(_ count: Int) -> [FolderTabs.Label] {
        (0..<count).map {
            .init(.spot(.row("s\($0)")), nameWidth: Double(60 + $0 * 37 % 160))
        }
    }

    private static func tabs(
        _ count: Int, w: Double = 1180, h: Double = 780, _ look: OverviewLook
    ) -> FolderTabs {
        FolderTabs(
            urgent: urgent(count), others: others, in: LayoutSize(w: w, h: h), look: look,
            moreWidth: 80)
    }

    @Test(arguments: forms)
    func everythingIsInTheStripAndNothingOverlaps(_ look: OverviewLook) {
        for count in [0, 1, 4, 9, 40] {
            for (w, h) in [(1180.0, 780.0), (640, 500), (420, 300), (240, 160)] {
                let plan = Self.tabs(count, w: w, h: h, look)
                let about = "\(count) in \(w) by \(h)"
                let isTop = look.position == .top
                for tab in plan.tabs {
                    #expect(
                        tab.rect.x >= plan.strip.x && tab.rect.y >= plan.strip.y
                            && tab.rect.x + tab.rect.w <= plan.strip.x + plan.strip.w
                            && tab.rect.y + tab.rect.h <= plan.strip.y + plan.strip.h,
                        "\(tab.target) is outside: \(about)")
                }
                for (one, next) in zip(plan.tabs, plan.tabs.dropFirst()) {
                    let end = isTop ? one.rect.x + one.rect.w : one.rect.y + one.rect.h
                    #expect(
                        end <= (isTop ? next.rect.x : next.rect.y), "\(next.target): \(about)")
                }
                // Each one that needs attention has a tab, or is in the number of the last.
                let shown = plan.tabs.filter { if case .spot = $0.target { true } else { false } }
                expectEqual(shown.count + plan.hidden, count, "\(about)")
                let first = Self.urgent(count).prefix(shown.count)
                expectEqual(shown.map(\.target), first.map(\.target))
                expectEqual(plan[.more(.attention)] != nil, plan.hidden > 0, "\(about)")
                for other in Self.others { #expect(plan[other.target] != nil, "\(about)") }
            }
        }
    }

    // They start at the one end, and the categories stay at the other.
    @Test func aNewSessionPushesNothingAside() {
        for look in Self.forms where look != OverviewLook(style: .tabs) {
            let (before, after) = (Self.tabs(2, look), Self.tabs(3, look))
            for tab in before.tabs { expectEqual(after[tab.target]?.rect, tab.rect) }
        }
        // With names along the top the categories stay too, and the sessions give up some width.
        let look = OverviewLook(style: .tabs)
        for other in Self.others {
            expectEqual(Self.tabs(9, look)[other.target]?.rect.y, 4)
            expectEqual(
                Self.tabs(1, look)[other.target]?.rect, Self.tabs(3, look)[other.target]?.rect)
        }
    }

    // What's drawn is never a fraction of a unit narrower than its words.
    @Test func aNameIsNotCutOffWhileThereIsRoom() {
        let labels = Self.others.map {
            FolderTabs.Label($0.target, nameWidth: $0.nameWidth - 0.6, countWidth: 7.2)
        }
        for w in stride(from: 1180.0, through: 1190, by: 0.3) {
            let plan = FolderTabs(
                urgent: [.init(.spot(.row("s0")), nameWidth: 60.3)], others: labels,
                in: LayoutSize(w: w, h: 780), look: OverviewLook(style: .tabs), moreWidth: 80)
            #expect((plan[.spot(.row("s0"))]?.rect.w ?? 0) >= 60.3 + 47)
            for label in labels {
                #expect((plan[label.target]?.rect.w ?? 0) >= label.nameWidth + 7.2 + 55)
            }
        }
    }

    // A session that waits says more than the name of a category.
    @Test func theCategoriesLoseTheirNamesFirst() {
        let look = OverviewLook(style: .tabs)
        let plan = Self.tabs(3, w: 700, look)
        #expect(plan[.spot(.row("s0"))]?.hasName == true)
        #expect(plan[.heading(.working)]?.hasName == false)
        #expect(Self.tabs(3, look)[.heading(.working)]?.hasName == true)
    }

    @Test func compactHasOnlySigns() {
        for look in Self.forms where look.size == .compact {
            #expect(Self.tabs(4, look).tabs.allSatisfy { !$0.hasName })
        }
    }

    @Test func theStripIsAlongTheTopOrTheRightEdge() {
        let sizes = Self.forms.map { Self.tabs(1, $0).strip }
        expectEqual(sizes[0], LayoutRect(x: 0, y: 0, w: 1180, h: 33))
        expectEqual(sizes[1], sizes[0])
        expectEqual(sizes[2], LayoutRect(x: 970, y: 0, w: 210, h: 780))
        expectEqual(sizes[3], LayoutRect(x: 1142, y: 0, w: 38, h: 780))
    }
}
