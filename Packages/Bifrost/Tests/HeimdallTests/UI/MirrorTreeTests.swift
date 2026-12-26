import BifrostModuleHostCore
import BifrostTestSupport
import Observation
import Synchronization
import Testing

@testable import Heimdall

// The mirror tree is the main actor's copy of a module's tree, with one observable object per
// node, so a change only redraws the views that read the node it changed.

// The tree under a node as one line, to compare whole trees: each node's ID and kind (a text
// node shows its text), its props in key order, "hidden" when it's hidden, and its children in
// brackets.
@MainActor
func outline(_ node: MirrorNode) -> String {
    var line = "\(node.id)"
    switch node.kind {
    case .root: line += " root"
    case .text: line += " \"\(node.text)\""
    case .block(let kind): line += " \(kind.rawValue)"
    }
    for (key, value) in node.props.sorted(by: { $0.key < $1.key }) {
        switch value {
        case .string(let text): line += " \(key)=\"\(text)\""
        case .number(let number): line += " \(key)=\(number)"
        default: line += " \(key)=\(value)"
        }
    }
    if node.hidden { line += " hidden" }
    if !node.children.isEmpty {
        line += " [" + node.children.map { outline($0) }.joined(separator: ", ") + "]"
    }
    return line
}

// A Panel (1) on the root holding a Text block (2) with one text node (3).
func panelOps(_ panel: String, text: String) -> [ScreenOp] {
    [
        .create(1, .panel, ["id": .string(panel)]),
        .create(2, .text, [:]),
        .text(3, text),
        .place(parent: 2, child: 3, before: nil),
        .place(parent: 1, child: 2, before: nil),
        .place(parent: 0, child: 1, before: nil),
    ]
}

// A Panel (1) holding a Stack (2) of Loading blocks with these IDs, each labelled with its ID.
private func stackOps(_ ids: [Int]) -> [ScreenOp] {
    var ops: [ScreenOp] = [.create(1, .panel, ["id": .string("main")]), .create(2, .stack, [:])]
    for id in ids {
        ops.append(.create(id, .loading, ["label": .string("\(id)")]))
        ops.append(.place(parent: 2, child: id, before: nil))
    }
    ops.append(.place(parent: 1, child: 2, before: nil))
    ops.append(.place(parent: 0, child: 1, before: nil))
    return ops
}

@MainActor
@Suite("Mirror tree")
struct MirrorTreeTests {
    @Test func theMirrorAppliesEveryOp() {
        let mirror = MirrorTree()
        mirror.apply(
            CheckedBatch(ops: [
                .create(1, .panel, ["id": .string("main")]),
                .create(2, .stack, ["gap": .number(4)]),
                .create(3, .text, [:]),
                .text(4, "hello"),
                .place(parent: 3, child: 4, before: nil),
                .create(5, .badge, ["tone": .string("accent")]),
                .text(6, "new"),
                .place(parent: 5, child: 6, before: nil),
                .create(7, .heading, ["level": .number(1)]),
                .text(8, "gone"),
                .place(parent: 7, child: 8, before: nil),
                .place(parent: 2, child: 3, before: nil),
                .place(parent: 2, child: 7, before: nil),
                .place(parent: 2, child: 5, before: 3),
                .place(parent: 1, child: 2, before: nil),
                .place(parent: 0, child: 1, before: nil),
                .remove(parent: 2, child: 7),
                .update(2, ["gap": nil, "align": .string("center")]),
                .setText(4, "hello again"),
                .hide(5),
                .hide(3),
                .unhide(3),
            ]))
        expectEqual(
            outline(mirror.root),
            #"0 root [1 Panel id="main" [2 Stack align="center" "#
                + #"[5 Badge tone="accent" hidden [6 "new"], 3 Text [4 "hello again"]]]]"#)
    }

    @Test func aMoveKeepsTheSameNode() throws {
        let mirror = MirrorTree()
        mirror.apply(CheckedBatch(ops: stackOps([3, 4, 5])))
        let stack = try #require(mirror.panel("main")?.children.first)
        let moved = try #require(stack.children.last)
        mirror.apply(CheckedBatch(ops: [.place(parent: 2, child: 5, before: 3)]))
        expectEqual(stack.children.map(\.id), [5, 3, 4])
        #expect(stack.children.first === moved)
        mirror.apply(CheckedBatch(ops: [.place(parent: 2, child: 5, before: nil)]))
        expectEqual(stack.children.map(\.id), [3, 4, 5])
        #expect(stack.children.last === moved)
        // A move forward, where the anchor's index drops by one once the child is taken out.
        let first = try #require(stack.children.first)
        mirror.apply(CheckedBatch(ops: [.place(parent: 2, child: 3, before: 5)]))
        expectEqual(stack.children.map(\.id), [4, 3, 5])
        #expect(stack.children.dropFirst().first === first)
    }

    // A first batch can hang thousands of new rows on one list. A new child goes on without a
    // look through the list for it, which the set of unplaced nodes makes possible.
    @Test func aBigFirstBatchPlacesEveryRowInOrder() throws {
        let mirror = MirrorTree()
        let rows = Array(3...5_000)
        var ops: [ScreenOp] = [.create(1, .panel, ["id": .string("main")]), .create(2, .list, [:])]
        for row in rows {
            ops += [.create(row, .loading, [:]), .place(parent: 2, child: row, before: nil)]
        }
        mirror.apply(CheckedBatch(ops: Array(ops.prefix(4))))
        expectEqual(mirror.unplaced, [1, 2])
        ops += [.place(parent: 1, child: 2, before: nil), .place(parent: 0, child: 1, before: nil)]
        mirror.apply(CheckedBatch(ops: Array(ops.dropFirst(4))))
        let list = try #require(mirror.panel("main")?.children.first)
        expectEqual(list.children.map(\.id), rows)
        #expect(mirror.unplaced.isEmpty)
    }

    // A removed node and everything under it leave the tree's map, so nothing keeps them.
    @Test func aRemoveFreesTheSubtree() throws {
        let mirror = MirrorTree()
        mirror.apply(CheckedBatch(ops: panelOps("main", text: "bye")))
        weak var block: MirrorNode?
        weak var text: MirrorNode?
        do {
            let panel = try #require(mirror.panel("main"))
            block = panel.children.first
            text = panel.children.first?.children.first
        }
        let bothThere = block != nil && text != nil
        #expect(bothThere)
        mirror.apply(CheckedBatch(ops: [.remove(parent: 1, child: 2)]))
        #expect(block == nil)
        #expect(text == nil)
        expectEqual(mirror.panel("main")?.children.isEmpty, true)
    }

    @Test func aChangeRedrawsOnlyItsNode() throws {
        let mirror = MirrorTree()
        mirror.apply(CheckedBatch(ops: stackOps([3, 4])))
        let stack = try #require(mirror.panel("main")?.children.first)
        let a = try #require(stack.children.first)
        let b = try #require(stack.children.last)
        let changes = Mutex(0)
        withObservationTracking {
            _ = a.props
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        mirror.apply(CheckedBatch(ops: [.update(4, ["label": .string("b")])]))
        expectEqual(b.string("label"), "b")
        expectEqual(changes.withLock { $0 }, 0)
        mirror.apply(CheckedBatch(ops: [.update(3, ["label": .string("a")])]))
        expectEqual(changes.withLock { $0 }, 1)
    }

    // An update can move a Panel to another free id, so the lookup reads the id it has now.
    @Test func aPanelIsFoundByItsCurrentID() throws {
        let mirror = MirrorTree()
        mirror.apply(CheckedBatch(ops: panelOps("main", text: "hi")))
        let panel = try #require(mirror.panel("main"))
        mirror.apply(CheckedBatch(ops: [.update(1, ["id": .string("side")])]))
        #expect(mirror.panel("side") === panel)
        #expect(mirror.panel("main") == nil)
    }

    @Test func aResetDrawsTheSnapshotAndAClearEmptiesTheTree() {
        let mirror = MirrorTree()
        mirror.apply(CheckedBatch(ops: stackOps([3])))
        mirror.reset(
            ScreenAttach(generation: 3, snapshot: CheckedBatch(ops: panelOps("side", text: "hi"))))
        expectEqual(mirror.generation, 3)
        expectEqual(outline(mirror.root), #"0 root [1 Panel id="side" [2 Text [3 "hi"]]]"#)
        mirror.clear()
        expectEqual(mirror.generation, 0)
        #expect(mirror.root.children.isEmpty)
        #expect(mirror.panel("side") == nil)
    }

    // The person's text lives on the field's node and nowhere in a snapshot, so the same run's
    // next snapshot has to leave the node alone. A new run gives the same id to anything.
    @Test func aResetKeepsTheFieldsOfTheSameRun() throws {
        func attach(_ generation: Int, _ props: [String: WireValue]) -> ScreenAttach {
            ScreenAttach(
                generation: generation,
                snapshot: CheckedBatch(ops: panelHolding([.create(2, .textField, props)], top: [2]))
            )
        }
        let mirror = MirrorTree()
        mirror.reset(attach(1, [:]))
        let field = try #require(mirror.panel("main")?.children.first)
        field.typed = "abc"
        field.typedSeq = 3
        mirror.apply(CheckedBatch(ops: [.hide(2)]))
        mirror.reset(attach(2, ["value": .string("a")]))
        #expect(mirror.panel("main")?.children.first === field)
        expectEqual(field.string("value"), "a")
        #expect(!field.hidden)
        expectEqual(field.typed, "abc")
        expectEqual(field.typedSeq, 3)
        // Both ways a new run comes in: over the old tree, and after a clear.
        mirror.awaitFirstReset()
        mirror.reset(attach(1, [:]))
        let next = try #require(mirror.panel("main")?.children.first)
        #expect(next !== field)
        mirror.clear()
        mirror.reset(attach(1, [:]))
        #expect(mirror.panel("main")?.children.first !== next)
    }

    @Test func theReadersOnlyReadTheirOwnType() {
        let button = MirrorNode(
            id: 1, kind: .block(.button),
            props: [
                "label": .string("Go"), "disabled": .bool(true),
                "onPress": .object(["$fn": .number(5)]),
            ])
        expectEqual(button.string("label"), "Go")
        expectEqual(button.bool("disabled"), true)
        expectEqual(button.handler("onPress"), 5)
        #expect(button.int("label") == nil)
        #expect(button.string("onPress") == nil)
        #expect(button.handler("label") == nil)
        #expect(button.string("icon") == nil)
        let field = MirrorNode(
            id: 2, kind: .block(.textField),
            props: ["maxLength": .number(2000), "valueSeq": .number(2.5)])
        expectEqual(field.int("maxLength"), 2000)
        #expect(field.int("valueSeq") == nil)
    }
}
