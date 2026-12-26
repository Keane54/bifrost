import BifrostModuleHostCore

// Heimdall's copy of a module's tree. Every batch the module sends is checked here before any of
// it reaches the screen, and a batch is taken whole or not at all, so what's on screen is always a
// tree that passed.
package struct ShadowTree: Sendable {
    private enum Content: Sendable {
        case root
        case text(String)
        case block(BlockKind, [String: WireValue])
    }

    private struct Node: Sendable {
        var content: Content
        var parent: NodeID?
        var children: [NodeID] = []
        var hidden = false
    }

    private let panels: Set<String>
    private let limits: ModuleLimits
    private let schemas: [BlockKind: BlockSchema]
    private var nodes: [NodeID: Node] = [0: Node(content: .root)]
    // Nodes that have been made but not placed yet. A batch can build a subtree before it hangs
    // it on the tree, but a batch that ends with any of these left over is refused.
    private var loose: Set<NodeID> = []
    // The node that draws each manifest panel, so no panel is drawn twice.
    private var panelNodes: [String: NodeID] = [:]
    // What each change of the batch being checked takes to undo. It's empty between batches.
    private var undo: [Undo] = []
    // The UTF-16 units of every string in the tree, loose nodes included: text nodes and every
    // string inside a prop, nested ones such as an option's label too. setNode and setContent keep
    // it in step with the nodes, and rollBack() puts it back along with them.
    package private(set) var textUnits = 0

    // One change to the tree, as its undo: a node made (nil) or dropped (the node), a field's old
    // value, a child put in or taken out of a parent's list, and the old loose and panel entries.
    // Children are undone by their index rather than by keeping the old list, so an edit never
    // copies a parent's whole list of children.
    private enum Undo: Sendable {
        case node(NodeID, Node?)
        case content(NodeID, Content)
        case parent(NodeID, NodeID?)
        case hidden(NodeID, Bool)
        case inserted(parent: NodeID, at: Int)
        case removed(parent: NodeID, child: NodeID, at: Int)
        case loose(NodeID, Bool)
        case panel(String, NodeID?)
    }

    package init(panels: Set<String>, limits: ModuleLimits) {
        self.panels = panels
        self.limits = limits
        schemas = Dictionary(
            uniqueKeysWithValues: BlockKind.allCases.map {
                ($0, BlockSchema.of($0, limits: limits))
            })
    }

    // The nodes in the tree, text nodes included and the root left out.
    package var nodeCount: Int { nodes.count - 1 }

    // Checks a batch op by op on the tree itself, logging how to undo each change, and rolls
    // the lot back when an op fails, something is left unplaced or the tree ends over the node cap
    // or the text budget. So a refused batch leaves the tree as it was, and a batch costs what its
    // ops cost rather than the size of the tree. Both are checked once the batch is done, as a
    // renderer can make the new rows before it removes the old, such as when they move to another
    // list. Until then opsPerBatch bounds how far over the tree can be.
    package mutating func apply(_ ops: [WireValue]) -> Result<CheckedBatch, BatchRefusal> {
        guard ops.count <= limits.opsPerBatch else { return .failure(.tooManyOps) }
        undo = []
        defer { undo = [] }
        do throws(BatchRefusal) {
            var checked: [ScreenOp] = []
            checked.reserveCapacity(ops.count)
            for (index, value) in ops.enumerated() {
                checked.append(try check(ScreenOp.decode(value, at: index), at: index))
            }
            guard nodeCount <= limits.nodes else { throw BatchRefusal.tooManyNodes }
            if let id = loose.min() { throw BatchRefusal.detached(id) }
            guard textUnits <= limits.textBudget else { throw BatchRefusal.tooMuchText }
            return .success(CheckedBatch(ops: checked))
        } catch {
            rollBack()
            return .failure(error)
        }
    }

    // The ops that build this tree from nothing, in the order a renderer sends a new subtree:
    // each node, then each child's own subtree and the place that hangs it on. A panel that comes
    // back draws from this. At most three ops a node keeps it inside the standard op cap.
    package func snapshot() -> CheckedBatch {
        var ops: [ScreenOp] = []
        ops.reserveCapacity(nodes.count * 2)
        for child in nodes[0]?.children ?? [] {
            build(child, into: &ops)
            ops.append(.place(parent: 0, child: child, before: nil))
        }
        return CheckedBatch(ops: ops)
    }

    private func build(_ id: NodeID, into ops: inout [ScreenOp]) {
        guard let node = nodes[id] else { return }
        switch node.content {
        case .root: return
        case .text(let text): ops.append(.text(id, text))
        case .block(let kind, let props): ops.append(.create(id, kind, props))
        }
        if node.hidden { ops.append(.hide(id)) }
        for child in node.children {
            build(child, into: &ops)
            ops.append(.place(parent: id, child: child, before: nil))
        }
    }

    // Checks one op and applies it to this tree. The op that comes back is what the mirror gets,
    // which for a create is its props without the nulls.
    private mutating func check(_ op: ScreenOp, at index: Int) throws(BatchRefusal) -> ScreenOp {
        switch op {
        case .create(let id, let kind, let props):
            try checkFree(id)
            var kept: [String: WireValue] = [:]
            for (key, value) in props.sorted(by: { $0.key < $1.key }) where value != .null {
                guard let type = schema(kind).props[key] else {
                    throw .unknownProp(id, shown(key))
                }
                try type.check(value, key: key, node: id, limits: limits)
                kept[key] = value
            }
            try checkRequired(kept, of: kind, node: id)
            if kind == .panel { try claimPanel(kept, for: id, from: nil) }
            setNode(id, Node(content: .block(kind, kept)))
            setLoose(id, true)
            return .create(id, kind, kept)
        case .text(let id, let text):
            try checkFree(id)
            try checkText(
                text, max: limits.longText, lines: true, node: id, tooLong: .badOp(index: index))
            setNode(id, Node(content: .text(text)))
            setLoose(id, true)
        case .place(let parent, let child, let before):
            try place(child, in: parent, before: before)
        case .remove(let parent, let child):
            guard nodes[parent] != nil else { throw .missingNode(parent) }
            guard let node = nodes[child] else { throw .missingNode(child) }
            guard node.parent == parent else { throw .badChild(parent: parent, child: child) }
            removeChild(child, from: parent)
            drop(child)
        case .update(let id, let changes):
            try update(id, with: changes, at: index)
        case .setText(let id, let text):
            guard let node = nodes[id] else { throw .missingNode(id) }
            guard case .text = node.content else { throw .badOp(index: index) }
            try checkText(
                text, max: limits.longText, lines: true, node: id, tooLong: .badOp(index: index))
            setContent(.text(text), of: id)
        case .hide(let id):
            guard nodes[id] != nil else { throw .missingNode(id) }
            setHidden(true, of: id)
        case .unhide(let id):
            guard nodes[id] != nil else { throw .missingNode(id) }
            setHidden(false, of: id)
        }
        return op
    }

    private func schema(_ kind: BlockKind) -> BlockSchema {
        schemas[kind] ?? BlockSchema.of(kind, limits: limits)
    }

    // A new node needs an ID nothing else has.
    private func checkFree(_ id: NodeID) throws(BatchRefusal) {
        guard nodes[id] == nil else { throw .duplicateID(id) }
    }

    // Every required prop is there, and of the props a block needs exactly one of, one is, so
    // a SourceLink with neither target or both is refused, at its create and at an update that
    // takes one away or adds the other.
    private func checkRequired(_ props: [String: WireValue], of kind: BlockKind, node: NodeID)
        throws(BatchRefusal)
    {
        let rules = schema(kind)
        for key in rules.required.sorted() where props[key] == nil {
            throw .badProp(node, key)
        }
        let one = rules.exactlyOne.sorted()
        if let first = one.first, one.filter({ props[$0] != nil }).count != 1 {
            throw .badProp(node, first)
        }
    }

    // A Panel draws one of the manifest's panels, and no two Panels can draw the same one. An
    // update can move a Panel to another panel id, which frees the one it had.
    private mutating func claimPanel(
        _ props: [String: WireValue], for node: NodeID, from old: [String: WireValue]?
    ) throws(BatchRefusal) {
        guard case .string(let panel)? = props["id"] else { return }
        guard panels.contains(panel), (panelNodes[panel] ?? node) == node else {
            throw .badPanel(shown(panel))
        }
        if case .string(let previous)? = old?["id"], previous != panel {
            setPanel(previous, nil)
        }
        setPanel(panel, node)
    }

    private mutating func update(
        _ id: NodeID, with changes: [String: WireValue?], at index: Int
    ) throws(BatchRefusal) {
        guard let node = nodes[id] else { throw .missingNode(id) }
        guard case .block(let kind, let old) = node.content else { throw .badOp(index: index) }
        var props = old
        for (key, change) in changes.sorted(by: { $0.key < $1.key }) {
            guard let type = schema(kind).props[key] else {
                throw .unknownProp(id, shown(key))
            }
            if let change {
                try type.check(change, key: key, node: id, limits: limits)
            }
            props[key] = change
        }
        try checkRequired(props, of: kind, node: id)
        if kind == .panel { try claimPanel(props, for: id, from: old) }
        setContent(.block(kind, props), of: id)
    }

    // Hangs a child on a parent, before one of the parent's children or at the end. Placing a
    // child that's already the parent's own moves it, which is how a renderer reorders, but a
    // node never moves to another parent.
    private mutating func place(_ child: NodeID, in parent: NodeID, before: NodeID?)
        throws(BatchRefusal)
    {
        // Only the parent's content is read here, as holding a copy of its node would make the
        // edit below copy the parent's whole list of children.
        guard let parentContent = nodes[parent]?.content else { throw .missingNode(parent) }
        guard let childNode = nodes[child] else { throw .missingNode(child) }
        guard fits(childNode.content, under: parentContent) else {
            throw .badChild(parent: parent, child: child)
        }
        if let before {
            guard let beforeNode = nodes[before] else { throw .missingNode(before) }
            guard before != child, beforeNode.parent == parent else {
                throw .badChild(parent: parent, child: before)
            }
        }
        switch childNode.parent {
        case .none:
            try checkCycleAndDepth(child, under: parent)
            setLoose(child, false)
            setParent(parent, of: child)
        case .some(let current) where current == parent:
            removeChild(child, from: parent)
        case .some:
            throw .badChild(parent: parent, child: child)
        }
        var at = nodes[parent]?.children.count ?? 0
        if let before, let index = nodes[parent]?.children.firstIndex(of: before) { at = index }
        insertChild(child, in: parent, at: at)
    }

    // The root takes only Panels, a Panel goes only under the root, and every other block takes
    // what its schema says.
    private func fits(_ child: Content, under parent: Content) -> Bool {
        switch (parent, child) {
        case (.root, .block(.panel, _)): true
        case (.block(let kind, _), .text): schema(kind).children == .text
        case (.block(let kind, _), .block(let childKind, _)):
            childKind != .panel && schema(kind).children == .blocks
        default: false
        }
    }

    // A node placed for the first time brings its whole subtree. The walk up from the parent finds
    // a cycle (the child is above its new parent) and the parent's depth, and the walk down finds
    // how deep the subtree goes. A loose subtree's top counts as depth 1, as only a Panel can go
    // under the root, so the real depth is checked again when the subtree is hung on the tree.
    // Both walks stop at the depth cap.
    private func checkCycleAndDepth(_ child: NodeID, under parent: NodeID) throws(BatchRefusal) {
        var depth = 0
        var current = parent
        while current != 0 {
            if current == child { throw .cycle(child) }
            guard let up = nodes[current]?.parent else {
                depth += 1
                break
            }
            depth += 1
            if depth > limits.depth { throw .tooDeep }
            current = up
        }
        // How far below the child its subtree can reach.
        let room = limits.depth - depth - 1
        guard room >= 0 else { throw .tooDeep }
        var pending: [(id: NodeID, level: Int)] = [(id: child, level: 0)]
        while let next = pending.popLast() {
            guard let children = nodes[next.id]?.children, !children.isEmpty else { continue }
            guard next.level < room else { throw .tooDeep }
            pending.append(contentsOf: children.map { (id: $0, level: next.level + 1) })
        }
    }

    // Forgets a node and everything under it, which frees their IDs and any panel they drew.
    private mutating func drop(_ top: NodeID) {
        var pending = [top]
        while let id = pending.popLast() {
            guard let node = nodes[id] else { continue }
            setNode(id, nil)
            pending.append(contentsOf: node.children)
            if case .block(.panel, let props) = node.content,
                case .string(let panel)? = props["id"], panelNodes[panel] == id
            {
                setPanel(panel, nil)
            }
        }
    }

    // Every change to the tree goes through these, so each one logs its undo first. A node's
    // strings only change with the node or its content, so those two keep textUnits.

    private mutating func setNode(_ id: NodeID, _ node: Node?) {
        let old = nodes[id]
        undo.append(.node(id, old))
        textUnits += Self.units(in: node?.content) - Self.units(in: old?.content)
        nodes[id] = node
    }

    private mutating func setContent(_ content: Content, of id: NodeID) {
        guard let old = nodes[id]?.content else { return }
        undo.append(.content(id, old))
        textUnits += Self.units(in: content) - Self.units(in: old)
        nodes[id]?.content = content
    }

    private mutating func setParent(_ parent: NodeID?, of id: NodeID) {
        guard let node = nodes[id] else { return }
        undo.append(.parent(id, node.parent))
        nodes[id]?.parent = parent
    }

    private mutating func setHidden(_ hidden: Bool, of id: NodeID) {
        guard let node = nodes[id] else { return }
        undo.append(.hidden(id, node.hidden))
        nodes[id]?.hidden = hidden
    }

    private mutating func insertChild(_ child: NodeID, in parent: NodeID, at index: Int) {
        undo.append(.inserted(parent: parent, at: index))
        nodes[parent]?.children.insert(child, at: index)
    }

    private mutating func removeChild(_ child: NodeID, from parent: NodeID) {
        guard let index = nodes[parent]?.children.firstIndex(of: child) else { return }
        undo.append(.removed(parent: parent, child: child, at: index))
        nodes[parent]?.children.remove(at: index)
    }

    private mutating func setLoose(_ id: NodeID, _ isLoose: Bool) {
        undo.append(.loose(id, loose.contains(id)))
        if isLoose { loose.insert(id) } else { loose.remove(id) }
    }

    private mutating func setPanel(_ panel: String, _ node: NodeID?) {
        undo.append(.panel(panel, panelNodes[panel]))
        panelNodes[panel] = node
    }

    // Undoes the batch's changes, newest first, which leaves every node, list, entry and the
    // text count exactly as they were before the batch.
    private mutating func rollBack() {
        while let change = undo.popLast() {
            switch change {
            case .node(let id, let node):
                textUnits += Self.units(in: node?.content) - Self.units(in: nodes[id]?.content)
                nodes[id] = node
            case .content(let id, let content):
                textUnits += Self.units(in: content) - Self.units(in: nodes[id]?.content)
                nodes[id]?.content = content
            case .parent(let id, let parent): nodes[id]?.parent = parent
            case .hidden(let id, let hidden): nodes[id]?.hidden = hidden
            case .inserted(let parent, let index): nodes[parent]?.children.remove(at: index)
            case .removed(let parent, let child, let index):
                nodes[parent]?.children.insert(child, at: index)
            case .loose(let id, let wasLoose):
                if wasLoose { loose.insert(id) } else { loose.remove(id) }
            case .panel(let panel, let node): panelNodes[panel] = node
            }
        }
    }

    // The units a node's content counts towards the budget.
    private static func units(in content: Content?) -> Int {
        switch content {
        case .text(let text)?: text.utf16.count
        case .block(_, let props)?: props.values.reduce(0) { $0 + units(in: $1) }
        case .root?, nil: 0
        }
    }

    // Every string inside a prop's value counts, however deep, so a block whose prop holds an
    // array of objects needs no counting of its own. The keys are the schema's, so they don't.
    private static func units(in value: WireValue) -> Int {
        switch value {
        case .string(let text): text.utf16.count
        case .array(let items): items.reduce(0) { $0 + units(in: $1) }
        case .object(let fields): fields.values.reduce(0) { $0 + units(in: $1) }
        case .null, .bool, .number: 0
        }
    }
}
