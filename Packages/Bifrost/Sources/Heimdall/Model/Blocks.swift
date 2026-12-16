import BifrostModuleHostCore
import BifrostSessions

// The building blocks a module can use, by their wire names.
package enum BlockKind: String, Sendable, CaseIterable {
    case panel = "Panel"
    case stack = "Stack"
    case row = "Row"
    case card = "Card"
    case toolbar = "Toolbar"
    case text = "Text"
    case heading = "Heading"
    case badge = "Badge"
    case stat = "Stat"
    case button = "Button"
    case segmented = "Segmented"
    case select = "Select"
    case textField = "TextField"
    case list = "List"
    case loading = "Loading"
    case emptyState = "EmptyState"
    case errorLine = "ErrorLine"
    case discussButton = "DiscussButton"
    case sourceLink = "SourceLink"
}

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
// what it can hold. exactlyOne is empty for every block but a SourceLink, which needs an href or
// a slack ref and never both.
package struct BlockSchema: Sendable, Equatable {
    package let props: [String: PropType]
    package let required: Set<String>
    package let exactlyOne: Set<String>
    package let children: ChildRule

    private init(
        _ props: [String: PropType], required: Set<String> = [], exactlyOne: Set<String> = [],
        children: ChildRule
    ) {
        self.props = props
        self.required = required
        self.exactlyOne = exactlyOne
        self.children = children
    }

    package static func of(_ kind: BlockKind, limits: ModuleLimits) -> BlockSchema {
        let short = PropType.text(max: limits.shortText, lines: false)
        let long = PropType.text(max: limits.longText, lines: true)
        let field = PropType.text(max: limits.fieldMax, lines: true)
        let gap = PropType.int(0...32)
        return switch kind {
        case .panel:
            BlockSchema(["id": short], required: ["id"], children: .blocks)
        case .stack:
            BlockSchema(
                ["gap": gap, "align": .choice(["leading", "center", "trailing"])],
                children: .blocks)
        case .row:
            BlockSchema(
                ["gap": gap, "align": .choice(["top", "center", "bottom"])], children: .blocks)
        case .card:
            BlockSchema(["title": short], children: .blocks)
        case .toolbar:
            BlockSchema([:], children: .blocks)
        case .text:
            BlockSchema(
                ["tone": .choice(["normal", "dim", "strong"]), "lines": .int(1...20)],
                children: .text)
        case .heading:
            BlockSchema(["level": .int(1...3)], children: .text)
        case .badge:
            BlockSchema(
                ["tone": .choice(["neutral", "accent", "success", "warning", "danger"])],
                children: .text)
        case .stat:
            BlockSchema(
                ["label": short, "value": short], required: ["label", "value"], children: .none)
        case .button:
            BlockSchema(
                [
                    "label": short, "icon": .icon, "style": .choice(["primary", "plain"]),
                    "disabled": .bool, "onPress": .handler,
                ],
                children: .text)
        case .segmented:
            BlockSchema(
                ["options": .options(2...8), "value": short, "label": short, "onChange": .handler],
                required: ["options"], children: .none)
        case .select:
            BlockSchema(
                ["options": .options(1...50), "value": short, "label": short, "onChange": .handler],
                required: ["options"], children: .none)
        case .textField:
            BlockSchema(
                [
                    "label": short, "placeholder": short, "defaultValue": field, "value": field,
                    "valueSeq": .int(0...wireIDs.upperBound),
                    "maxLength": .int(1...limits.fieldMax), "disabled": .bool,
                    "onChange": .handler, "onSubmit": .handler,
                ],
                children: .none)
        case .list:
            BlockSchema(["gap": gap], children: .blocks)
        case .loading:
            BlockSchema(["label": short], children: .none)
        case .emptyState:
            BlockSchema(
                ["title": short, "detail": long, "icon": .icon], required: ["title"],
                children: .none)
        case .errorLine:
            BlockSchema([:], children: .text)
        case .discussButton:
            // No handler, as a press goes straight to Heimdall and never to the module.
            BlockSchema(
                [
                    "label": short, "title": .line(1...CallLimits.standard.discussTitle),
                    "cards": .cards, "disabled": .bool,
                ],
                required: ["title"], children: .none)
        case .sourceLink:
            // No handler either, as a press goes to Heimdall, which opens the link or asks.
            BlockSchema(
                [
                    "label": .line(1...limits.shortText), "href": .link, "slack": .slackRef,
                    "disabled": .bool,
                ],
                required: ["label"], exactlyOne: ["href", "slack"], children: .none)
        }
    }
}

// The icons a module can name. Each is the raw value of one of Bifrost's own icons (IconName in
// BifrostLook).
package enum ModuleIcons {
    package static let names: Set<String> = [
        "check", "x", "copy", "plus", "info", "list", "eye", "activity", "gauge", "puzzle",
        "message-square", "chevron-right",
    ]
}

extension PropType {
    // Checks the value of one prop of a node, where key is a name from the block's schema. A value
    // of the wrong type or size refuses the prop, and a hidden character anywhere in it refuses
    // the node.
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
            guard names.contains(name) else { throw refused }
        case (.icon, .string(let name)):
            guard ModuleIcons.names.contains(name) else { throw refused }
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
