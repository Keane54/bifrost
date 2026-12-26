import BifrostModuleHostCore
import BifrostTestSupport
import Testing

@testable import Heimdall

// The building blocks and what each one takes.
@Suite("Building blocks")
struct BlocksTests {
    // What some blocks take, written out so a slip in ui.json shows here.
    @Test func everyKindHasASchema() {
        for kind in BlockKind.allCases {
            let schema = BlockSchema.of(kind, limits: .standard)
            #expect(schema.required.isSubset(of: Set(schema.props.keys)), "\(kind)")
        }
        expectEqual(BlockSchema.of(.panel, limits: .standard).required, ["id"])
        expectEqual(BlockSchema.of(.stat, limits: .standard).required, ["label", "value"])
        expectEqual(BlockSchema.of(.emptyState, limits: .standard).required, ["title"])
        expectEqual(BlockSchema.of(.segmented, limits: .standard).props["options"], .options(2...8))
        expectEqual(BlockSchema.of(.select, limits: .standard).props["options"], .options(1...50))
        let field = BlockSchema.of(.textField, limits: .standard)
        expectEqual(field.props["maxLength"], .int(1...10_000))
        // ui.json can only write the top as a number, and it's the most a wire id can be.
        expectEqual(field.props["valueSeq"], .int(0...wireIDs.upperBound))
        expectEqual(field.props["value"], .text(max: 10_000, lines: true))
        expectEqual(field.props["defaultValue"], .text(max: 10_000, lines: true))
        expectEqual(field.props["onChange"], .handler)
        expectEqual(BlockSchema.of(.text, limits: .standard).children, ChildRule.text)
        expectEqual(BlockSchema.of(.stat, limits: .standard).children, ChildRule.none)
        expectEqual(BlockSchema.of(.list, limits: .standard).children, ChildRule.blocks)
        // A DiscussButton takes no handler, as a press never goes to the module.
        let discuss = BlockSchema.of(.discussButton, limits: .standard)
        expectEqual(discuss.required, ["title"])
        expectEqual(discuss.props["title"], .line(1...80))
        expectEqual(discuss.props["cards"], .cards)
        expectEqual(discuss.children, ChildRule.none)
        #expect(!discuss.props.values.contains(.handler))
        // A SourceLink takes no handler either, and needs its label and exactly one of href and
        // slack, which no other block has.
        let link = BlockSchema.of(.sourceLink, limits: .standard)
        expectEqual(link.required, ["label"])
        expectEqual(link.exactlyOne, ["href", "slack"])
        expectEqual(link.props["label"], .line(1...ModuleLimits.standard.shortText))
        expectEqual(link.props["href"], .link)
        expectEqual(link.props["slack"], .slackRef)
        expectEqual(link.props["disabled"], .bool)
        expectEqual(link.children, ChildRule.none)
        #expect(!link.props.values.contains(.handler))
        for kind in BlockKind.allCases where kind != .sourceLink {
            #expect(BlockSchema.of(kind, limits: .standard).exactlyOne.isEmpty, "\(kind)")
        }
    }

    // A field's value goes back to the host in an event line, where every UTF-16 unit can take
    // six bytes as a JSON escape, and the line has to fit the host's cap.
    @Test func aFieldValueFitsTheHostLine() {
        #expect(ModuleLimits.standard.fieldMax * 6 + 256 < HostLimits.lineBytes)
    }
}
