import BifrostModuleHostCore
import Observation

// What a node of a module's tree is: the root, a building block, or a text node.
package enum NodeKind: Sendable, Equatable {
    case root, block(BlockKind), text
}

// One node of a module's tree on the main actor. Each node is its own observable object and the
// tree only ever edits the nodes an op names, so a change redraws just the views that read it.
@MainActor
@Observable
package final class MirrorNode: Identifiable {
    package let id: NodeID
    package let kind: NodeKind
    package var props: [String: WireValue]
    // The text of a text node, and empty for every other kind.
    package var text: String
    package var children: [MirrorNode]
    package var hidden: Bool
    // The seq of the last edit typed into a field, so the field can hold back a module value
    // that's older than what the person typed.
    package var typedSeq: Int
    // The text the person left in a field, or nil while it shows a value of the module's. It
    // outlives the field's view, which goes when the panel hides or a list drops the row, so a
    // new view starts from it. Nothing draws it, so it isn't observed.
    @ObservationIgnored package var typed: String?

    package init(
        id: NodeID, kind: NodeKind, props: [String: WireValue] = [:], text: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.props = props
        self.text = text
        children = []
        hidden = false
        typedSeq = 0
    }

    // The readers give nil for a prop that's missing or of another type. The shadow tree has
    // already checked every prop against its block's schema, so that only happens for an
    // optional prop the module left out.

    package func string(_ key: String) -> String? {
        guard case .string(let value)? = props[key] else { return nil }
        return value
    }

    package func int(_ key: String) -> Int? {
        guard case .number(let value)? = props[key] else { return nil }
        return Int(exactly: value)
    }

    package func bool(_ key: String) -> Bool? {
        guard case .bool(let value)? = props[key] else { return nil }
        return value
    }

    // The handler ID of a function prop, which comes as {"$fn": n}.
    package func handler(_ key: String) -> Int? {
        guard case .object(let fields)? = props[key], case .number(let value)? = fields["$fn"]
        else { return nil }
        return Int(exactly: value)
    }
}

// The main actor's copy of a module's tree, which the building block views draw. It takes only
// batches the shadow tree has passed, so every op fits, but an op that somehow doesn't is skipped
// rather than trusted.
//
// generation is the attach the tree was last reset to. The frame clock gives the tree only the
// batches sent under that attach, as older ones are already in the snapshot and newer ones wait
// for their own reset.
@MainActor
@Observable
package final class MirrorTree {
    package let root: MirrorNode
    package private(set) var generation = 0
    // Every node but the root by its ID, including nodes a batch has made but not placed yet.
    @ObservationIgnored private var nodes: [NodeID: MirrorNode] = [:]
    // The nodes a batch has made but not placed yet. A new child can't be in any list, so placing
    // one never looks through its parent's children, and a first batch of thousands of rows
    // costs what its ops cost.
    @ObservationIgnored private(set) var unplaced: Set<NodeID> = []
    // The text fields from before a reset, while its snapshot goes in.
    @ObservationIgnored private var kept: [NodeID: MirrorNode] = [:]
    // The frame clock's nudge after a reset, as batches that waited for the new generation can go
    // on the next frame.
    @ObservationIgnored var onReset: (@MainActor () -> Void)?

    package init() {
        root = MirrorNode(id: 0, kind: .root)
    }

    // The Panel node that draws a manifest panel. It reads each Panel's id from its props as they
    // are now, because an update can move a Panel to another free id.
    package func panel(_ id: String) -> MirrorNode? {
        root.children.first { $0.kind == .block(.panel) && $0.string("id") == id }
    }

    package func apply(_ batch: CheckedBatch) {
        for op in batch.ops { apply(op) }
    }

    // Draws the tree from an attach's snapshot and takes its generation. A text field of the same
    // run stays the same node, as what the person typed into it is on the node and nowhere in the
    // snapshot. A new run hands out its ids afresh, so nothing of the old one's stays.
    package func reset(_ attach: ScreenAttach) {
        let fields = generation > 0 ? nodes.filter { $0.value.kind == .block(.textField) } : [:]
        removeAll()
        kept = fields
        apply(attach.snapshot)
        kept = [:]
        generation = attach.generation
        onReset?()
    }

    // Empties the tree, for when the old run's screen shouldn't stay up. The generation goes back
    // to 0 too, so no batch lands on the empty tree before the next reset.
    package func clear() {
        removeAll()
        generation = 0
    }

    // Puts the generation back to 0 and keeps the tree. The frame clock does this when a new run
    // of the module starts feeding the tree, because that run counts its attaches from 1 again,
    // so its batches wait for its first reset while the old tree stays on screen.
    func awaitFirstReset() {
        generation = 0
    }

    private func removeAll() {
        nodes = [:]
        unplaced = []
        if !root.children.isEmpty { root.children = [] }
    }

    private func node(_ id: NodeID) -> MirrorNode? {
        id == 0 ? root : nodes[id]
    }

    private func apply(_ op: ScreenOp) {
        switch op {
        case .create(let id, let kind, let props):
            if kind == .textField, let field = kept[id] {
                if field.props != props { field.props = props }
                if field.hidden { field.hidden = false }
                nodes[id] = field
            } else {
                nodes[id] = MirrorNode(id: id, kind: .block(kind), props: props)
            }
            unplaced.insert(id)
        case .text(let id, let text):
            nodes[id] = MirrorNode(id: id, kind: .text, text: text)
            unplaced.insert(id)
        case .place(let parentID, let childID, let before):
            guard let parent = node(parentID), let child = nodes[childID] else { return }
            // A child that's already placed moves, and it stays the same object so its views
            // keep their state.
            if unplaced.remove(childID) == nil,
                let index = parent.children.firstIndex(where: { $0 === child })
            {
                parent.children.remove(at: index)
            }
            if let anchor = before.flatMap({ nodes[$0] }),
                let index = parent.children.firstIndex(where: { $0 === anchor })
            {
                parent.children.insert(child, at: index)
            } else {
                parent.children.append(child)
            }
        case .remove(let parentID, let childID):
            guard let parent = node(parentID), let child = nodes[childID],
                let index = parent.children.firstIndex(where: { $0 === child })
            else { return }
            forget(parent.children.remove(at: index))
        case .update(let id, let changes):
            guard let node = nodes[id] else { return }
            var props = node.props
            for (key, change) in changes { props[key] = change }
            if props != node.props { node.props = props }
        case .setText(let id, let text):
            guard let node = nodes[id], node.text != text else { return }
            node.text = text
        case .hide(let id):
            setHidden(true, of: id)
        case .unhide(let id):
            setHidden(false, of: id)
        }
    }

    private func setHidden(_ hidden: Bool, of id: NodeID) {
        guard let node = nodes[id], node.hidden != hidden else { return }
        node.hidden = hidden
    }

    // Drops a removed node and everything under it from the map, which frees their IDs.
    private func forget(_ top: MirrorNode) {
        var pending = [top]
        while let node = pending.popLast() {
            if nodes[node.id] === node { nodes[node.id] = nil }
            pending.append(contentsOf: node.children)
        }
    }
}
