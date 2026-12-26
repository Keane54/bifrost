import BifrostFoundation
import BifrostModuleHostCore

// What a prop can hold.
package enum PropType: Sendable, Equatable {
    // A string of at most max UTF-16 units, on one line unless lines lets LF and tab in.
    case text(max: Int, lines: Bool)
    // A string on one line whose UTF-16 units are in the range, for a text that can't be empty.
    case line(ClosedRange<Int>)
    // A whole number in the range.
    case int(ClosedRange<Int>)
    case bool
    // One of these strings.
    case choice([String])
    // One of ModuleIcons.names.
    case icon
    // An array of {"value": short, "label": short}, as many as the range allows, with no value
    // twice.
    case options(ClosedRange<Int>)
    // A function of the module's, which comes as {"$fn": n}.
    case handler
    // A Discuss request's cards, as discuss.json's generated card check takes them
    // (DiscussRequest.cards) under the standard call caps, so a DiscussButton holds only cards a
    // press can open, and only cards the call would take.
    case cards
    // A web link that Heimdall's link rule takes (LinkRule.web).
    case link
    // A Slack message: an object of exactly channel, ts and an optional thread, each a Slack id
    // (SourceLinkTarget.slackRef).
    case slackRef
}

// What a block can hold: nothing, only text nodes, or any block but Panel.
package enum ChildRule: Sendable, Equatable {
    case none, text, blocks
}

// The props a block takes, the ones it can't do without, the ones it needs exactly one of, and
// what it can hold. of(_:limits:) gives each block's from ui.json, along with BlockKind, in
// Blocks.generated.swift. exactlyOne is empty for every block but a SourceLink, which needs an href
// or a slack ref and never both.
package struct BlockSchema: Sendable, Equatable {
    package let props: [String: PropType]
    package let required: Set<String>
    package let exactlyOne: Set<String>
    package let children: ChildRule

    init(
        _ props: [String: PropType], required: Set<String> = [], exactlyOne: Set<String> = [],
        children: ChildRule
    ) {
        self.props = props
        self.required = required
        self.exactlyOne = exactlyOne
        self.children = children
    }
}

extension PropType {
    // Checks the value of one prop of a node, where key is a name from the block's schema. A value
    // of the wrong type or size refuses the prop, and so does a choice or an icon this version of
    // Bifrost doesn't have, as an unknown value. A hidden character anywhere in it refuses the
    // node.
    func check(_ value: WireValue, key: String, node: NodeID, limits: ModuleLimits)
        throws(BatchRefusal)
    {
        let refused = BatchRefusal.badProp(node, key)
        switch (self, value) {
        case (.text(let max, let lines), .string(let text)):
            try checkText(text, max: max, lines: lines, node: node, tooLong: refused)
        case (.line(let units), .string(let text)):
            guard units.contains(text.utf16.count) else { throw refused }
            try checkText(text, max: units.upperBound, lines: false, node: node, tooLong: refused)
        case (.int(let range), .number(let number)):
            guard isWhole(number, in: range) else { throw refused }
        case (.bool, .bool):
            break
        case (.choice(let names), .string(let name)):
            guard names.contains(name) else { throw .unknownValue(node, key) }
        case (.icon, .string(let name)):
            guard ModuleIcons.names.contains(name) else { throw .unknownValue(node, key) }
        case (.options(let range), .array(let items)):
            guard range.contains(items.count) else { throw refused }
            var seen: Set<String> = []
            for item in items {
                guard case .object(let fields) = item, fields.count == 2,
                    case .string(let option)? = fields["value"],
                    case .string(let label)? = fields["label"], seen.insert(option).inserted
                else { throw refused }
                for text in [option, label] {
                    try checkText(
                        text, max: limits.shortText, lines: false, node: node, tooLong: refused)
                }
            }
        case (.handler, .object(let fields)):
            guard fields.count == 1, case .number(let handler)? = fields["$fn"],
                isWhole(handler, in: wireIDs)
            else { throw refused }
        case (.cards, .array(let items)):
            guard DiscussRequest.cards(value, limits: .standard) == nil else { break }
            // The card rules are discuss.json's alone. Cards they refuse are looked through for a
            // hidden character first, as one of those refuses the node in any prop.
            for case .object(let fields) in items {
                for case .string(let text) in fields.values {
                    try checkText(
                        text, max: text.utf16.count, lines: true, node: node, tooLong: refused)
                }
            }
            throw refused
        case (.link, .string(let text)):
            try checkText(text, max: LinkRule.maxUnits, lines: false, node: node, tooLong: refused)
            guard LinkRule.web(text) != nil else { throw refused }
        case (.slackRef, .object(let fields)):
            // A hidden character refuses the node here too, before the ids are looked at.
            for case .string(let text) in fields.values {
                try checkText(
                    text, max: text.utf16.count, lines: false, node: node, tooLong: refused)
            }
            guard SourceLinkTarget.slackRef(value) != nil else { throw refused }
        default:
            throw refused
        }
    }
}

// A string fits when it holds no more than max UTF-16 units and no character of
// isUnsafeInText, where LF and tab are fine if lines lets them in.
func checkText(_ text: String, max: Int, lines: Bool, node: NodeID, tooLong: BatchRefusal)
    throws(BatchRefusal)
{
    guard text.utf16.count <= max else { throw tooLong }
    for scalar in text.unicodeScalars where isUnsafeInText(scalar) {
        if lines && (scalar == "\n" || scalar == "\t") { continue }
        throw .hiddenCharacter(node)
    }
}
