import BifrostFoundation
import BifrostModuleHostCore

// One change a module asks for on its screen. A batch carries them positionally:
// ["create", id, "Type", {props}], ["text", id, "text"], ["append", parent, child],
// ["insert", parent, child, before], ["remove", parent, child], ["update", id, {changed}],
// ["setText", id, "text"], ["hide", id] and ["unhide", id]. Append and insert both become a
// place, and a null in an update removes that prop.
package enum ScreenOp: Sendable, Equatable {
    case create(NodeID, BlockKind, [String: WireValue])
    case text(NodeID, String)
    case place(parent: NodeID, child: NodeID, before: NodeID?)
    case remove(parent: NodeID, child: NodeID)
    case update(NodeID, [String: WireValue?])
    case setText(NodeID, String)
    case hide(NodeID)
    case unhide(NodeID)

    // Reads the op at index of a batch. This checks only its shape and its IDs, and whether it
    // fits the tree is the shadow tree's call.
    static func decode(_ value: WireValue, at index: Int) throws(BatchRefusal) -> ScreenOp {
        guard case .array(let fields) = value, case .string(let name)? = fields.first else {
            throw .badOp(index: index)
        }
        switch (name, fields.count) {
        case ("create", 4):
            let id = try nodeID(fields[1])
            guard case .string(let type) = fields[2] else { throw .badOp(index: index) }
            guard let kind = BlockKind(rawValue: type) else { throw .unknownBlock(shown(type)) }
            guard case .object(let props) = fields[3] else { throw .badOp(index: index) }
            return .create(id, kind, props)
        case ("text", 3), ("setText", 3):
            let id = try nodeID(fields[1])
            guard case .string(let text) = fields[2] else { throw .badOp(index: index) }
            return name == "text" ? .text(id, text) : .setText(id, text)
        case ("append", 3):
            return .place(
                parent: try nodeID(fields[1], root: true), child: try nodeID(fields[2]),
                before: nil)
        case ("insert", 4):
            return .place(
                parent: try nodeID(fields[1], root: true), child: try nodeID(fields[2]),
                before: try nodeID(fields[3]))
        case ("remove", 3):
            return .remove(parent: try nodeID(fields[1], root: true), child: try nodeID(fields[2]))
        case ("update", 3):
            let id = try nodeID(fields[1])
            guard case .object(let changes) = fields[2] else { throw .badOp(index: index) }
            return .update(id, changes.mapValues { change -> WireValue? in
                change == .null ? nil : change
            })
        case ("hide", 2):
            return .hide(try nodeID(fields[1]))
        case ("unhide", 2):
            return .unhide(try nodeID(fields[1]))
        default:
            throw .badOp(index: index)
        }
    }

    // A node's ID, or 0 where the root can stand (the parent of a place or a remove).
    private static func nodeID(_ value: WireValue, root: Bool = false) throws(BatchRefusal)
        -> NodeID
    {
        guard case .number(let number) = value,
            isWhole(number, in: (root ? 0 : 1)...wireIDs.upperBound)
        else { throw .badID }
        return NodeID(number)
    }
}

// A batch that passed the shadow tree, ready for the mirror on the main actor.
package struct CheckedBatch: Sendable, Equatable {
    package var ops: [ScreenOp]

    package init(ops: [ScreenOp]) {
        self.ops = ops
    }
}

// Why a batch was refused. The shadow tree raises the cases down to tooManyOps, the runtime
// raises the four after that before a batch gets that far, and screenBacklog comes through the
// runtime's pause(_:) when the panels can't keep up with the batches. The description is a short
// code for the log, not a text for people.
package enum BatchRefusal: Error, Equatable, Sendable, CustomStringConvertible {
    case badOp(index: Int)
    // A block, a prop, or a choice or an icon that this version of Bifrost doesn't have, which a
    // module made for a later one could draw.
    case unknownBlock(String)
    case unknownProp(NodeID, String)
    case unknownValue(NodeID, String)
    case badProp(NodeID, String)
    case hiddenCharacter(NodeID)
    case badID
    case duplicateID(NodeID)
    case missingNode(NodeID)
    case badChild(parent: NodeID, child: NodeID)
    case cycle(NodeID)
    case detached(NodeID)
    case badPanel(String)
    case tooManyNodes
    case tooDeep
    case tooMuchText
    case tooManyOps
    case tooFast
    case lineTooLong
    case nestedTooDeep
    case notJSON
    case screenBacklog

    // Whether the module sent something this version of Bifrost doesn't have, rather than too much
    // or something broken, which the panel's notice tells apart.
    var isUnknown: Bool {
        switch self {
        case .unknownBlock, .unknownProp, .unknownValue: true
        default: false
        }
    }

    package var description: String {
        switch self {
        case .badOp(let index): "bad-op at \(index)"
        case .unknownBlock(let name): "unknown-block \(name)"
        case .unknownProp(let node, let key): "unknown-prop \(key) on \(node)"
        case .unknownValue(let node, let key): "unknown-value \(key) on \(node)"
        case .badProp(let node, let key): "bad-prop \(key) on \(node)"
        case .hiddenCharacter(let node): "hidden-character in \(node)"
        case .badID: "bad-id"
        case .duplicateID(let node): "duplicate-id \(node)"
        case .missingNode(let node): "missing-node \(node)"
        case .badChild(let parent, let child): "bad-child \(child) under \(parent)"
        case .cycle(let node): "cycle at \(node)"
        case .detached(let node): "detached \(node)"
        case .badPanel(let id): "bad-panel \(id)"
        case .tooManyNodes: "too-many-nodes"
        case .tooDeep: "too-deep"
        case .tooMuchText: "too-much-text"
        case .tooManyOps: "too-many-ops"
        case .tooFast: "too-fast"
        case .lineTooLong: "line-too-long"
        case .nestedTooDeep: "nested-too-deep"
        case .notJSON: "not-json"
        case .screenBacklog: "screen-backlog"
        }
    }
}

// A name from a module as a refusal carries it to the log: hidden characters taken out and cut to
// 64 Unicode scalars, so a module can't write what it likes there. The cut counts scalars rather
// than characters, as one character can carry any number of combining marks.
func shown(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: cleanText(text).unicodeScalars.prefix(64))
    return String(scalars)
}
