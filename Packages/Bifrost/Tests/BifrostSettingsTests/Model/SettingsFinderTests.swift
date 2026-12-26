// The search of the new Settings (docs/behaviour/settings.md, "Finding a setting"). The first test
// has the searches that found nothing, or the wrong row, in the old panel.
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

@MainActor
@Suite("finding a setting")
struct SettingsFinderTests {
    private func results(
        _ query: String, in entries: [SettingsEntry]? = nil
    ) -> [SettingsEntry] {
        SettingsFinder.results(query, in: entries ?? SettingsEntries.all(Settings())) ?? []
    }

    // The rows of the results, without the pages and the things inside a row.
    private func rows(_ query: String) -> [SettingsRow] {
        results(query).compactMap(\.target).filter { $0.item == nil }.compactMap(\.row)
    }

    @Test(arguments: [
        ("review permissions", SettingsRow.reviews(.autoFix)),
        ("automation", .reviews(.autoFix)),
        ("trust", .reviews(.autoFix)),
        ("CI", .reviews(.fixCI)),
        ("CI automation", .reviews(.fixCI)),
        ("writing style", .dailyUpdate(.examples)),
        ("voice", .dailyUpdate(.examples)),
        ("notifications", .general(.notifications)),
        ("font size", .general(.font)),
        ("zoom", .general(.scale)),
        // The searches the prototype was tried with.
        ("why isn't it fixing my CI", .reviews(.fixCI)),
        ("make the text bigger", .general(.scale)),
        ("stop it answering comments", .reviews(.autoFix)),
        ("where do I add an example of my update", .dailyUpdate(.examples)),
        ("sound for a red box", .general(.redBoxSound)),
        ("escalation", .general(.escalation)),
        ("ghostty", .general(.terminalApp)),
        ("notificatons", .general(.notifications)),
        ("disk space", .reviews(.savedCopies)),
        ("user.email", .reviews(.identity)),
        ("opus", .reviews(.requestModel)),
        ("co-author", .reviews(.aiCoAuthor)),
        ("stop sending notifications", .general(.notifications)),
        ("turn off animations", .general(.animatedBackground)),
        ("work area", .dailyUpdate(.areas)),
        ("snooze", .reviews(.pauseTime)),
        // The names that three rows had before 2.0.
        ("pause time", .reviews(.pauseTime)),
        ("folders that rounds may read", .reviews(.folders)),
        ("remove all clones", .reviews(.removeClones)),
    ])
    func whatSomebodyTypesFindsTheRow(query: String, row: SettingsRow) {
        expectEqual(rows(query).first, row, "\(query) gave \(rows(query).prefix(4).map(\.name))")
    }

    // The Event log isn't a setting, and it's still what "error" was after.
    @Test func whatLivesElsewhereIsFoundToo() {
        for query in ["error", "errors", "error history", "log"] {
            expectEqual(results(query).first?.lead, .elsewhere(.eventLog), "\(query)")
        }
        expectEqual(results("ram").first?.lead, .elsewhere(.performance))
        expectEqual(results("event log").first?.place, "Elsewhere in Bifrost")
    }

    @Test func aWordForSeveralRowsFindsThemAll() {
        for query in ["review permissions", "automation", "trust"] {
            for row in [ReviewsSettingsRow.autoFix, .resolveConflicts, .pushMerges, .fixCI] {
                #expect(rows(query).contains(.reviews(row)), "\(query), \(row)")
            }
        }
        for query in ["huginn", "agent", "claude"] {
            for row in [
                ReviewsSettingsRow.requestModel, .reviewModel, .maxSessions, .ticketEdits, .folders,
            ] {
                #expect(rows(query).contains(.reviews(row)), "\(query), \(row)")
            }
        }
        for query in ["writing style", "voice", "standup"] {
            for row in [DailyUpdateRow.format, .examples] {
                #expect(rows(query).contains(.dailyUpdate(row)), "\(query), \(row)")
            }
        }
        for row in [GeneralRow.transparency, .animatedBackground] {
            #expect(rows("colour").contains(.general(row)))
        }
        #expect(rows("jira").contains(.dailyUpdate(.source)))
        expectEqual(results("standup").first?.target, SettingsTarget(SettingsPage.dailyUpdate))
    }

    // Every row comes up by its own name, wherever it is and whatever it's called.
    @Test func everyRowIsFoundByItsName() {
        for row in SettingsRow.all {
            #expect(rows(row.name).contains(row), "\(row.name)")
        }
    }

    @Test func hintsAndChoicesAreRead() {
        #expect(rows("borderless").contains(.general(.displayMode)))
        #expect(rows("opus").contains(.reviews(.reviewModel)))
    }

    // MARK: - The things inside a row

    @Test func aKeyIsFoundByItsNameAndHowItIsWritten() {
        let slot = "take-control:mod"
        for query in ["cmd shift t", "⌘⇧T", "keys take", "take cmd", "take control"] {
            #expect(
                results(query).contains { $0.target?.row == .keys && $0.target?.item == slot },
                "\(query)")
        }
        expectEqual(results("take control").first?.place, "Keyboard › Sessions")
        // Each key of an action finds it, also the one for a single key.
        #expect(results("⇧⌫").contains { $0.target?.item == "delete:mod" })
        let dictation = results("dictation")
        #expect(dictation.contains { $0.target?.item == KeySlot.dictation.text })
        // The name of the page alone brings the page, not its 84 keys.
        expectEqual(results("keys").first?.target, SettingsTarget(SettingsPage.keyboard))
        #expect(results("keys").filter { $0.target?.item != nil }.count < 10)
    }

    @Test func commandsSkillsAndModulesAreFoundWithTheirPlace() throws {
        typealias Item = SettingsEntries.Item
        var settings = Settings()
        settings.slashCommands = ["/compact"]
        let entries = SettingsEntries.all(
            settings, live: ["Enabled"], skills: [Item(id: "hand-over", name: "/hand-over")],
            modules: [Item(id: "stand-in", name: "Stand-in")],
            loaded: [Item(id: "half-built", name: "Half built")])
        let command = try #require(results("compact", in: entries).first)
        expectEqual(command.target, SettingsTarget(SettingsRow.slash, item: "/compact"))
        expectEqual(command.place, "Sessions › \(SettingsRow.slash.name)")
        #expect(
            results("hand-over", in: entries).contains {
                $0.target == SettingsTarget(SettingsRow.skills, item: "hand-over")
            })
        let module = results("stand-in", in: entries).first { $0.target?.item != nil }
        expectEqual(module?.target, SettingsTarget(.modules(.installed), item: "stand-in"))
        #expect(results("enabled", in: entries).contains { $0.target?.row == .live })
        // A module from a folder only shows with Developer mode on.
        #expect(!results("half built", in: entries).contains { $0.target?.item == "half-built" })
        settings.developerMode = true
        let developer = SettingsEntries.all(
            settings, loaded: [Item(id: "half-built", name: "Half built")])
        expectEqual(results("half built", in: developer).first?.target?.item, "half-built")
    }

    @Test func aRowThatIsNotThereIsNotFound() {
        let entries = SettingsEntries.all(Settings()) { $0 != .modules(.slack) }
        #expect(!results("slack", in: entries).contains { $0.target?.row == .modules(.slack) })
        // A page with no row that's there goes with them.
        let none = SettingsEntries.all(Settings()) { SettingsTable.page(of: $0) != .modules }
        #expect(!none.contains { $0.target?.page == .modules })
    }

    // The results of one place follow each other, so each place is one heading.
    @Test func theResultsOfOnePlaceStayTogether() {
        for query in ["automatic", "cmd", "session", "agent"] {
            var seen: [String] = []
            for result in results(query) where seen.last != result.place {
                #expect(!seen.contains(result.place), "\(query), \(result.place)")
                seen.append(result.place)
            }
        }
    }

    // MARK: - The texts

    @Test func aResultSaysWhereItLives() {
        let pause = results("pause time").first { $0.target?.row == .reviews(.pauseTime) }
        expectEqual(pause?.place, "Pull requests › Review requests")
        expectEqual(results("appearance").first?.place, "")
    }

    @Test func noSearchAndNoMatchAreDifferent() {
        let entries = SettingsEntries.all(Settings())
        #expect(SettingsFinder.results("   ", in: entries) == nil)
        expectEqual(SettingsFinder.results("xyzzy", in: entries), [])
        expectEqual(SettingsFinder.countText(nil, ""), "")
        expectEqual(SettingsFinder.countText([], " xyzzy "), #"No settings match "xyzzy"."#)
        expectEqual(SettingsFinder.countText(Array(entries.prefix(1)), "a"), "1 result.")
        expectEqual(SettingsFinder.countText(Array(entries.prefix(3)), "a"), "3 results.")
    }
}
