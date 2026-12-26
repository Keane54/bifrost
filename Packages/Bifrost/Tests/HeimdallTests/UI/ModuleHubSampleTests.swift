import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The hub running a dev module with Use sample data on: real runtimes on the fake host, the real
// core on fake links that record every call, and the fake job CLI. The fake makes the module's
// calls itself, numbered by its run, so a test can tell one run's answers from the next.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let everything: [ModulePermission] = [
    .notify, .readSessions, .readUsage, .readServiceStatus, .jobs, .discuss,
]

// Counts the host's run in the runs file, then makes each call with the id run * 10 + its place,
// waiting for each answer before the next call, as a module that awaits each call does. The
// first run's calls are 11, 12 and so on, and the second run's 21, 22.
private func callsEachRun(_ calls: [(name: String, args: String)]) -> String {
    var perl = #"""
        my $run = 1;
        if (open(my $count, '<', "$folder/runs")) { $run = <$count> + 1; close($count); }
        open(my $runs, '>', "$folder/runs") or die "runs: $!";
        print $runs $run;
        close($runs);
        my $id = $run * 10;

        """#
    for call in calls {
        perl += #"""
            $id++;
            print '{"args":\#(call.args),"id":' . $id
                . ',"name":"\#(call.name)","type":"call"}', "\n";
            while (my $answer = <STDIN>) {
                if ($answer =~ /^\{"id":(\d+),"type":"ping"\}$/) {
                    print "{\"id\":$1,\"type\":\"pong\"}\n";
                }
                print $received $answer;
                last if index($answer, '"id":' . $id . ',"type":"result"') >= 0;
            }

            """#
    }
    return perl
}

// The result line a call's answer reaches the host in, and the one a refusal does.
private func result(_ id: Int, _ value: String) -> String {
    #"{"id":\#(id),"type":"result","value":\#(value)}"#
}

private func refused(_ id: Int, _ refusal: CallRefusal) -> String {
    #"{"error":{"code":"\#(refusal.code)","message":"\#(refusal.message)"},"#
        + #""id":\#(id),"type":"result"}"#
}

private let usageA = #"{"fiveHour":null,"sevenDay":null,"source":"session","updatedAt":5}"#
private let usageB = #"{"fiveHour":null,"sevenDay":null,"source":"account","updatedAt":6}"#
private let sessionRow = #"{"branch":"main","folder":"/tmp/site","name":"Fix the page","#
    + #""state":"working"}"#
private let serviceRow = #"{"checkedAt":9,"id":"api","incidents":[],"level":"none","#
    + #""name":"API","since":null}"#

// A sample file with an answer for every call, and storage holding count.
private let fullSample = #"{"version":1,"storage":{"count":3},"calls":{"#
    + #""sessions.list":[\#(sessionRow)],"usage.get":\#(usageA),"#
    + #""serviceStatus.get":[\#(serviceRow)],"#
    + #""llm.job":{"text":"A sample answer.","json":{"items":[1,2]}}}}"#

private func usageSample(_ usage: String) -> String {
    #"{"version":1,"calls":{"usage.get":\#(usage)}}"#
}

extension HubRig {
    fileprivate func writeSample(_ text: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appending(path: SampleData.fileName))
    }

    // The module's storage folder, which nothing in sample mode may make.
    fileprivate var storageFolder: String {
        get throws {
            try #require(ModuleStorage.folder(for: "ideas", in: HubRig.support(of: folder)))
                .path(percentEncoded: false)
        }
    }

    fileprivate var reloads: Int {
        log.values.filter { $0 == "ideas: Reloaded after its files changed." }.count
    }
}

@MainActor
@Suite("Module hub, sample data", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct ModuleHubSampleTests {
    init() throws { try TestSandbox.require() }

    // Every kind of call, each answered from the file or only logged, and not one of them uses a
    // link, makes the module's storage, starts a job or puts anything on Heimdall's panel.
    @Test func aSampleModuleNeverReachesARealService() async throws {
        let rig = try HubRig(
            afterCode: callsEachRun([
                ("storage.get", #"{"key":"count"}"#),
                ("storage.set", #"{"key":"count","value":4}"#),
                ("storage.get", #"{"key":"count"}"#),
                ("notify", #"{"title":"Hello"}"#),
                ("sessions.list", "{}"),
                ("usage.get", "{}"),
                ("serviceStatus.get", "{}"),
                ("llm.job", #"{"prompt":"Sum up"}"#),
                ("llm.job", #"{"json":true,"prompt":"Sum up"}"#),
                ("discuss.request", #"{"title":"Look"}"#),
            ]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: everything, code: "draw()")
        try rig.writeSample(fullSample, in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        expectEqual(hub.entry("ideas")?.sampleData, true)
        let before = rig.links.seen.values

        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(20, "null")) })
        let answers = [
            result(11, "3"), result(12, "null"), result(13, "4"), result(14, "null"),
            result(15, "[\(sessionRow)]"), result(16, usageA), result(17, "[\(serviceRow)]"),
            result(18, #"{"text":"A sample answer."}"#),
            result(19, #"{"json":{"items":[1,2]}}"#),
        ]
        for answer in answers { #expect(rig.received(answer), "\(answer)") }
        expectEqual(
            rig.log.values.filter { $0.contains("Sample data") },
            [
                "ideas: Sample data: a notification, Hello",
                "ideas: Sample data: a Discuss request, Look",
            ])

        await hub.waitForWrites()
        expectEqual(rig.links.seen.values, before)
        #expect(rig.links.notes.isEmpty)
        #expect(!fileExists(try rig.storageFolder))
        #expect(rig.claude.pid == nil && rig.claude.arguments.isEmpty)
        expectEqual(hub.waiting("ideas"), 0)
        expectEqual(core.record("ideas").jobsToday, 0)
        #expect(core.desk.current == nil)
        #expect(hub.notice(of: "ideas") == nil)
    }

    // Each switch starts the open module afresh, on its sample file or back on the real
    // services, and the old host goes.
    @Test func switchingSampleDataRestartsTheModule() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + callsEachRun([("usage.get", "{}")]))
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.readUsage], code: "draw()")
        try rig.writeSample(usageSample(usageA), in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        // The fake links have no usage, so the real call gives null.
        #expect(await waitUntil { rig.received(result(11, "null")) })
        #expect(rig.links.seen.values.contains("usage"))

        hub.dev.setSampleData(true, for: "ideas")
        #expect(await waitUntil { rig.received(result(21, usageA)) })
        expectEqual(rig.pids.count, 2)
        #expect(await waitUntil { hostGone(rig.pids[0]) })

        let reads = rig.links.seen.values.filter { $0 == "usage" }.count
        hub.dev.setSampleData(false, for: "ideas")
        #expect(await waitUntil { rig.received(result(31, "null")) })
        expectEqual(rig.pids.count, 3)
        expectEqual(rig.links.seen.values.filter { $0 == "usage" }.count, reads + 1)
        #expect(hub.notice(of: "ideas") == nil)
    }

    // The switch flips in the same turn as the panel opens, while the first start still reads
    // module.js. That start's ticket has gone by the time its read ends, so it makes no runtime
    // and no real router, and the one run that comes up answers from the file.
    @Test func aSwitchDuringAStartComesUpInSampleMode() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + callsEachRun([("usage.get", "{}")]))
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.readUsage], code: "draw()")
        try rig.writeSample(usageSample(usageA), in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        let before = rig.links.seen.values

        hub.panelOpened(mainPanel)
        hub.dev.setSampleData(true, for: "ideas")
        #expect(await waitUntil { rig.received(result(11, usageA)) })
        await hub.waitForWrites()
        expectEqual(rig.pids.count, 1)
        expectEqual(rig.runs, 1)
        expectEqual(rig.links.seen.values, before)
        #expect(hub.notice(of: "ideas") == nil)
    }

    // A file from a later Bifrost runs the module on what this one knows, and the Event log says
    // what it left out, once for each start.
    @Test func aNewerSampleFileIsNamedInTheEventLogAtEachStart() async throws {
        let rig = try HubRig(
            afterCode: callsEachRun([("usage.get", "{}"), ("usage.get", "{}")]))
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.readUsage], code: "draw()")
        let later = #"{"calendar.upcoming":[],"usage.get":{"weeks":1,\#(usageA.dropFirst())}"#
        try rig.writeSample(#"{"version":1,"calls":\#(later)}"#, in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(12, usageA)) })
        let line = "ideas: sample-data.json has answers this version doesn't use: "
            + "calendar.upcoming, weeks in usage.get."
        expectEqual(rig.log.values.filter { $0 == line }.count, 1)

        #expect(await hub.dev.reload("ideas") == nil)
        #expect(await waitUntil { rig.received(result(22, usageA)) })
        expectEqual(rig.log.values.filter { $0 == line }.count, 2)
        await hub.waitForWrites()
    }

    // A set lasts only for its run: the next run's storage starts from the file again.
    @Test func aRestartStartsFromTheFilesStorage() async throws {
        let rig = try HubRig(
            afterCode: callsEachRun([
                ("storage.get", #"{"key":"count"}"#),
                ("storage.set", #"{"key":"count","value":4}"#),
                ("storage.get", #"{"key":"count"}"#),
            ]))
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        try rig.writeSample(#"{"version":1,"storage":{"count":3}}"#, in: folder)
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(13, "4")) })
        #expect(rig.received(result(11, "3")))

        #expect(await hub.dev.reload("ideas") == nil)
        #expect(await waitUntil { rig.received(result(23, "4")) })
        #expect(rig.received(result(21, "3")))
        await hub.waitForWrites()
        #expect(!fileExists(try rig.storageFolder))
    }

    // R31: a missing, linked, too large or bad file stops the start with the panel's notice, and
    // the row says what's wrong with it. Once the file's right, the notice's Reload starts it.
    @Test func aBadSampleFileShowsItsNoticeAndDetail() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { hub.notice(of: "ideas") == .sampleDataInvalid })
        expectEqual(hub.problem(of: "ideas"), .sampleData(.missing))
        expectEqual(
            hub.problem(of: "ideas")?.text, "This module's folder has no sample-data.json.")
        let notice = ModuleNotice.sampleDataInvalid
        expectEqual(notice.text, "This module's sample data couldn't be read, so it didn't start.")
        expectEqual(notice.action, .reload)

        try rig.writeSample(#"{"version":1,"colour":"red"}"#, in: folder)
        hub.act(.reload, on: "ideas")
        #expect(await waitUntil { hub.problem(of: "ideas") == .sampleData(.unknownKey("colour")) })
        expectEqual(
            hub.problem(of: "ideas")?.text,
            "sample-data.json has a key Bifrost doesn't know: colour")
        expectEqual(hub.notice(of: "ideas"), .sampleDataInvalid)
        #expect(rig.pids.isEmpty)

        // The read keeps the rules of the module's other files: a link is no file, and one over
        // 1 MiB isn't valid JSON.
        let path = ModuleFolder.path(of: folder)
        let file = folder.appending(path: SampleData.fileName).path(percentEncoded: false)
        let elsewhere = rig.folder.appending("elsewhere.json")
        try Data(#"{"version":1}"#.utf8).write(to: URL(filePath: elsewhere))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: elsewhere)
        await expectEqual(
            DevFolder.sampleData(in: path, limits: .standard),
            .failure(.sampleData(.missing)))
        try FileManager.default.removeItem(atPath: file)
        try rig.writeSample(String(repeating: " ", count: 1_048_577), in: folder)
        await expectEqual(
            DevFolder.sampleData(in: path, limits: .standard),
            .failure(.sampleData(.notJSON)))

        try rig.writeSample(#"{"version":1}"#, in: folder)
        hub.act(.reload, on: "ideas")
        #expect(await waitUntil { rig.pids.count == 1 })
        #expect(hub.notice(of: "ideas") == nil)
        #expect(hub.problem(of: "ideas") == nil)
    }

    // Neither way asks: sample mode gives what the manifest asks for even after the user took a
    // permission away, and turning it off again leaves their grants as they were, so the real
    // run is refused the permission they took.
    @Test func switchingAsksNothing() async throws {
        let rig = try HubRig(
            afterCode: HubRig.recordPid + callsEachRun([("notify", #"{"title":"Hello"}"#)]))
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.notify], code: "draw()")
        try rig.writeSample(#"{"version":1}"#, in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        await ended(core.setPermission(.notify, on: false, module: "ideas"))
        let manifest = try #require(hub.entry("ideas")).manifest
        let shown = rig.links.seen.values.filter { $0 == "openHeimdall" }.count

        hub.dev.setSampleData(true, for: "ideas")
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(11, "null")) })
        #expect(rig.log.values.contains("ideas: Sample data: a notification, Hello"))
        #expect(core.desk.current == nil)

        hub.dev.setSampleData(false, for: "ideas")
        #expect(await waitUntil { rig.received(refused(21, .notAllowed)) })
        #expect(core.desk.current == nil)
        expectEqual(rig.links.seen.values.filter { $0 == "openHeimdall" }.count, shown)
        #expect(rig.links.notes.isEmpty)
        #expect(!core.record("ideas").grants.has(.notify, in: manifest))
    }

    // A press in sample mode would start a real session, so the button is off there, and on
    // again once the module's back on real data.
    @Test func theDiscussButtonIsOffInSampleMode() async throws {
        let rig = try HubRig(afterCode: HubRig.recordPid)
        defer { rig.remove() }
        let (hub, core) = (rig.hub, try rig.core)
        let folder = try rig.moduleFolder("ideas", asks: [.discuss], code: "draw()")
        try rig.writeSample(#"{"version":1}"#, in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        // The runtime, and so the button, comes before the host has written its pid.
        #expect(await waitUntil { rig.pids.count == 1 && hub.canDiscuss("ideas") })

        hub.dev.setSampleData(true, for: "ideas")
        #expect(await waitUntil { rig.pids.count == 2 })
        #expect(hub.sessions["ideas"]?.runtime != nil && hub.notice(of: "ideas") == nil)
        #expect(!hub.canDiscuss("ideas"))
        hub.discuss(DiscussRequest(title: "Look", cards: []), from: "ideas")
        #expect(core.desk.current == nil)

        hub.dev.setSampleData(false, for: "ideas")
        #expect(await waitUntil { rig.pids.count == 3 && hub.canDiscuss("ideas") })
    }

    // R27: sample-data.json changing reloads the module only while it's in sample mode, and the
    // reload's run reads the new file and stays in sample mode.
    @Test func aSampleFileChangeReloadsOnlyInSampleMode() async throws {
        let watcher = FakeFolderWatcher()
        let rig = try HubRig(
            afterCode: HubRig.recordPid + callsEachRun([("usage.get", "{}")]), watcher: watcher)
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", asks: [.readUsage], code: "draw()")
        try rig.writeSample(usageSample(usageA), in: folder)
        #expect(try await rig.loadAllowing(folder) == nil)
        hub.panelOpened(mainPanel)
        #expect(await waitUntil { rig.received(result(11, "null")) })
        watcher.change(SampleData.fileName, in: folder)
        #expect(hub.dev.reloadTimers["ideas"] == nil)

        hub.dev.setSampleData(true, for: "ideas")
        #expect(await waitUntil { rig.received(result(21, usageA)) })
        try rig.writeSample(usageSample(usageB), in: folder)
        watcher.change(SampleData.fileName, in: folder)
        expectEqual(hub.dev.reloadTimers["ideas"]?.isPending, true)
        rig.clock.advance(by: .milliseconds(300))
        #expect(await waitUntil { rig.reloads == 1 })
        #expect(await waitUntil { rig.received(result(31, usageB)) })
        expectEqual(hub.entry("ideas")?.sampleData, true)

        hub.dev.setSampleData(false, for: "ideas")
        #expect(await waitUntil { rig.received(result(41, "null")) })
        watcher.change(SampleData.fileName, in: folder)
        #expect(hub.dev.reloadTimers["ideas"]?.isPending != true)
    }

    // The switch is saved with the module, so the next launch's hub has it on, and a Reload of
    // the module keeps it.
    @Test func theSwitchSurvivesTheStore() async throws {
        let rig = try HubRig()
        defer { rig.remove() }
        let hub = rig.hub
        let folder = try rig.moduleFolder("ideas", code: "draw()")
        #expect(await hub.dev.load(folder: folder) == nil)
        hub.dev.setSampleData(true, for: "ideas")
        #expect(await hub.dev.reload("ideas") == nil)
        expectEqual(hub.entry("ideas")?.sampleData, true)
        await hub.waitForWrites()

        let next = rig.anotherHub()
        defer { next.stopAll() }
        await next.waitForOpen()
        expectEqual(next.entry("ideas")?.sampleData, true)
        next.dev.setSampleData(false, for: "ideas")
        await next.waitForWrites()
        let last = rig.anotherHub()
        defer { last.stopAll() }
        await last.waitForOpen()
        expectEqual(last.entry("ideas")?.sampleData, false)
    }
}
