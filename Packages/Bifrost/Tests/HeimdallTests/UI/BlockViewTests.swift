import AppKit
import BifrostLook
import BifrostModuleHostCore
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

// The building block views, hosted in a window that's never ordered front and read through their
// accessibility elements. SwiftUI only builds those while accessibility is on, so the fixture
// turns it on in the environment. It also leaves out whatever is inside a ScrollView here, so
// these tests draw a panel's blocks straight from its Panel node rather than through
// PanelContentView.

// A window that acts as the key window, so a field editor in it has an input context. The tests
// never order it front.
final class BlockTestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

// A function prop as the wire sends it.
func handlerProp(_ id: Int) -> WireValue { .object(["$fn": .number(Double(id))]) }

// A Panel (1) with the id "main" holding the blocks the ops make, with the ones in top placed
// on it in that order.
func panelHolding(_ blocks: [ScreenOp], top: [NodeID]) -> [ScreenOp] {
    [.create(1, .panel, ["id": .string("main")])] + blocks
        + top.map { .place(parent: 1, child: $0, before: nil) }
        + [.place(parent: 0, child: 1, before: nil)]
}

// A block with text nodes under it, which take the IDs just after the block's.
func textBlock(
    _ id: NodeID, _ kind: BlockKind, _ texts: [String], props: [String: WireValue] = [:]
) -> [ScreenOp] {
    var ops: [ScreenOp] = [.create(id, kind, props)]
    for (offset, text) in texts.enumerated() {
        ops.append(.text(id + 1 + offset, text))
        ops.append(.place(parent: id, child: id + 1 + offset, before: nil))
    }
    return ops
}

// A chain of Stacks, each holding the next, with a Text block at the end.
func stackChain(
    from first: NodeID, count: Int, endingIn text: String, textID: NodeID
) -> [ScreenOp] {
    let ids = first..<(first + count)
    var ops = ids.map { ScreenOp.create($0, .stack, [:]) }
    ops += ids.dropLast().map { ScreenOp.place(parent: $0, child: $0 + 1, before: nil) }
    ops += textBlock(textID, .text, [text])
    ops.append(.place(parent: first + count - 1, child: textID, before: nil))
    return ops
}

// One accessibility element as a test reads it. SwiftUI's elements are plain NSObjects that
// answer the accessibility methods without declaring the protocol, so they're read through
// AnyObject lookup.
@MainActor
struct ShownElement {
    let object: AnyObject
    let role: NSAccessibility.Role?
    let label: String?
    let value: String?

    func shows(_ text: String) -> Bool { label == text || value == text }

    func press() -> Bool { object.accessibilityPerformPress?() ?? false }
}

// The blocks of a mirror tree in a window, with every event they send and every List row that
// appears counted.
@MainActor
final class ShownBlocks {
    let mirror = MirrorTree()
    let window: NSWindow
    private(set) var host = NSView()
    private(set) var events: [ModuleEvent] = []
    private(set) var rowsAppeared = 0

    init(_ ops: [ScreenOp], width: Double = 560, height: Double = 420) {
        UITestApp.prepare()
        mirror.apply(CheckedBatch(ops: ops))
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        window = BlockTestWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: frame)
    }

    func show(_ content: some View) {
        let sink = ModuleEventSink { [weak self] event in self?.events.append(event) }
        let rows = ListRowListener { [weak self] _ in self?.rowsAppeared += 1 }
        let view =
            content
            .environment(\.moduleEvents, sink)
            .environment(\.listRowListener, rows)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(host)
        self.host = host
    }

    // The main panel's blocks, drawn from the Panel node itself.
    func showPanel() throws {
        let panel = try #require(mirror.panel("main"))
        show(BlockView(node: panel, depth: 1, limits: .standard))
    }

    func close() { window.close() }

    // Lays the views out until the condition holds, for at most the usual wait limit. SwiftUI
    // applies its changes in the turns of the run loop while the wait sleeps.
    @discardableResult
    func render(
        sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await waitUntil(sourceLocation: sourceLocation) {
            host.layoutSubtreeIfNeeded()
            return condition()
        }
    }

    // Every accessibility element under the host.
    var elements: [ShownElement] {
        var found: [ShownElement] = []
        var next: [AnyObject] = [host]
        while let item = next.popLast() {
            let value: Any? = item.accessibilityValue?() ?? nil
            found.append(
                ShownElement(
                    object: item, role: item.accessibilityRole?() ?? nil,
                    label: item.accessibilityLabel?() ?? nil, value: value as? String))
            let children = (item.accessibilityChildren?() ?? nil) ?? []
            next += children.map { $0 as AnyObject }
        }
        return found
    }

    // The element that shows the text as its label or its value.
    func element(_ text: String) -> ShownElement? {
        elements.first { $0.shows(text) }
    }

    // The first AppKit view of the type under the host.
    func view<T: NSView>(_ type: T.Type) -> T? {
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let found = view as? T { return found }
            next += view.subviews
        }
        return nil
    }
}

@MainActor
@Suite("Building block views", .tags(.window))
struct BlockViewTests {
    // Each block with only the props it can't do without, and one thing inside when it holds
    // anything, passes the tree and takes up some room. ui.json can bring a block that the views
    // only have an empty case for, and this is what notices.
    @Test(arguments: BlockKind.allCases.filter { $0 != .panel })
    func everyKindDrawsFromTheLeastItTakes(_ kind: BlockKind) throws {
        let schema = BlockSchema.of(kind, limits: .standard)
        let needed = schema.required.union(schema.exactlyOne.sorted().prefix(1))
        var props: [String: WireValue] = [:]
        for key in needed { props[key] = try #require(schema.props[key]).least }
        // The batch as a module would send it: the block as 2 on Panel 1, and what's inside it.
        func op(_ name: String, _ rest: WireValue...) -> WireValue {
            .array([.string(name)] + rest)
        }
        var batch = [
            op("create", .number(1), .string("Panel"), .object(["id": .string("main")])),
            op("create", .number(2), .string(kind.rawValue), .object(props)),
            op("append", .number(1), .number(2)), op("append", .number(0), .number(1)),
            op("text", .number(3), .string("Inside")),
        ]
        switch schema.children {
        case .none: batch.removeLast()
        case .text: batch.append(op("append", .number(2), .number(3)))
        case .blocks:
            batch += [
                op("create", .number(4), .string("Text"), .object([:])),
                op("append", .number(4), .number(3)), op("append", .number(2), .number(4)),
            ]
        }
        var tree = ShadowTree(panels: ["main"], limits: .standard)
        let checked = try tree.apply(batch).get()

        let mirror = MirrorTree()
        mirror.apply(checked)
        let node = try #require(mirror.panel("main")?.children.first)
        let view = BlockView(node: node, depth: 2, limits: .standard).frame(width: 300)
        let height = NSHostingView(rootView: view).fittingSize.height
        #expect(height > 0)
    }

    @Test func everyIconIsABifrostIcon() {
        #expect(ModuleIcons.names.allSatisfy { BlockIcons.icon($0) != nil })
        // Bifrost has icons a module can't name.
        #expect(BlockIcons.icon(IconName.settings.rawValue) == nil)
    }

    @Test func badgeTonesUseBifrostColours() {
        // The tones are the ones the shadow tree lets a Badge have.
        let schema = BlockSchema.of(.badge, limits: .standard)
        expectEqual(schema.props["tone"], PropType.choice(BadgeTone.allCases.map(\.rawValue)))
        expectEqual(
            BadgeTone.allCases.map(\.colour),
            [
                ThemeTokens.textDim, ThemeTokens.accent, ThemeTokens.watchGreen,
                ThemeTokens.boxYellow, ThemeTokens.boxRed,
            ])
    }

    // The test module of the host check draws a filter field, a line that shows the filter and
    // cards like this one, where React splits each text with a value in it into two text nodes.
    @Test func theHostCheckPanelDraws() async throws {
        var blocks: [ScreenOp] = [
            .create(2, .stack, ["gap": .number(8)]),
            .create(
                3, .textField,
                ["label": .string("Filter"), "value": .string(""), "onChange": handlerProp(1)]),
            .place(parent: 2, child: 3, before: nil),
        ]
        blocks += textBlock(4, .text, ["Filter: "])
        blocks += [.place(parent: 2, child: 4, before: nil), .create(6, .card, [:])]
        blocks += textBlock(7, .heading, ["Opportunity ", "1"])
        blocks += textBlock(
            10, .text,
            ["Move job ", "1", " to a cheaper model. Saves about ", "5", " minutes each day."])
        blocks += [.create(16, .row, [:])]
        blocks += textBlock(17, .badge, ["low"], props: ["tone": .string("neutral")])
        blocks += textBlock(
            19, .button, ["Liked ", "0"],
            props: ["label": .string("Discuss"), "onPress": handlerProp(2)])
        blocks += [
            .place(parent: 16, child: 17, before: nil), .place(parent: 16, child: 19, before: nil),
            .place(parent: 6, child: 7, before: nil), .place(parent: 6, child: 10, before: nil),
            .place(parent: 6, child: 16, before: nil), .place(parent: 2, child: 6, before: nil),
        ]
        let shown = ShownBlocks(panelHolding(blocks, top: [2]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { shown.element("Liked 0") != nil }
        #expect(shown.element("Opportunity 1") != nil)
        #expect(shown.element("Filter: ") != nil)
        #expect(
            shown.element("Move job 1 to a cheaper model. Saves about 5 minutes each day.") != nil)
        #expect(shown.element("low") != nil)
        // The button shows its text children, and its label prop is its accessibility label.
        let button = try #require(shown.element("Liked 0"))
        expectEqual(button.role, NSAccessibility.Role.button)
        expectEqual(button.label, "Discuss")
    }

    // A Button with no words inside and no icon this build can draw shows its label, drawn just as
    // the words inside would be. With words or an icon the label only names it, so nothing drawn
    // changes.
    @Test(arguments: ["default", "primary", "plain"])
    func aButtonWithNothingInsideShowsItsLabel(style: String) throws {
        let drawn = { (texts: [String], props: [String: WireValue]) throws -> CGImage in
            let mirror = MirrorTree()
            let button = textBlock(2, .button, texts, props: props)
            mirror.apply(CheckedBatch(ops: panelHolding(button, top: [2])))
            let panel = try #require(mirror.panel("main"))
            let renderer = ImageRenderer(
                content: BlockView(node: panel, depth: 1, limits: .standard)
                    .frame(width: 200, height: 60, alignment: .topLeading)
                    .background(Color.gray))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }
        let label = WireValue.string("Save")
        let style = WireValue.string(style)
        let same = { (one: CGImage, other: CGImage) in
            Snapshot.differingPixels(one, other) == 0
        }
        let words = try drawn(["Save"], ["style": style])
        #expect(!same(try drawn([], ["style": style]), words))
        #expect(same(try drawn([], ["style": style, "label": label]), words))
        // A space, then characters that draw as nothing: a zero-width space, a word joiner, a
        // blank braille cell and a Hangul filler.
        for blank in [" ", "\u{200B}", "\u{2060}", "\u{2800}", "\u{3164}"] {
            let shown = try drawn([blank], ["style": style, "label": label])
            #expect(same(shown, words), "U+\(String(blank.unicodeScalars.first!.value, radix: 16))")
        }
        let later = WireValue.string("later-icon")
        #expect(same(try drawn([], ["style": style, "label": label, "icon": later]), words))
        let check = WireValue.string("check")
        let icon = try drawn([], ["style": style, "icon": check])
        #expect(!same(icon, words))
        #expect(same(try drawn([], ["style": style, "label": label, "icon": check]), icon))
        let other = try drawn(["Keep"], ["style": style])
        #expect(!same(other, words))
        #expect(same(try drawn(["Keep"], ["style": style, "label": label]), other))
    }

    @Test func aButtonPressSendsItsHandler() async throws {
        let button = textBlock(2, .button, ["Go"], props: ["onPress": handlerProp(5)])
        let shown = ShownBlocks(panelHolding(button, top: [2]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { shown.element("Go") != nil }
        let element = try #require(shown.element("Go"))
        expectEqual(element.role, NSAccessibility.Role.button)
        #expect(element.press())
        await shown.render { !shown.events.isEmpty }
        expectEqual(shown.events, [ModuleEvent(handler: 5, value: .null, seq: nil)])
    }

    @Test func segmentedAndSelectSendTheChosenValue() async throws {
        func options(_ pairs: [(String, String)]) -> WireValue {
            .array(pairs.map { WireValue.object(["value": .string($0.0), "label": .string($0.1)]) })
        }
        let blocks: [ScreenOp] = [
            .create(
                2, .segmented,
                [
                    "options": options([("day", "Day"), ("week", "Week")]),
                    "value": .string("day"), "onChange": handlerProp(7),
                ]),
            .create(
                3, .select,
                [
                    "options": options([("a", "Apple"), ("b", "Banana"), ("c", "Cherry")]),
                    "value": .string("a"), "label": .string("Fruit"), "onChange": handlerProp(8),
                ]),
        ]
        let shown = ShownBlocks(panelHolding(blocks, top: [2, 3]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render {
            shown.element("Week") != nil && shown.view(NSPopUpButton.self) != nil
        }
        // The option that's already chosen sends nothing.
        #expect(try #require(shown.element("Day")).press())
        #expect(try #require(shown.element("Week")).press())
        await shown.render { !shown.events.isEmpty }
        expectEqual(shown.events, [ModuleEvent(handler: 7, value: .string("week"))])

        let menu = try #require(shown.view(NSPopUpButton.self))
        expectEqual(menu.itemTitles, ["Apple", "Banana", "Cherry"])
        expectEqual(menu.indexOfSelectedItem, 0)
        menu.selectItem(at: 2)
        menu.sendAction(menu.action, to: menu.target)
        expectEqual(shown.events.last, ModuleEvent(handler: 8, value: .string("c")))
        // The menu keeps showing the module's value until the module sends the new one.
        expectEqual(menu.indexOfSelectedItem, 0)
        shown.mirror.apply(CheckedBatch(ops: [.update(3, ["value": .string("c")])]))
        await shown.render { menu.indexOfSelectedItem == 2 }
    }

    // The options under the pointer stay as they are until the menu has closed.
    @Test func newOptionsWaitForAnOpenMenu() async throws {
        func select(_ values: [String]) -> [String: WireValue] {
            let options = values.map {
                WireValue.object(["value": .string($0), "label": .string($0)])
            }
            return ["options": .array(options), "value": .string("a"), "onChange": handlerProp(8)]
        }
        let shown = ShownBlocks(
            panelHolding([.create(2, .select, select(["a", "b"]))], top: [2]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { shown.view(NSPopUpButton.self)?.numberOfItems == 2 }
        let button = try #require(shown.view(NSPopUpButton.self))
        let menu = try #require(button.menu)
        let delegate = try #require(menu.delegate)
        delegate.menuWillOpen?(menu)
        var news = select(["c", "a", "b"])
        news["label"] = .string("New")
        shown.mirror.apply(CheckedBatch(ops: [.update(2, news)]))
        await shown.render { button.accessibilityLabel() == "New" }
        expectEqual(button.itemTitles, ["a", "b"])
        button.selectItem(at: 1)
        delegate.menuDidClose?(menu)
        button.sendAction(button.action, to: button.target)
        expectEqual(shown.events, [ModuleEvent(handler: 8, value: .string("b"))])
        await shown.render { button.itemTitles == ["c", "a", "b"] }
        expectEqual(button.indexOfSelectedItem, 1)
    }

    // The buttons keep their width, so the field after them has no room in the first row.
    @Test func aToolbarWiderThanItsPanelGoesOnToANextRow() async throws {
        let buttons = (0..<5).map { index in
            ScreenOp.create(
                10 + index, .button,
                ["label": .string("A long button \(index)"), "onPress": handlerProp(1)])
        }
        let ids = [NodeID](10..<15) + [20]
        let blocks =
            [ScreenOp.create(2, .toolbar, [:])] + buttons
            + [.create(20, .textField, ["placeholder": .string("Search")])]
            + ids.map { .place(parent: 2, child: $0, before: nil) }
        let shown = ShownBlocks(panelHolding(blocks, top: [2]), width: 300, height: 300)
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { (shown.view(ModuleTextField.self)?.frame.width ?? 0) > 0 }
        let field = try #require(shown.view(ModuleTextField.self))
        let placed = field.convert(field.bounds, to: shown.host)
        #expect(placed.minX >= 0)
        #expect(placed.maxX <= 300)
        #expect(placed.width > 20)
    }

    // The panel is at depth 1 and the cap is 24, so a Text at the end of 22 Stacks (depths 2 to
    // 23) is at 24 and draws, and one at the end of 23 Stacks is at 25 and doesn't.
    @Test func theDepthCapStopsDrawing() async throws {
        expectEqual(ModuleLimits.standard.depth, 24)
        var blocks = textBlock(2, .text, ["top"])
        blocks += stackChain(from: 10, count: 22, endingIn: "at 24", textID: 50)
        blocks += stackChain(from: 60, count: 23, endingIn: "at 25", textID: 90)
        let shown = ShownBlocks(panelHolding(blocks, top: [2, 10, 60]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { shown.element("top") != nil && shown.element("at 24") != nil }
        #expect(shown.element("at 25") == nil)
    }

    // A module can hang thousands of long text nodes on one block, so a block shows at most one
    // long text, cut on a whole character.
    @Test func aBlockShowsAtMostOneLongText() async throws {
        let long = ModuleLimits.standard.longText
        let full = String(repeating: "x", count: long)
        let short = String(repeating: "y", count: long - 1)
        var blocks = textBlock(2, .text, Array(repeating: full, count: 6))
        blocks += textBlock(20, .badge, [short, "\u{1F600}", "z"])
        let shown = ShownBlocks(panelHolding(blocks, top: [2, 20]))
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { shown.element(full) != nil }
        // The emoji would end one unit past the cap, so it's left out whole.
        #expect(shown.element(short) != nil)
        #expect(
            shown.elements.allSatisfy {
                max(($0.value ?? "").utf16.count, ($0.label ?? "").utf16.count) <= long
            })
    }

    // A Select takes the width its label needs, but no more than the panel offers.
    @Test func aLongSelectLabelStaysInsideThePanel() async throws {
        let option = WireValue.object([
            "value": .string("a"), "label": .string(String(repeating: "w", count: 200)),
        ])
        let select = ScreenOp.create(
            2, .select, ["options": .array([option]), "value": .string("a")])
        let shown = ShownBlocks(panelHolding([select], top: [2]), width: 300, height: 200)
        defer { shown.close() }
        try shown.showPanel()
        await shown.render { (shown.view(NSPopUpButton.self)?.frame.width ?? 0) > 0 }
        let menu = try #require(shown.view(NSPopUpButton.self))
        // SwiftUI places an AppKit control by its alignment rect, which sits a few points inside
        // its frame.
        let placed = menu.convert(menu.alignmentRect(forFrame: menu.bounds), to: shown.host)
        #expect(placed.minX >= 0)
        #expect(placed.maxX <= 300)
    }
}

extension PropType {
    // The least a prop of this type takes.
    fileprivate var least: WireValue {
        switch self {
        case .text, .line: .string("a")
        case .int(let range): .number(Double(range.lowerBound))
        case .bool: .bool(true)
        case .choice(let names): .string(names[0])
        case .icon: .string("check")
        case .options(let range):
            .array(
                (0..<range.lowerBound).map {
                    .object(["value": .string("\($0)"), "label": .string("a")])
                })
        case .handler: handlerProp(1)
        case .cards: .array([])
        case .link: .string("https://example.com/")
        case .slackRef:
            .object(["channel": .string("C0123ABCD"), "ts": .string("1733740000.000100")])
        }
    }
}
