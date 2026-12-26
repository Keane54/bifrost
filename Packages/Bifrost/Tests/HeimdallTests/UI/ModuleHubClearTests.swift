import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The hub around the user's Clear data in Heimdall's panel: real runtimes on the fake host and the
// real core on fake links. A module that ran when the user cleared its data ends before the
// clear and starts again after it, so its new run starts from nothing. The fake makes the
// module's storage calls itself, numbered by its run, so a test can tell one run's answers from
// the next.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")

// The call each run makes, with the id run * 1,000,000 + 1, 2 and so on. The first run sets
// count, once, or with every tick on, again each time it's answered, a few milliseconds apart,
// until it's stopped. Every later run gets count once.
private func storageRuns(everyTick: Bool) -> String {
    #"""
    my $run = 1;
    if (open(my $count, '<', "$folder/runs")) { $run = <$count> + 1; close($count); }
    open(my $runs, '>', "$folder/runs") or die "runs: $!";
    print $runs $run;
    close($runs);
    my $id = $run * 1000000;
    my $n = 0;
    while (1) {
        $id++;
        $n++;
        if ($run == 1) {
            print '{"args":{"key":"count","value":' . $n . '},"id":' . $id
                . ',"name":"storage.set","type":"call"}', "\n";
        } else {
            print '{"args":{"key":"count"},"id":' . $id . ',"name":"storage.get","type":"call"}',
                "\n";
        }
        while (my $answer = <STDIN>) {
            if ($answer =~ /^\{"id":(\d+),"type":"ping"\}$/) {
                print "{\"id\":$1,\"type\":\"pong\"}\n";
            }
            print $received $answer;
            last if index($answer, '"id":' . $id . ',"type":"result"') >= 0;
        }
        last if $run > 1 || !\#(everyTick ? 1 : 0);
        select(undef, undef, undef, 0.005);
    }
    """#
}

// The result line a call's answer reaches the host in.
private func result(_ id: Int, _ value: String) -> String {
    #"{"id":\#(id),"type":"result","value":\#(value)}"#
}

extension HubRig {
    // Loads the ideas module, which asks for slack-read, and cancels the channel picker its Allow
    // brings up, so it holds slack-read with no channels.
    fileprivate func loadReader() async throws -> HeimdallCore {
        let core = try core
        let folder = try moduleFolder("ideas-module", asks: [.slackRead], code: "draw()")
        #expect(try await loadAllowing(folder) == nil)
        let picker = try #require(core.desk.current)
        guard case .channels = picker.kind else {
            Issue.record("No channel picker came up.")
            return core
        }
        core.desk.answerPick(nil, item: picker.id)
        #expect(core.record("ideas").grants.allowed.contains(.slackRead))
        return core
    }

    // Turns slack-read off, as the Settings switch does, and presses Clear data on the offer
    // that comes up.
    fileprivate func clearAfterSwitchOff(_ core: HeimdallCore) async throws {
        core.setPermission(.slackRead, on: false, module: "ideas")
        await core.storageService.waitForChecks()
        let offer = try #require(core.desk.current)
        guard case .clearData(let ask) = offer.kind else {
            Issue.record("No offer to clear the data came up.")
            return
        }
        expectEqual(ask.module, "ideas")
        core.desk.answerClear(true, item: offer.id)
    }

    // True once the fake has had the answer to the call with that id, whatever it was.
    fileprivate func answered(_ id: Int) -> Bool {
        ((try? fake.received()) ?? []).contains { $0.contains(#""id":\#(id),"type":"result""#) }
    }

    // How many of the first run's sets have been answered with null, which means stored.
    fileprivate var setsAnswered: Int {
        ((try? fake.received()) ?? []).filter {
            $0.hasPrefix(#"{"id":1"#) && $0.hasSuffix(#","type":"result","value":null}"#)
        }.count
    }
}

@MainActor
@Suite("Module hub, clearing data", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubClearTests {
    init() throws { try TestSandbox.require() }

    // Clear data on a module that runs ends its run, clears what it stored and starts it again,
    // so its next storage.get is null, and the Event log says the data was cleared.
    @Test func clearDataRestartsARunningModule() async throws {
        let rig = try HubRig(afterCode: storageRuns(everyTick: false))
        defer { rig.remove() }
        let core = try await rig.loadReader()
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(1_000_001, "null")) })
        #expect(await core.storageService.hasData(module: "ideas"))

        try await rig.clearAfterSwitchOff(core)
        #expect(await waitUntil { rig.answered(2_000_001) })
        #expect(rig.received(result(2_000_001, "null")))
        expectEqual(rig.runs, 2)
        #expect(rig.log.values.contains("ideas: stored data cleared."))
    }

    // A module that sets a key on every tick can't write it back through the clear: its run has
    // ended before the clear starts, so the new run's first get is null. The hub's restart is
    // held here until the first run has had two more sets answered after the clear, or has
    // stopped, so a run that was still going when the data went would have written it back by
    // then. The clock moves on as the waits go, so the sets' bucket refills and the first run
    // keeps setting for as long as it's allowed to run.
    @Test func aWriteDuringTheClearDoesntComeBack() async throws {
        let rig = try HubRig(afterCode: storageRuns(everyTick: true))
        defer { rig.remove() }
        let core = try await rig.loadReader()
        let (hub, clock) = (rig.hub, rig.clock)
        let restart = core.onCleared
        core.onCleared = { id, ran in
            let before = rig.setsAnswered
            Task { @MainActor in
                await waitUntil {
                    clock.advance(by: .milliseconds(100))
                    return rig.setsAnswered >= before + 2 || hub.sessions[id]?.run == nil
                }
                restart(id, ran)
            }
        }
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(1_000_001, "null")) })

        try await rig.clearAfterSwitchOff(core)
        #expect(
            await waitUntil {
                clock.advance(by: .milliseconds(100))
                return rig.answered(2_000_001)
            })
        #expect(rig.received(result(2_000_001, "null")))
        #expect(rig.log.values.contains("ideas: stored data cleared."))
    }

    // A module whose panels have all closed isn't running, so Clear data clears its data and
    // starts nothing.
    @Test func clearDataStartsNothingThatWasntRunning() async throws {
        let rig = try HubRig(afterCode: storageRuns(everyTick: false))
        defer { rig.remove() }
        let core = try await rig.loadReader()
        rig.hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(1_000_001, "null")) })
        rig.hub.panelClosed(mainPanel)

        try await rig.clearAfterSwitchOff(core)
        await core.waitForClears()
        #expect(rig.log.values.contains("ideas: stored data cleared."))
        #expect(rig.hub.sessions["ideas"] == nil)
        expectEqual(rig.runs, 1)
        #expect(!(await core.storageService.hasData(module: "ideas")))
    }
}
