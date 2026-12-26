import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The shadow tree checks every batch a module sends before anything reaches the screen.

// A batch from its JSON, the way a host line carries it.
private func batch(_ json: String) throws -> [WireValue] {
    try JSONDecoder().decode([WireValue].self, from: Data(json.utf8))
}

private func number(_ value: Int) -> WireValue { .number(Double(value)) }

private func create(_ id: Int, _ type: String, _ props: [String: WireValue] = [:]) -> WireValue {
    .array([.string("create"), number(id), .string(type), .object(props)])
}

private func text(_ id: Int, _ value: String) -> WireValue {
    .array([.string("text"), number(id), .string(value)])
}

private func append(_ parent: Int, _ child: Int) -> WireValue {
    .array([.string("append"), number(parent), number(child)])
}

private func remove(_ parent: Int, _ child: Int) -> WireValue {
    .array([.string("remove"), number(parent), number(child)])
}

private func hide(_ id: Int) -> WireValue {
    .array([.string("hide"), number(id)])
}

private func setText(_ id: Int, _ value: String) -> WireValue {
    .array([.string("setText"), number(id), .string(value)])
}

private func handler(_ id: Int) -> WireValue { .object(["$fn": number(id)]) }

// One card of a DiscussButton, as the wire sends it.
private func card(_ label: String, _ text: String) -> WireValue {
    .object(["label": .string(label), "text": .string(text)])
}

// A checked op back in its wire form, so a snapshot can go to a fresh tree.
private func wire(_ op: ScreenOp) -> WireValue {
    switch op {
    case .create(let id, let kind, let props):
        create(id, kind.rawValue, props)
    case .text(let id, let value):
        text(id, value)
    case .place(let parent, let child, nil):
        append(parent, child)
    case .place(let parent, let child, let before?):
        .array([.string("insert"), number(parent), number(child), number(before)])
    case .remove(let parent, let child):
        .array([.string("remove"), number(parent), number(child)])
    case .update(let id, let changes):
        .array([.string("update"), number(id), .object(changes.mapValues { $0 ?? .null })])
    case .setText(let id, let value):
        setText(id, value)
    case .hide(let id):
        hide(id)
    case .unhide(let id):
        .array([.string("unhide"), number(id)])
    }
}

// The tree most tests start from: Panel 1 ("main") holds Stack 2, which holds Text 3 (with the
// text node 4) and Stat 5.
private let baseJSON = #"""
    [["create",1,"Panel",{"id":"main"}],["create",2,"Stack",{"gap":4}],
    ["create",3,"Text",{}],["text",4,"hi"],["append",3,4],["append",2,3],
    ["create",5,"Stat",{"label":"Runs","value":"3"}],["append",2,5],
    ["append",1,2],["append",0,1]]
    """#

private func baseTree() throws -> ShadowTree {
    var tree = ShadowTree(panels: ["main", "side"], limits: .standard)
    _ = try tree.apply(batch(baseJSON)).get()
    return tree
}

// Panel 1 ("main") holding an empty Text 2, for the text budget tests.
private let panelWithText: [WireValue] = [
    create(1, "Panel", ["id": .string("main")]), create(2, "Text"), append(1, 2), append(0, 1),
]

// The children of a node, in order, as the tree's snapshot places them.
private func children(of parent: Int, in tree: ShadowTree) -> [Int] {
    var found: [Int] = []
    for case .place(parent, let child, _) in tree.snapshot().ops { found.append(child) }
    return found
}

// A sketch of a module's tree, which goes out the way the renderer sends a new subtree: each node,
// then each child's own subtree and its append.
private enum Sketch {
    case block(String, [String: WireValue], [Sketch])
    case text(String)
}

private func send(_ sketch: Sketch, next: inout Int, into ops: inout [WireValue]) -> Int {
    let id = next
    next += 1
    switch sketch {
    case .text(let value):
        ops.append(text(id, value))
    case .block(let type, let props, let children):
        ops.append(create(id, type, props))
        for child in children {
            let childID = send(child, next: &next, into: &ops)
            ops.append(append(id, childID))
        }
    }
    return id
}

@Suite("Shadow tree")
struct ShadowTreeTests {
    // The host check's first tree: a text field, a filter line and 50 cards, each with a heading,
    // a line of text and a row with a badge and a button.
    @Test func theHostCheckTreeIsAccepted() throws {
        let effort = ["low", "medium", "high"]
        let cards: [Sketch] = (0..<50).map { index in
            let heading: Sketch = .block(
                "Heading", [:], [.text("Opportunity "), .text("\(index + 1)")])
            let line: Sketch = .block(
                "Text", [:],
                [
                    .text("Move job "), .text("\(index + 1)"),
                    .text(" to a cheaper model. Saves about "), .text("\((index * 7) % 40 + 5)"),
                    .text(" minutes each day."),
                ])
            let badge: Sketch = .block(
                "Badge", ["tone": .string("neutral")], [.text(effort[index % 3])])
            let button: Sketch = .block(
                "Button", ["label": .string("Discuss"), "onPress": handler(index + 2)],
                [.text("Liked "), .text("0")])
            return .block("Card", [:], [heading, line, .block("Row", [:], [badge, button])])
        }
        let field: Sketch = .block(
            "TextField", ["label": .string("Filter"), "value": .string(""), "onChange": handler(1)],
            [])
        let filterLine: Sketch = .block("Text", [:], [.text("Filter: "), .text("")])
        let app: Sketch = .block(
            "Panel", ["id": .string("main")],
            [.block("Stack", ["gap": number(8)], [field, filterLine] + cards)])
        var ops: [WireValue] = []
        var next = 1
        let panel = send(app, next: &next, into: &ops)
        ops.append(append(0, panel))
        var tree = ShadowTree(panels: ["main"], limits: .standard)
        let checked = try tree.apply(ops).get()
        expectEqual(checked.ops.count, ops.count)
        expectEqual(tree.nodeCount, 806)
    }

    // Each row runs on its own copy of the base tree. A nil refusal means the batch passes.
    @Test func eachBadBatchIsRefused() throws {
        let rows: [(String, String, BatchRefusal?)] = [
            ("unknown op", #"[["move",2,3]]"#, .badOp(index: 0)),
            ("too few fields", #"[["hide",2],["append",2]]"#, .badOp(index: 1)),
            ("unknown block", #"[["create",10,"Marquee",{}]]"#, .unknownBlock("Marquee")),
            (
                "unknown prop", #"[["create",10,"Stack",{"colour":"red"}]]"#,
                .unknownProp(10, "colour")
            ),
            ("wrong prop type", #"[["create",10,"Stack",{"gap":"4"}]]"#, .badProp(10, "gap")),
            ("LF in a label", #"[["create",10,"Loading",{"label":"a\nb"}]]"#, .hiddenCharacter(10)),
            ("U+202E in a text node", #"[["text",10,"a\u202Eb"]]"#, .hiddenCharacter(10)),
            (
                "U+202E in a short prop", #"[["create",10,"Card",{"title":"a\u202Eb"}]]"#,
                .hiddenCharacter(10)
            ),
            (
                "U+202E in an option label",
                #"[["create",10,"Select",{"options":[{"value":"a","label":"A\u202E"}]}]]"#,
                .hiddenCharacter(10)
            ),
            ("U+202E in an update", #"[["update",5,{"label":"a\u202Eb"}]]"#, .hiddenCharacter(5)),
            ("LF and tab in a text node", #"[["text",10,"a\nb\tc"],["append",3,10]]"#, nil),
            ("int out of range", #"[["create",10,"Stack",{"gap":33}]]"#, .badProp(10, "gap")),
            (
                "choice not listed", #"[["create",10,"Stack",{"align":"middle"}]]"#,
                .unknownValue(10, "align")
            ),
            (
                "choice of the wrong type", #"[["create",10,"Stack",{"align":1}]]"#,
                .badProp(10, "align")
            ),
            (
                "unknown prop in an update", #"[["update",5,{"colour":"red"}]]"#,
                .unknownProp(5, "colour")
            ),
            (
                "handler not {$fn: n}", #"[["create",10,"Button",{"onPress":{"fn":1}}]]"#,
                .badProp(10, "onPress")
            ),
            (
                "icon not listed", #"[["create",10,"Button",{"icon":"rocket"}]]"#,
                .unknownValue(10, "icon")
            ),
            (
                "option value twice",
                #"""
                [["create",10,"Select",
                {"options":[{"value":"a","label":"A"},{"value":"a","label":"B"}]}]]
                """#,
                .badProp(10, "options")
            ),
            ("id 0", #"[["create",0,"Stack",{}]]"#, .badID),
            ("id 1.5", #"[["create",1.5,"Stack",{}]]"#, .badID),
            ("id 2^31", #"[["create",2147483648,"Stack",{}]]"#, .badID),
            ("create of an existing id", #"[["create",2,"Stack",{}]]"#, .duplicateID(2)),
            (
                "text node under Stack", #"[["text",10,"x"],["append",2,10]]"#,
                .badChild(parent: 2, child: 10)
            ),
            (
                "block under Text", #"[["create",10,"Stack",{}],["append",3,10]]"#,
                .badChild(parent: 3, child: 10)
            ),
            (
                "Panel under Stack", #"[["create",10,"Panel",{"id":"side"}],["append",2,10]]"#,
                .badChild(parent: 2, child: 10)
            ),
            (
                "Stack under the root", #"[["create",10,"Stack",{}],["append",0,10]]"#,
                .badChild(parent: 0, child: 10)
            ),
            (
                "Panel id not in the manifest",
                #"[["create",10,"Panel",{"id":"other"}],["append",0,10]]"#, .badPanel("other")
            ),
            (
                "same Panel id twice", #"[["create",10,"Panel",{"id":"main"}],["append",0,10]]"#,
                .badPanel("main")
            ),
            (
                "append of an ancestor",
                #"""
                [["create",10,"Card",{}],["create",11,"Stack",{}],
                ["append",10,11],["append",11,10]]
                """#,
                .cycle(10)
            ),
            (
                "child moved to another parent",
                #"[["create",10,"Card",{}],["append",2,10],["append",10,5]]"#,
                .badChild(parent: 10, child: 5)
            ),
            (
                "insert before a non-child", #"[["text",10,"x"],["insert",3,10,5]]"#,
                .badChild(parent: 3, child: 5)
            ),
            ("remove of a non-child", #"[["remove",2,4]]"#, .badChild(parent: 2, child: 4)),
            ("update of a missing node", #"[["update",99,{"gap":1}]]"#, .missingNode(99)),
            ("setText of a missing node", #"[["setText",99,"x"]]"#, .missingNode(99)),
            ("hide of a missing node", #"[["hide",99]]"#, .missingNode(99)),
            ("setText of a block", #"[["setText",2,"x"]]"#, .badOp(index: 0)),
            ("a node left unplaced", #"[["create",10,"Stack",{}]]"#, .detached(10)),
            ("required prop nulled", #"[["update",5,{"label":null}]]"#, .badProp(5, "label")),
        ]
        // Stack 2 is at depth 2, so 23 stacks below it reach depth 25. One batch hangs each on as
        // it's made, the other builds the chain loose and hangs it on last, as a renderer does.
        let deepFromTheTop = (10..<33).flatMap {
            [create($0, "Stack"), append($0 == 10 ? 2 : $0 - 1, $0)]
        }
        let deepFromTheBottom =
            (10..<33).map { create($0, "Stack") }
            + (10..<32).reversed().map { append($0, $0 + 1) } + [append(2, 10)]
        let built: [(String, [WireValue], BatchRefusal?)] = [
            (
                "short text of 201",
                [create(10, "Card", ["title": .string(String(repeating: "a", count: 201))])],
                .badProp(10, "title")
            ),
            (
                "5,001 nodes",
                (10..<10 + 4_996).flatMap { [create($0, "Toolbar"), append(2, $0)] },
                .tooManyNodes
            ),
            ("depth 25 from the top", deepFromTheTop, .tooDeep),
            ("depth 25 from the bottom", deepFromTheBottom, .tooDeep),
            ("20,001 ops", Array(repeating: hide(2), count: 20_001), .tooManyOps),
            (
                "exactly 5,000 nodes",
                (10..<10 + 4_995).flatMap { [create($0, "Toolbar"), append(2, $0)] }, nil
            ),
            ("exactly 20,000 ops", Array(repeating: hide(2), count: 20_000), nil),
        ]
        var all: [(String, [WireValue], BatchRefusal?)] = []
        for (label, json, refusal) in rows { all.append((label, try batch(json), refusal)) }
        for (label, ops, refusal) in all + built {
            var tree = try baseTree()
            let result = tree.apply(ops)
            switch (result, refusal) {
            case (.failure(let got), let want?):
                expectEqual(got, want, "\(label)")
            case (.success, nil):
                break
            default:
                Issue.record("\(label): \(result)")
            }
        }
    }

    // React makes the rows again when they move to another list, and it gets to the upper list
    // first, so for a moment the tree holds them twice. Only what the batch leaves behind counts.
    @Test func rowsThatMoveBetweenListsCountOnce() throws {
        var tree = try baseTree()
        let rows = 10..<10 + 3_000
        _ = try tree.apply(rows.flatMap { [create($0, "Toolbar"), append(2, $0)] }).get()
        let before = tree.nodeCount
        let made = rows.flatMap { [create($0 + 5_000, "Toolbar"), append(2, $0 + 5_000)] }
        _ = try tree.apply(made + rows.map { remove(2, $0) }).get()
        expectEqual(tree.nodeCount, before)
        // One that keeps both is still refused, and leaves the tree as it was.
        let kept = rows.flatMap { [create($0, "Toolbar"), append(2, $0)] }
        expectEqual(tree.apply(kept), .failure(.tooManyNodes))
        expectEqual(tree.nodeCount, before)
    }

    // The deepest a tree can go, depth 24, passes both ways.
    @Test func aTreeOfTheFullDepthIsAccepted() throws {
        let fromTheTop = (10..<32).flatMap {
            [create($0, "Stack"), append($0 == 10 ? 2 : $0 - 1, $0)]
        }
        let fromTheBottom =
            (10..<32).map { create($0, "Stack") }
            + (10..<31).reversed().map { append($0, $0 + 1) } + [append(2, 10)]
        for ops in [fromTheTop, fromTheBottom] {
            var tree = try baseTree()
            _ = try tree.apply(ops).get()
            expectEqual(tree.nodeCount, 27)
        }
    }

    // A field's value takes up to fieldMax UTF-16 units, past the long-text cap.
    @Test func aFieldValueOfTheFieldCapPasses() throws {
        for key in ["value", "defaultValue"] {
            var tree = try baseTree()
            let full = String(repeating: "a", count: 10_000)
            let accepted = tree.apply([
                create(10, "TextField", [key: .string(full)]), append(2, 10),
            ])
            #expect((try? accepted.get()) != nil, "\(key)")
            let over = tree.apply([
                create(11, "TextField", [key: .string(full + "a")]), append(2, 11),
            ])
            expectEqual(over, .failure(.badProp(11, key)), "\(key)")
        }
    }

    // An emoji is two UTF-16 units, so 8,000 of them are 16,000 units, past the long-text cap.
    @Test func longTextCountsUTF16Units() throws {
        let emoji = String(repeating: "🚀", count: 8_000)
        var tree = try baseTree()
        let node = tree.apply([text(10, emoji), append(3, 10)])
        expectEqual(node, .failure(.badOp(index: 0)))
        let detail = tree.apply([
            create(10, "EmptyState", ["title": .string("None"), "detail": .string(emoji)]),
            append(2, 10),
        ])
        expectEqual(detail, .failure(.badProp(10, "detail")))
        let plain = tree.apply([text(10, String(repeating: "a", count: 8_000)), append(3, 10)])
        #expect((try? plain.get()) != nil)
    }

    // The budget is lowered to 104 here, as the Panel's id "main" takes 4 units, which leaves
    // 100 for the text. It's checked once the batch is done, so a batch can shrink one text and
    // grow another.
    @Test func aTreeOverTheTextBudgetIsRefused() throws {
        var limits = ModuleLimits.standard
        limits.textBudget = 104
        var tree = ShadowTree(panels: ["main"], limits: limits)
        _ = try tree.apply(panelWithText).get()
        _ = try tree.apply([text(3, String(repeating: "a", count: 60)), append(2, 3)]).get()
        _ = try tree.apply([text(4, String(repeating: "b", count: 40)), append(2, 4)]).get()
        expectEqual(tree.textUnits, 104)
        let before = tree.snapshot()
        expectEqual(tree.apply([text(5, "c"), append(2, 5)]), .failure(.tooMuchText))
        let longer = setText(4, String(repeating: "b", count: 41))
        expectEqual(tree.apply([longer]), .failure(.tooMuchText))
        expectEqual(tree.snapshot(), before)
        expectEqual(tree.textUnits, 104)
        let shorter = setText(4, String(repeating: "b", count: 39))
        _ = try tree.apply([shorter, text(5, "c"), append(2, 5)]).get()
        expectEqual(tree.textUnits, 104)
    }

    // Every string a prop holds counts, nested ones such as an option's value and label
    // included, a remove gives back the units of the whole subtree, and a refused batch leaves
    // the count exactly as it was.
    @Test func theBudgetCountsPropsAndFreesOnRemove() throws {
        var tree = try baseTree()
        // "main", "hi", "Runs" and "3".
        expectEqual(tree.textUnits, 11)
        _ = try tree.apply(
            batch(
                #"""
                [["create",10,"Card",{"title":"Plans"}],
                ["create",11,"TextField",{"label":"Name","value":"abc"}],
                ["create",12,"Select",{"options":[{"value":"a","label":"Apple"}]}],
                ["append",10,11],["append",10,12],["append",2,10]]
                """#)
        ).get()
        expectEqual(tree.textUnits, 11 + 5 + 4 + 3 + 1 + 5)
        let edits = try batch(#"[["update",10,{"title":"Plan"}],["update",11,{"value":null}]]"#)
        _ = try tree.apply(edits).get()
        expectEqual(tree.textUnits, 11 + 4 + 4 + 1 + 5)
        _ = try tree.apply(batch(#"[["remove",2,10]]"#)).get()
        expectEqual(tree.textUnits, 11)
        let refused = try batch(
            #"""
            [["create",10,"Card",{"title":"Again"}],["append",2,10],["setText",4,"a longer text"],
            ["update",5,{"label":"Runs today"}],["remove",2,3],["create",13,"Marquee",{}]]
            """#)
        expectEqual(tree.apply(refused), .failure(.unknownBlock("Marquee")))
        expectEqual(tree.textUnits, 11)
    }

    // A tree of 5,000 nodes of 8,000 units each would be 40 million units for the panels to lay
    // out. Under the standard budget of 400,000 the tree takes 49 of them, as the Panel's id takes
    // 4 units, and refuses the 50th.
    @Test func theStandardBudgetStopsTheSlowTree() throws {
        var tree = ShadowTree(panels: ["main"], limits: .standard)
        _ = try tree.apply(panelWithText).get()
        let long = String(repeating: "a", count: 8_000)
        var placed = 0
        var refusal: BatchRefusal?
        for id in 3..<3 + 4_998 {
            switch tree.apply([text(id, long), append(2, id)]) {
            case .success: placed += 1
            case .failure(let error): refusal = error
            }
            if refusal != nil { break }
        }
        expectEqual(placed, 49)
        expectEqual(refusal, .tooMuchText)
        expectEqual(tree.textUnits, 4 + 49 * 8_000)
    }

    @Test func aRefusedBatchLeavesTheTreeAsItWas() throws {
        var tree = try baseTree()
        let before = tree.snapshot()
        // Every kind of change before the bad op: a create and a place, a move, field edits, a
        // panel moved to another id, removes, a node left loose, and a panel claimed again.
        let ops = try batch(
            #"""
            [["create",10,"Card",{"title":"New"}],["append",2,10],["update",2,{"gap":8}],
            ["insert",2,5,3],["hide",3],["setText",4,"changed"],["update",1,{"id":"side"}],
            ["remove",2,5],["create",13,"Card",{}],["remove",0,1],
            ["create",11,"Panel",{"id":"main"}],["append",0,11],["create",12,"Marquee",{}]]
            """#)
        let result = tree.apply(ops)
        expectEqual(result, .failure(.unknownBlock("Marquee")))
        expectEqual(tree.snapshot(), before)
        expectEqual(tree.nodeCount, 5)
        // Nothing of the refused batch is left: its IDs are free, node 13 isn't loose any more,
        // Panel 1 still draws "main" and "side" is free again.
        _ = try tree.apply(batch(#"[["create",10,"Card",{}],["append",2,10]]"#)).get()
        expectEqual(tree.nodeCount, 6)
        let again = try tree.apply(batch(#"[["create",11,"Panel",{"id":"main"}]]"#))
        expectEqual(again, .failure(.badPanel("main")))
        _ = try tree.apply(batch(#"[["create",14,"Panel",{"id":"side"}],["append",0,14]]"#)).get()
        expectEqual(tree.nodeCount, 7)
    }

    // A batch refused only at its end, for a node left loose, is undone the same way.
    @Test func aBatchRefusedAtItsEndIsUndoneToo() throws {
        var tree = try baseTree()
        let before = tree.snapshot()
        let ops = try batch(
            #"""
            [["update",2,{"gap":8}],["insert",2,5,3],["hide",4],["remove",1,2],
            ["create",10,"Stack",{}]]
            """#)
        let result = tree.apply(ops)
        expectEqual(result, .failure(.detached(10)))
        expectEqual(tree.snapshot(), before)
        expectEqual(tree.nodeCount, 5)
        // An unhide of a node an earlier batch hid, a prop set to null, and an ID removed and made
        // again are undone as well.
        _ = try tree.apply(batch(#"[["hide",3]]"#)).get()
        let hidden = tree.snapshot()
        let more = try batch(
            #"""
            [["unhide",3],["update",2,{"gap":null}],["remove",2,5],
            ["create",5,"Stat",{"label":"New","value":"1"}],["append",2,5],
            ["create",11,"Stack",{}]]
            """#)
        expectEqual(tree.apply(more), .failure(.detached(11)))
        expectEqual(tree.snapshot(), hidden)
        expectEqual(tree.nodeCount, 5)
    }

    @Test func anUpdateMovesAPanelAndFreesItsOldID() throws {
        var tree = try baseTree()
        _ = try tree.apply(batch(#"[["update",1,{"id":"side"}]]"#)).get()
        _ = try tree.apply(batch(#"[["create",9,"Panel",{"id":"main"}],["append",0,9]]"#)).get()
        let taken = try tree.apply(batch(#"[["create",10,"Panel",{"id":"side"}]]"#))
        expectEqual(taken, .failure(.badPanel("side")))
        expectEqual(tree.nodeCount, 6)
    }

    // A renderer never reuses an ID, but a removed node's ID is free at once, even later in the
    // same batch, and so is a removed Panel's manifest panel.
    @Test func aRemoveAndCreateOfOneIDInOneBatchPasses() throws {
        var tree = try baseTree()
        let stat = try tree.apply(
            batch(
                #"""
                [["remove",2,5],["create",5,"Stat",{"label":"New","value":"1"}],["append",2,5]]
                """#)
        ).get()
        expectEqual(stat.ops.count, 3)
        expectEqual(tree.nodeCount, 5)
        let fresh: ScreenOp = .create(5, .stat, ["label": .string("New"), "value": .string("1")])
        #expect(tree.snapshot().ops.contains(fresh))
        _ = try tree.apply(
            batch(#"[["remove",0,1],["create",1,"Panel",{"id":"main"}],["append",0,1]]"#)
        ).get()
        expectEqual(tree.nodeCount, 1)
    }

    // A refusal carries at most 64 Unicode scalars of a module's name, however few characters
    // they make, with any hidden characters taken out first.
    @Test func aRefusalCutsAModulesNameOnScalars() throws {
        let marks = "a" + String(repeating: "\u{0301}", count: 500_000)
        var tree = try baseTree()
        let result = tree.apply([create(10, marks)])
        var name = ""
        if case .failure(.unknownBlock(let cut)) = result { name = cut }
        expectEqual(name.unicodeScalars.count, 64)
        expectEqual(name.unicodeScalars.first, "a")
        expectEqual(shown("Mar\u{202E}quee"), "Marquee")
    }

    @Test func removeFreesTheSubtree() throws {
        var tree = try baseTree()
        let removed = try tree.apply(batch(#"[["remove",1,2]]"#)).get()
        expectEqual(removed.ops, [.remove(parent: 1, child: 2)])
        expectEqual(tree.nodeCount, 1)
        _ = try tree.apply(
            batch(
                #"""
                [["create",2,"Stack",{}],["create",3,"Text",{}],["text",4,"again"],
                ["append",3,4],["append",2,3],["append",1,2]]
                """#)
        ).get()
        expectEqual(tree.nodeCount, 4)
        // Removing a Panel frees its manifest panel for another Panel node.
        _ = try tree.apply(batch(#"[["remove",0,1]]"#)).get()
        expectEqual(tree.nodeCount, 0)
        _ = try tree.apply(batch(#"[["create",9,"Panel",{"id":"main"}],["append",0,9]]"#)).get()
        expectEqual(tree.nodeCount, 1)
    }

    // A renderer reorders by placing a child again, before another child or at the end.
    @Test func aMoveInsideAParentKeepsTheNode() throws {
        var tree = try baseTree()
        let moved = try tree.apply(batch(#"[["insert",2,5,3]]"#)).get()
        expectEqual(moved.ops, [.place(parent: 2, child: 5, before: 3)])
        expectEqual(children(of: 2, in: tree), [5, 3])
        _ = try tree.apply(batch(#"[["append",2,5]]"#)).get()
        expectEqual(children(of: 2, in: tree), [3, 5])
        expectEqual(tree.nodeCount, 5)
    }

    @Test func hideAndUnhideAreRecorded() throws {
        var tree = try baseTree()
        let hidden = try tree.apply(batch(#"[["hide",3],["hide",4]]"#)).get()
        expectEqual(hidden.ops, [.hide(3), .hide(4)])
        #expect(tree.snapshot().ops.contains(.hide(3)))
        #expect(tree.snapshot().ops.contains(.hide(4)))
        _ = try tree.apply(batch(#"[["unhide",3]]"#)).get()
        #expect(!tree.snapshot().ops.contains(.hide(3)))
        #expect(tree.snapshot().ops.contains(.hide(4)))
    }

    @Test func aSnapshotRebuildsTheSameTree() throws {
        var tree = try baseTree()
        _ = try tree.apply(
            batch(
                #"""
                [["hide",5],["update",2,{"align":"center"}],["create",6,"Panel",{"id":"side"}],
                ["create",7,"Button",{"label":"Go","onPress":{"$fn":1}}],["text",8,"Go"],
                ["append",7,8],["append",6,7],["append",0,6],["insert",2,5,3]]
                """#)
        ).get()
        var copy = ShadowTree(panels: ["main", "side"], limits: .standard)
        _ = try copy.apply(tree.snapshot().ops.map(wire)).get()
        expectEqual(copy.snapshot(), tree.snapshot())
        expectEqual(copy.nodeCount, tree.nodeCount)
    }

    // MARK: The DiscussButton

    // A DiscussButton takes a title, a label, up to eight cards and disabled, a card's text can
    // run over lines, and the cards reach the mirror as the module sent them. Only the title is
    // needed, and 80 units is the longest it can be.
    @Test func aDiscussButtonIsAccepted() throws {
        var tree = try baseTree()
        let props: [String: WireValue] = [
            "title": .string("Flaky login tests"), "label": .string("Talk it over"),
            "cards": .array((1...8).map { card("Card \($0)", "Line one\n\tLine two") }),
            "disabled": .bool(false),
        ]
        let checked = try tree.apply([create(10, "DiscussButton", props), append(2, 10)]).get()
        expectEqual(checked.ops.first, .create(10, .discussButton, props))
        let title = String(repeating: "a", count: 80)
        let plain = create(11, "DiscussButton", ["title": .string(title)])
        #expect((try? tree.apply([plain, append(2, 11)]).get()) != nil)
    }

    // Each row adds its props to a DiscussButton titled Look, on its own copy of the base tree.
    // The card rules are the discuss.request call's, and a hidden character refuses the node, as
    // it does in any other prop.
    @Test func badCardsAreRefused() throws {
        let good = card("Idea", "Look at this")
        let rows: [(String, [String: WireValue], BatchRefusal)] = [
            (
                "nine cards", ["cards": .array(Array(repeating: good, count: 9))],
                .badProp(10, "cards")
            ),
            (
                "a long label", ["cards": .array([card(String(repeating: "a", count: 41), "x")])],
                .badProp(10, "cards")
            ),
            ("an empty text", ["cards": .array([card("Idea", "")])], .badProp(10, "cards")),
            (
                "a card that isn't an object", ["cards": .array([.string("Idea")])],
                .badProp(10, "cards")
            ),
            (
                "a card with another key",
                [
                    "cards": .array([
                        .object(["label": .string("Idea"), "text": .string("x"), "id": number(1)])
                    ])
                ],
                .badProp(10, "cards")
            ),
            ("cards that aren't an array", ["cards": good], .badProp(10, "cards")),
            ("LF in a card's label", ["cards": .array([card("a\nb", "x")])], .badProp(10, "cards")),
            (
                "U+202E in a card's text", ["cards": .array([card("Idea", "a\u{202E}b")])],
                .hiddenCharacter(10)
            ),
            ("an empty title", ["title": .string("")], .badProp(10, "title")),
            (
                "a title of 81", ["title": .string(String(repeating: "a", count: 81))],
                .badProp(10, "title")
            ),
            ("no title", ["title": .null], .badProp(10, "title")),
            ("a handler", ["onPress": handler(1)], .unknownProp(10, "onPress")),
        ]
        for (label, change, refusal) in rows {
            var tree = try baseTree()
            let props = ["title": WireValue.string("Look")].merging(change) { $1 }
            let result = tree.apply([create(10, "DiscussButton", props), append(2, 10)])
            expectEqual(result, .failure(refusal), "\(label)")
        }
        // It holds nothing, not even text.
        var tree = try baseTree()
        let holding = [
            create(10, "DiscussButton", ["title": .string("Look")]), text(11, "x"),
            append(10, 11), append(2, 10),
        ]
        expectEqual(tree.apply(holding), .failure(.badChild(parent: 10, child: 11)))
    }

    // MARK: The SourceLink

    // A SourceLink needs exactly one target: an href the link rule takes or a slack ref. Both or
    // neither is refused when it's made, and so is an update that takes its one target away or
    // adds the other, while an update that swaps one for the other in one go passes.
    @Test func aSourceLinkNeedsExactlyOneTarget() throws {
        let href = WireValue.string("https://example.com/a?b=c")
        let slack = WireValue.object([
            "channel": .string("C0123ABCD"), "ts": .string("1733740000.000100"),
            "thread": .null,
        ])
        let label = WireValue.string("Open")
        var tree = try baseTree()
        let web = create(10, "SourceLink", ["label": label, "href": href, "disabled": .bool(true)])
        let checked = try tree.apply([web, append(2, 10)]).get()
        let kept: [String: WireValue] = ["label": label, "href": href, "disabled": .bool(true)]
        expectEqual(checked.ops.first, .create(10, .sourceLink, kept))
        let message = create(11, "SourceLink", ["label": label, "slack": slack])
        #expect((try? tree.apply([message, append(2, 11)]).get()) != nil)

        for props: [String: WireValue] in [
            ["label": label], ["label": label, "href": href, "slack": slack],
            ["label": label, "href": .null, "slack": .null],
        ] {
            var fresh = try baseTree()
            expectEqual(
                fresh.apply([create(12, "SourceLink", props), append(2, 12)]),
                .failure(.badProp(12, "href")), "\(props)")
        }
        func update(_ id: Int, _ changes: [String: WireValue]) -> WireValue {
            .array([.string("update"), number(id), .object(changes)])
        }
        expectEqual(tree.apply([update(10, ["href": .null])]), .failure(.badProp(10, "href")))
        expectEqual(tree.apply([update(10, ["slack": slack])]), .failure(.badProp(10, "href")))
        #expect((try? tree.apply([update(10, ["href": .null, "slack": slack])]).get()) != nil)
        // A label is needed, with something in it and on one line.
        let labels: [(WireValue, BatchRefusal)] = [
            (.null, .badProp(12, "label")), (.string(""), .badProp(12, "label")),
            (.string("a\nb"), .hiddenCharacter(12)),
        ]
        for (bad, refusal) in labels {
            var fresh = try baseTree()
            let link = create(12, "SourceLink", ["label": bad, "href": href])
            expectEqual(fresh.apply([link, append(2, 12)]), .failure(refusal), "\(bad)")
        }
    }

    // An href the link rule refuses is a bad prop, and a hidden character in one refuses the
    // node, as it does in any other prop. A slack ref with a key it doesn't take, without its ts,
    // or with an id that isn't Slack's is a bad prop too, and so is a handler.
    @Test func aSlackRefWithAnExtraKeyIsRefused() throws {
        let ref: [String: WireValue] = [
            "channel": .string("C0123ABCD"), "ts": .string("1733740000.000100"),
        ]
        let rows: [(String, [String: WireValue], BatchRefusal)] = [
            ("http", ["href": .string("http://example.com/")], .badProp(10, "href")),
            ("a port", ["href": .string("https://example.com:8443/")], .badProp(10, "href")),
            ("U+202E", ["href": .string("https://example.com/\u{202E}")], .hiddenCharacter(10)),
            ("a number", ["href": .number(1)], .badProp(10, "href")),
            (
                "an extra key",
                ["slack": .object(ref.merging(["team": .string("T0123ABCD")]) { $1 })],
                .badProp(10, "slack")
            ),
            ("no ts", ["slack": .object(["channel": .string("C0123ABCD")])], .badProp(10, "slack")),
            (
                "a channel's name",
                ["slack": .object(ref.merging(["channel": .string("general")]) { $1 })],
                .badProp(10, "slack")
            ),
            (
                "U+200B in the ts",
                [
                    "slack": .object(
                        ref.merging(["ts": .string("1733740000.0001\u{200B}00")]) { $1 })
                ],
                .hiddenCharacter(10)
            ),
            ("a string", ["slack": .string("C0123ABCD")], .badProp(10, "slack")),
            (
                "a handler", ["href": .string("https://example.com/"), "onPress": handler(1)],
                .unknownProp(10, "onPress")
            ),
        ]
        for (name, props, refusal) in rows {
            var tree = try baseTree()
            let all = ["label": WireValue.string("Open")].merging(props) { $1 }
            expectEqual(
                tree.apply([create(10, "SourceLink", all), append(2, 10)]), .failure(refusal),
                "\(name)")
        }
        // It holds nothing, not even text.
        var tree = try baseTree()
        let holding = [
            create(10, "SourceLink", ["label": .string("Open"), "slack": .object(ref)]),
            text(11, "x"), append(10, 11), append(2, 10),
        ]
        expectEqual(tree.apply(holding), .failure(.badChild(parent: 10, child: 11)))
    }

    // R4: the title, the label and each card's label and text all count towards the text
    // budget, so cards can't take a tree past it. The budget is lowered to 104 here, as the
    // Panel's id "main" takes 4 units.
    @Test func cardTextCountsInTheBudget() throws {
        var tree = try baseTree()
        let button = create(
            10, "DiscussButton",
            [
                "title": .string("Look"), "label": .string("Talk"),
                "cards": .array([card("Idea", "abc"), card("Notes", "de\nf")]),
            ])
        _ = try tree.apply([button, append(2, 10)]).get()
        expectEqual(tree.textUnits, 11 + 4 + 4 + 4 + 3 + 5 + 4)

        var limits = ModuleLimits.standard
        limits.textBudget = 104
        var small = ShadowTree(panels: ["main"], limits: limits)
        _ = try small.apply(panelWithText).get()
        func cards(_ units: Int) -> WireValue {
            .array([card("Idea", String(repeating: "a", count: units))])
        }
        let full = create(3, "DiscussButton", ["title": .string("Look"), "cards": cards(92)])
        _ = try small.apply([full, append(1, 3)]).get()
        expectEqual(small.textUnits, 104)
        let over = WireValue.array([.string("update"), number(3), .object(["cards": cards(93)])])
        expectEqual(small.apply([over]), .failure(.tooMuchText))
        expectEqual(small.textUnits, 104)
    }
}
