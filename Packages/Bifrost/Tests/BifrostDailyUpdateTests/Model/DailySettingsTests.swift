import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The settings block (docs/behaviour/daily-update.md, "The settings").
@Suite("the Daily update settings", .testTimeLimit)
struct DailySettingsTests {
    private func read(_ value: JSONValue) -> DailySettings {
        DailySettings(json: value) ?? .defaults
    }

    @Test func theElectronBlockOpensWithEveryValue() throws {
        let json = try fixtureJSON("settings-block.json")
        let block = try #require(DailySettings(json: json))
        #expect(
            block.source
                == DailySource(
                    server: "board-one",
                    tools: ["mcp__board-one__list_items", "mcp__board-one__get_item"]))
        #expect(block.you == "person@example.test")
        #expect(!block.mergedPrs)
        #expect(block.draftTime == ClockTime(hour: 8, minute: 45))
        #expect(block.deadline == ClockTime(hour: 11, minute: 15))
        #expect(block.days == [1, 3, 5])
        #expect(block.model == .sonnet)
        #expect(block.format.template == "**Update**\n**Done**\n**Next**")
        #expect(block.format.examples == ["Example one", "Example two"])
        #expect(block.areas.map(\.id) == ["area-1", "area-2"])
        #expect(
            block.areas[0]
                == WorkArea(
                    id: "area-1", on: true, name: "Alpha", channel: "team-alpha",
                    description: "Work on the alpha project.", takesRest: false))
        #expect(block.areas[1].takesRest)
        #expect(!block.areas[1].on)
        #expect(block.unknown.values["futureField"] != nil)
        #expect(block.isValid)
        // The save gives the same block, with the unknown field and "server": null kept.
        let saved = try JSONDecoder().decode(
            JSONValue.self, from: JSONEncoder().encode(block))
        #expect(saved == json)
    }

    @Test func theDefaultsNameNoBoardNoCompanyAndNoPerson() throws {
        let defaults = DailySettings.defaults
        #expect(defaults.source == DailySource(server: nil, tools: []))
        #expect(defaults.you.isEmpty)
        #expect(defaults.areas.isEmpty)
        #expect(defaults.days == [1, 2, 3, 4, 5])
        #expect(defaults.draftTime.text == "09:30")
        #expect(defaults.deadline.text == "10:00")
        #expect(defaults.model == .standard)
        #expect(
            DraftTemplate(defaults.format.template).headings == [
                "What's moved", "What's blocked or at risk?",
                "Does what I'm working on move us closer to the outcome?",
            ])
        #expect(defaults.isValid)
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(defaults))
        #expect(saved.fields?["source"] == ["server": .null, "tools": []])
        #expect(saved.fields?["days"] == [1, 2, 3, 4, 5])
    }

    @Test func aBadFieldCostsOnlyThatField() {
        let block = read([
            "you": 5, "mergedPrs": "yes", "draftTime": "9:30", "deadline": "10:30",
            "days": [1, 9], "model": "fable", "source": ["server": 3, "tools": ["x"]],
            "format": ["template": "", "examples": "no"], "areas": "none",
        ])
        var expected = DailySettings.defaults
        expected.deadline = ClockTime(hour: 10, minute: 30)
        expected.format.template = DailySettings.olderTemplate
        #expect(block == expected)
        // The good fields next to the bad ones stay.
        let mixed = read(["you": "me", "days": [], "model": "haiku", "draftTime": "07:00"])
        #expect(mixed.you == "me")
        #expect(mixed.model == .haiku)
        #expect(mixed.days == DailySettings.defaults.days)
        #expect(mixed.draftTime == ClockTime(hour: 7, minute: 0))
    }

    // New users start with other headings than before. Somebody who saved settings has the format
    // in them, and without one there they've been using the old default.
    @Test func nobodysFormatChangesByItself() throws {
        let old = DailySettings.olderTemplate
        for kept in [old, "**Mine**\n**Done**"] {
            let block = read(["format": ["template": .string(kept)], "you": "me"])
            #expect(block.format.template == kept)
            let again = try JSONDecoder().decode(
                JSONValue.self, from: JSONEncoder().encode(block))
            #expect(DailySettings(json: again)?.format.template == kept)
        }
        #expect(read(["areas": [["id": "a", "name": "Alpha"]]]).format.template == old)
        #expect(read(["format": ["examples": ["One"]]]).format.template == old)
        // Every save has the format, so a new user's is never taken for an old one.
        var new = DailySettings.defaults
        new.areas = [areaOne]
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(new))
        #expect(DailySettings(json: saved)?.format.template == DailySettings.defaultTemplate)
    }

    @Test func aDeadlineTooNearTheDraftTimeGivesBothTheirDefaults() {
        let block = read(["draftTime": "08:00", "deadline": "08:09"])
        #expect(block.draftTime == DailySettings.defaults.draftTime)
        #expect(block.deadline == DailySettings.defaults.deadline)
        #expect(read(["draftTime": "08:00", "deadline": "08:10"]).deadline.text == "08:10")
    }

    @Test func aToolListWithABadToolIsDropped() {
        let good = "mcp__board-one__list_items"
        func tools(_ list: [JSONValue], server: String = "board-one") -> [String] {
            read(["source": ["server": .string(server), "tools": .array(list)]]).source.tools
        }
        #expect(tools([.string(good)]) == [good])
        #expect(tools([.string(good), "mcp__other__get"]).isEmpty)
        #expect(tools([.string(good), "mcp__board-one__"]).isEmpty)
        #expect(tools([.string(good), 4]).isEmpty)
        // The prefix follows the name rule: each other character becomes an underscore.
        #expect(DailySource.toolPrefix(of: "my board.1") == "mcp__my_board_1__")
        #expect(tools(["mcp__my_board_1__get"], server: "my board.1") == ["mcp__my_board_1__get"])
        // The server stays when the tools are bad.
        #expect(
            read(["source": ["server": "board-one", "tools": [4]]]).source.server == "board-one")
    }

    @Test func atMostOneAreaTakesAllOtherWork() {
        func area(_ id: String, rest: Bool) -> JSONValue {
            [
                "id": .string(id), "on": true, "name": .string(id), "channel": "",
                "description": "",
                "takesRest": .bool(rest),
            ]
        }
        let block = read([
            "areas": [area("a", rest: true), area("b", rest: true), area("c", rest: false)]
        ])
        #expect(block.areas.map(\.takesRest) == [true, false, false])
        var edit = block
        edit.areas[1].takesRest = true
        #expect(!edit.isValid)
    }

    @Test func theAreasAndTheExamplesHaveTheirLimits() {
        let areas: [JSONValue] = (0..<12).map { index in
            [
                "id": .string("a\(index)"), "on": true, "name": "N", "channel": "",
                "description": "",
                "takesRest": false,
            ]
        }
        #expect(read(["areas": .array(areas)]).areas.count == 10)
        let repeated = [areas[0], areas[0]]
        #expect(read(["areas": .array(repeated)]).areas.count == 1)
        let noName: JSONValue = [
            "id": "x", "on": true, "name": "", "channel": "", "description": "",
            "takesRest": false,
        ]
        #expect(read(["areas": [noName]]).areas.isEmpty)
        #expect(
            read(["format": ["template": "t", "examples": ["a", "b", "c", "d"]]]).format.examples
                .isEmpty)
        var edit = DailySettings.defaults
        edit.format.examples = ["a", "b", "c", "d"]
        #expect(!edit.isValid)
    }

    // A block that never heard of repositories keeps its form, and one bad value costs only itself.
    @Test func theRepositoriesAndTheStyleAreOptional() throws {
        let plain = try JSONDecoder().decode(
            JSONValue.self, from: JSONEncoder().encode(DailySettings.defaults))
        for key in ["repos", "emails", "doneStates", "style", "moreExamples"] {
            #expect(plain.object?[key] == nil)
        }
        let block = read([
            "repos": [
                ["path": "/work/shop", "area": "area-1"], ["path": "shop"], ["path": "/work/shop"],
                ["path": "/work/api"],
            ],
            "emails": ["me@example.com", ""], "doneStates": ["Shipped"],
            "style": "Short and friendly.", "moreExamples": ["Four", 5],
            "format": ["template": "**Update**", "examples": ["One", "Two", "Three"]],
        ])
        #expect(
            block.repos
                == [DailyRepo(path: "/work/shop", area: "area-1"), DailyRepo(path: "/work/api")])
        #expect(block.emails == ["me@example.com"] && block.doneStates == ["Shipped"])
        #expect(block.allExamples == ["One", "Two", "Three", "Four"] && block.isValid)
        let again = try JSONDecoder().decode(
            DailySettings.self, from: JSONEncoder().encode(block))
        #expect(again == block)
        // The first three stay where an older Bifrost looks for them.
        var fewer = block
        fewer.allExamples.removeFirst()
        #expect(fewer.format.examples == ["Two", "Three", "Four"] && fewer.moreExamples.isEmpty)
        // A style that's too long isn't cut in half.
        #expect(read(["style": .string(String(repeating: "a", count: 601))]).style.isEmpty)
    }

    @Test func aTimeIsTwoDigitsEach() {
        #expect(ClockTime("00:00") == ClockTime(hour: 0, minute: 0))
        #expect(ClockTime("23:59")?.minutes == 23 * 60 + 59)
        for text in ["24:00", "9:30", "09:60", "0930", "09:3", "aa:bb", "", "09:30:00", "٠٩:٣٠"] {
            #expect(ClockTime(text) == nil, "\(text)")
        }
        #expect(ClockTime(hour: 9, minute: 5).text == "09:05")
    }

    @Test func aBlockThatIsNotAnObjectIsNoBlock() {
        for value: JSONValue in [.null, 7, "x", [1]] {
            #expect(DailySettings(json: value) == nil)
        }
    }

    // Ticket edits (docs/behaviour/reviews.md, "Ticket edits") live next to the board they use.
    // A proposal may edit the acceptance criteria and the description by default, the title only
    // once it's ticked, and no field has a write tool until the user picks one.
    @Test func ticketEditsDefaultToTheCriteriaAndTheDescription() {
        let edits = DailySettings.defaults.ticketEdits
        #expect(edits == TicketEdits.defaults)
        #expect(edits.fields == [.criteria, .description])
        #expect(!edits.fields.contains(.title))
        #expect(edits.tools.isEmpty)
        #expect(BoardField.allCases.allSatisfy { edits.tool(for: $0) == nil })
        #expect(read(["you": "me"]).ticketEdits == .defaults)
        // A tool counts only for a ticked field.
        let picked = TicketEdits(
            fields: [.criteria], tools: [.criteria: "mcp__b__set_ac", .title: "mcp__b__set"])
        #expect(picked.tool(for: .criteria) == "mcp__b__set_ac")
        #expect(picked.tool(for: .title) == nil)
    }

    @Test func aToolOfAnotherServerDropsTheWriteTools() {
        let update = "mcp__board-one__update_item"
        func edits(_ tools: JSONValue, server: JSONValue = "board-one") -> TicketEdits {
            read([
                "source": ["server": server, "tools": []],
                "ticketEdits": ["fields": ["criteria", "title"], "tools": tools],
            ]).ticketEdits
        }
        #expect(edits(["criteria": .string(update)]).tools == [.criteria: update])
        let other: JSONValue = "mcp__other__update_item"
        #expect(edits(["criteria": .string(update), "title": other]).tools == [:])
        #expect(edits(["criteria": .string(update), "status": .string(update)]).tools == [:])
        #expect(edits(["criteria": .string(update), "title": 4]).tools == [:])
        #expect(edits(["criteria": "mcp__board-one__"]).tools == [:])
        // With no board there's nothing to write with.
        #expect(edits(["criteria": .string(update)], server: .null).tools == [:])
        // The ticked fields stay when the tools go.
        #expect(edits(["title": "mcp__other__x"]).fields == [.criteria, .title])
        // An edit can't give a field the tool of another server, or a tool with no board.
        var edit = read(["source": ["server": "board-one", "tools": []]])
        edit.ticketEdits.tools[.criteria] = update
        #expect(edit.isValid)
        edit.ticketEdits.tools[.title] = "mcp__other__update_item"
        #expect(!edit.isValid)
        var noBoard = DailySettings.defaults
        noBoard.ticketEdits.tools[.criteria] = update
        #expect(!noBoard.isValid)
    }

    @Test func aBadFieldListKeepsTheDefaults() {
        func fields(_ list: JSONValue) -> Set<BoardField> {
            read(["ticketEdits": ["fields": list]]).ticketEdits.fields
        }
        #expect(fields(["title"]) == [.title])
        #expect(fields([]) == [])
        #expect(fields(["criteria", "status"]) == TicketEdits.defaults.fields)
        #expect(fields(["criteria", 3]) == TicketEdits.defaults.fields)
        #expect(fields("criteria") == TicketEdits.defaults.fields)
        #expect(read(["ticketEdits": 7]).ticketEdits == .defaults)
    }

    @Test func ticketEditsSurviveASave() throws {
        var block = read(["source": ["server": "board-one", "tools": []]])
        block.ticketEdits = TicketEdits(
            fields: [.title, .criteria],
            tools: [.criteria: "mcp__board-one__set_ac", .title: "mcp__board-one__update_item"])
        #expect(block.isValid)
        let saved = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(block))
        #expect(
            saved.fields?["ticketEdits"]
                == [
                    "fields": ["criteria", "title"],
                    "tools": [
                        "criteria": "mcp__board-one__set_ac",
                        "title": "mcp__board-one__update_item",
                    ],
                ])
        #expect(DailySettings(json: saved) == block)
        let alone = try JSONDecoder().decode(
            TicketEdits.self, from: JSONEncoder().encode(block.ticketEdits))
        #expect(alone == block.ticketEdits)
        // The defaults write no ticketEdits, so a block from before keeps its form on a save.
        let plain = try JSONDecoder().decode(
            JSONValue.self, from: JSONEncoder().encode(DailySettings.defaults))
        #expect(plain.fields?["ticketEdits"] == nil)
    }
}
