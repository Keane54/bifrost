import BifrostModuleHostCore
import Testing

@testable import Heimdall

// The building blocks and what each one takes.
@Suite("Building blocks")
struct BlocksTests {
    @Test func everyKindHasASchema() {
        let names: Set<String> = [
            "Panel", "Stack", "Row", "Card", "Toolbar", "Text", "Heading", "Badge", "Stat",
            "Button", "Segmented", "Select", "TextField", "List", "Loading", "EmptyState",
            "ErrorLine", "DiscussButton", "SourceLink",
        ]
        #expect(Set(BlockKind.allCases.map(\.rawValue)) == names)
        for kind in BlockKind.allCases {
            let schema = BlockSchema.of(kind, limits: .standard)
            #expect(schema.required.isSubset(of: Set(schema.props.keys)), "\(kind)")
        }
        #expect(BlockSchema.of(.panel, limits: .standard).required == ["id"])
        #expect(BlockSchema.of(.stat, limits: .standard).required == ["label", "value"])
        #expect(BlockSchema.of(.emptyState, limits: .standard).required == ["title"])
        #expect(BlockSchema.of(.segmented, limits: .standard).props["options"] == .options(2...8))
        #expect(BlockSchema.of(.select, limits: .standard).props["options"] == .options(1...50))
        let field = BlockSchema.of(.textField, limits: .standard)
        #expect(field.props["maxLength"] == .int(1...10_000))
        #expect(field.props["value"] == .text(max: 10_000, lines: true))
        #expect(field.props["defaultValue"] == .text(max: 10_000, lines: true))
        #expect(field.props["onChange"] == .handler)
        #expect(BlockSchema.of(.text, limits: .standard).children == ChildRule.text)
        #expect(BlockSchema.of(.stat, limits: .standard).children == ChildRule.none)
        #expect(BlockSchema.of(.list, limits: .standard).children == ChildRule.blocks)
        // A DiscussButton takes no handler, as a press never goes to the module.
        let discuss = BlockSchema.of(.discussButton, limits: .standard)
        #expect(discuss.required == ["title"])
        #expect(discuss.props["title"] == .line(1...80))
        #expect(discuss.props["cards"] == .cards)
        #expect(discuss.children == ChildRule.none)
        #expect(!discuss.props.values.contains(.handler))
        // A SourceLink takes no handler either, and needs its label and exactly one of href and
        // slack, which no other block has.
        let link = BlockSchema.of(.sourceLink, limits: .standard)
        #expect(link.required == ["label"])
        #expect(link.exactlyOne == ["href", "slack"])
        #expect(link.props["label"] == .line(1...ModuleLimits.standard.shortText))
        #expect(link.props["href"] == .link)
        #expect(link.props["slack"] == .slackRef)
        #expect(link.props["disabled"] == .bool)
        #expect(link.children == ChildRule.none)
        #expect(!link.props.values.contains(.handler))
        for kind in BlockKind.allCases where kind != .sourceLink {
            #expect(BlockSchema.of(kind, limits: .standard).exactlyOne.isEmpty, "\(kind)")
        }
    }

    // The blocks, icons and limits written by hand are the ones ui.json lists, which is where their
    // revision comes from. schema.test.ts holds the TypeScript and both sides' signals to it.
    @Test func swiftAndTypeScriptMatchTheUISpec() {
        #expect(Set(BlockKind.allCases.map(\.rawValue)) == Set(UISpec.blocks.keys))
        for kind in BlockKind.allCases {
            let schema = BlockSchema.of(kind, limits: .standard)
            guard let spec = UISpec.blocks[kind.rawValue] else { continue }
            #expect(schema.props == spec.props, "\(kind)")
            #expect(schema.required == spec.required, "\(kind)")
            #expect(schema.exactlyOne == spec.exactlyOne, "\(kind)")
            #expect(schema.children == spec.children, "\(kind)")
        }
        #expect(ModuleIcons.names == UISpec.icons)
        let limits = Dictionary(
            uniqueKeysWithValues: Mirror(reflecting: ModuleLimits.standard).children.compactMap {
                child in child.label.map { ($0, child.value as? Int) }
            })
        for (name, value) in UISpec.limits {
            #expect(limits[name] == .some(.some(value)), "\(name)")
        }
    }

    // A field's value goes back to the host in an event line, where every UTF-16 unit can take
    // six bytes as a JSON escape, and the line has to fit the host's cap.
    @Test func aFieldValueFitsTheHostLine() {
        #expect(ModuleLimits.standard.fieldMax * 6 + 256 < HostLimits.lineBytes)
    }
}
