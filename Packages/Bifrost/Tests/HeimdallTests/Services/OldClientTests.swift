import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The compiled old clients in Fixtures/OldClients against this Bifrost. The first suite only reads
// their files, so it runs with the other tests in the test sandbox. The second runs each one in
// the real module host with Heimdall's router answering its calls, and that can't happen in the
// test sandbox (RealModuleHost says why), so it only runs when scripts/module-host-check/
// old-clients.sh names a built host, as check.sh's old-clients step does.

@Suite("Old client fixtures")
struct OldClientFixtureTests {
    // A rebuild with a newer SDK would change these digests, and so would an edit to what it was
    // built from, so a fixture can't be swapped or drift without the test and its README saying
    // so. The folder holds exactly its files, so nothing can be added to built or source either.
    // Bifrost still has to load each one as a dev module with its sample data, as the real runs
    // below do.
    @Test(arguments: OldClient.all)
    func eachFixtureIsTheBuildItsREADMERecords(_ client: OldClient) throws {
        let folder = try client.folderURL()
        let listed = try client.listedFiles()
        let extra = listed.subtracting(OldClient.files).sorted()
        let missing = OldClient.files.subtracting(listed).sorted()
        #expect(extra.isEmpty && missing.isEmpty, "extra: \(extra), missing: \(missing)")
        let code = try Data(contentsOf: folder.appending(path: "built/module.js"))
        let manifest = try Data(contentsOf: folder.appending(path: "built/bifrost-module.json"))
        let sample = try Data(contentsOf: folder.appending(path: "built/sample-data.json"))
        expectEqual(ModuleCode.sha256(of: code), client.codeSha256)
        expectEqual(ModuleCode.sha256(of: manifest), client.manifestSha256)
        expectEqual(ModuleCode.sha256(of: sample), client.sampleSha256)
        expectEqual(
            Set(client.sourceSha256.keys.map { "source/\($0)" }),
            OldClient.files.filter { $0.hasPrefix("source/") })
        for (path, sha256) in client.sourceSha256 {
            let file = try Data(contentsOf: folder.appending(path: "source/\(path)"))
            expectEqual(ModuleCode.sha256(of: file), sha256, "source/\(path) has changed")
        }

        let readme = try String(contentsOf: folder.appending(path: "README.md"), encoding: .utf8)
        let recorded =
            [client.commit, client.codeSha256, client.manifestSha256, client.sampleSha256]
            + client.sourceSha256.values
        for text in recorded {
            #expect(readme.contains(text), "README.md doesn't record \(text)")
        }
        let source = try Data(contentsOf: folder.appending(path: "source/sample-data.json"))
        expectEqual(source, sample, "built's sample-data.json isn't the one in source")

        let files = try ModuleFolder.check(
            manifest: manifest, code: code, limits: .standard, inventory: .current
        ).get()
        expectEqual(files.manifest.codeSha256, client.codeSha256)
        _ = try SampleData.parse(sample, limits: .standard).get()
    }

    // The runs of the kept modules go through whatever KeptRelease.all finds, so finding nothing
    // would pass. The first release with a row in the release table has to have one.
    @Test func theFirstReleasesModuleIsFound() throws {
        struct Table: Decodable {
            struct Row: Decodable { let bifrost: String }
            let releases: [Row]
        }
        let file = try Repo.root().appending(path: "modules/protocol/releases.json")
        let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: file))
        guard let first = table.releases.first else { return }
        let found = KeptRelease.all.map(\.testDescription)
        #expect(found.contains("v\(first.bifrost)"), "found: \(found)")
    }

    // SDK 1.7.0 wrote no publication record and no requires, so its build reads as a legacy one
    // that needs nothing past the baseline every Bifrost has.
    @Test func aBuildOfSDK170LoadsAsALegacyOneOnTheBaseline() async throws {
        let read = await DevFolder.read(
            try OldClient.devClient.built(), limits: .standard, inventory: .current)
        let snapshot = try read.get()
        expectEqual(snapshot.state, .legacy)
        let build = try #require(snapshot.build)
        #expect(!build.verified && build.files.manifest.requires == nil)
        #expect(HostInventory.current.incompatibility(of: build.files.manifest) == nil)
    }
}

// Which checks a cut route has to turn red, and no others.
struct Disconnection: Sendable, CustomTestStringConvertible {
    let client: OldClient
    let route: String
    let failing: Set<String>

    var testDescription: String { "\(client.folder) without \(route)" }

    // Every call each old client makes. A route whose answer feeds a later step takes that
    // step down with it, as the module skips what it can't work out.
    static let all = [
        Disconnection(
            client: .devClient, route: "storage.get",
            failing: ["storage-default", "storage-roundtrip"]),
        Disconnection(client: .devClient, route: "storage.set", failing: ["storage-roundtrip"]),
        Disconnection(
            client: .devClient, route: "llm.job", failing: ["job-default", "job-explicit"]),
        Disconnection(
            client: .devClient, route: "sessions.list",
            failing: ["sessions", "notify", "storage-roundtrip", "panel"]),
        Disconnection(client: .devClient, route: "notify", failing: ["notify"]),
        Disconnection(client: .devClient, route: "usage.get", failing: ["refusal"]),
        Disconnection(client: .slackClient, route: "slack.channels", failing: ["channels"]),
        Disconnection(
            client: .slackClient, route: "slack.history",
            failing: ["history-default", "history-explicit", "user", "panel", "not-chosen"]),
        Disconnection(client: .slackClient, route: "slack.user", failing: ["user"]),
        Disconnection(client: .slackClient, route: "sessions.list", failing: ["refusal"]),
    ]
}

@MainActor
@Suite(
    "Old clients in the real host", .serialized, .testTimeLimit, .tags(.realProcess),
    .enabled(
        if: RealModuleHost.path != nil,
        "Needs a built host outside the test sandbox (scripts/module-host-check/old-clients.sh)"))
struct OldClientTests {
    // The compiled development client from the v1.7.0 source: storage, jobs, sessions and notify
    // through the router as that client calls them, and its own reading of the answers.
    @Test func theV170DevelopmentClientStillWorks() async throws {
        let run = try await OldClientRun.run(.devClient, host: RealModuleHost.require())
        Self.checkDevClient(run)
    }

    // Each module kept from a release sees and draws what it did in that release's own harness.
    @Test(arguments: KeptRelease.all)
    func aModuleKeptFromAReleaseStillWorks(_ kept: KeptRelease) async throws {
        let run = try await OldClientRun.run(built: kept.built, host: RealModuleHost.require())
        run.checkRan()
        expectEqual(compactJSON(run.seen), compactJSON(try kept.seen()), "\(run.log)")
    }

    // A state this build doesn't know, as a later Bifrost could answer with, reaches a module built
    // before it as the string it is, and the module goes on with the states it does know.
    @Test func aModuleSeesAStateItDoesntKnow() async throws {
        let rows = #"""
            [{"branch":"main","folder":"/work/alpha","name":"alpha","state":"needs-you"},
            {"branch":null,"folder":"/work/beta","name":"beta","state":"waiting-for-review"}]
            """#
        let sample = try SampleData.parse(
            Data(#"{"version":1,"calls":{"sessions.list":\#(rows)}}"#.utf8), limits: .standard
        ).get()
        let run = try await OldClientRun.run(
            .devClient, host: RealModuleHost.require(), sample: sample)
        run.checkRan()
        run.check("sessions", is: #"{"ok":true,"value":\#(rows)}"#)
        #expect(run.texts.contains("1 sessions need you: alpha"), "\(run.texts)")
    }

    // A sample file made for a later Bifrost, with a call and a field this one doesn't have, gives
    // a module built before either just the answers this one gives.
    @Test func aLaterSampleFileGivesAnOldModuleWhatThisBifrostHas() async throws {
        let sample = try SampleData.parse(
            Data(
                #"""
                {"version":1,"calls":{"calendar.upcoming":[],"sessions.list":[
                {"branch":"main","folder":"/work/alpha","name":"alpha","pins":2,
                "state":"needs-you"}]}}
                """#.utf8), limits: .standard
        ).get()
        expectEqual(sample.unused, ["calendar.upcoming", "pins in sessions.list"])
        let run = try await OldClientRun.run(
            .devClient, host: RealModuleHost.require(), sample: sample)
        run.checkRan()
        let row = #"{"branch":"main","folder":"/work/alpha","name":"alpha","state":"needs-you"}"#
        run.check("sessions", is: #"{"ok":true,"value":[\#(row)]}"#)
        #expect(run.texts.contains("1 sessions need you: alpha"), "\(run.texts)")
    }

    // The unreleased Slack and links client from eb0222a9: Slack reads through the router, the
    // policy's channel check, and both kinds of SourceLink through the block checks.
    @Test func theUnreleasedSlackClientStillWorks() async throws {
        let run = try await OldClientRun.run(.slackClient, host: RealModuleHost.require())
        Self.checkSlackClient(run)
    }

    // A SourceLink the block checks refuse pauses the old client's run, with the log line that
    // names the refusal. The Slack client links to the newest message it read, so a history whose
    // newest ts isn't one of Slack's leads it to draw a slack prop the checks refuse. Bifrost's
    // own services only ever answer with Slack's ts, so a router that hands the client that
    // history stands in for the data, which the pinned client draws as it is. The web link it
    // drew before stays on the panel, and the refused one never reaches it.
    @Test func aSourceLinkTheBlockChecksRefusePausesTheRun() async throws {
        let run = try await OldClientRun.run(.slackClient, host: RealModuleHost.require()) {
            NewestTs("1765103100", router: $0)
        }
        guard case .paused(.badProp(let node, "slack"))? = run.end else {
            Issue.record("the run ended \(String(describing: run.end)) with log \(run.log)")
            return
        }
        let line = "Paused because Bifrost refused a change it sent: bad-prop slack on \(node)."
        #expect(run.log.contains(line), "\(run.log)")
        #expect(run.reports["done"] == nil)
        let links = [#"{"label":"About this check","href":"https://example.com/"}"#]
        expectEqual(run.sourceLinks.map { compactJSON($0) }, links.map { compactJSON(wire($0)) })
    }

    // The 1.7.0 client's own bundle, with the one Text it draws made into something this version of
    // Bifrost doesn't have, as a module made for a later one would send. Bifrost is what tells the
    // reasons apart, so a module built long before gets the notice that says so.
    @Test(arguments: [
        (#"M1="Text""#, #"M1="Gauge""#, BatchRefusal.unknownBlock("Gauge")),
        ("(M1,{children:c})", "(M1,{footer:1,children:c})", .unknownProp(2, "footer")),
        ("(M1,{children:c})", #"(M1,{tone:"loud",children:c})"#, .unknownValue(2, "tone")),
    ])
    func anOldModuleWithSomethingUnknownSaysSo(
        _ from: String, _ to: String, _ refusal: BatchRefusal
    ) async throws {
        let run = try await OldClientRun.run(
            .devClient, host: RealModuleHost.require(), edit: (from, to))
        expectEqual(run.end, .paused(refusal), "\(run.log)")
        expectEqual(run.end.flatMap { ModuleNotice.of($0) }, .pausedOnUnknown)
        #expect(
            run.log.contains("Paused because Bifrost refused a change it sent: \(refusal)."),
            "\(run.log)")
    }

    // The same checks over a router with one route cut turn exactly that route's checks red, so
    // none of them would pass against a router that lost a call.
    @Test(arguments: Disconnection.all)
    func aCutRouteTurnsItsChecksRed(_ cut: Disconnection) async throws {
        let run = try await OldClientRun.run(cut.client, host: RealModuleHost.require()) {
            DisconnectedRoute(route: cut.route, router: $0)
        }
        let red = Recorder<String>()
        withKnownIssue("\(cut.route) is cut") {
            if cut.client.folder == OldClient.devClient.folder {
                Self.checkDevClient(run)
            } else {
                Self.checkSlackClient(run)
            }
        } matching: { issue in
            // The step is on a line of its own, after what expectEqual says about the values.
            let lines = issue.comments.flatMap { $0.rawValue.split(separator: "\n") }
            let step = cut.failing.first { step in lines.contains { $0.hasPrefix("[\(step)]") } }
            if let step { red.record(step) }
            return step != nil
        }
        expectEqual(Set(red.values), cut.failing)
    }

    // MARK: What each old client has to see

    private static let heading = "2 sessions need you: alpha, gamma"

    static func checkDevClient(_ run: OldClientRun) {
        run.checkRan()
        // Old defaults: an empty key reads as null, and a job that leaves json out is a text job.
        run.check("storage-default", is: #"{"ok":true,"type":"object","value":null}"#)
        run.check(
            "job-default", is: #"{"ok":true,"kind":"text","value":{"text":"The sky is blue."}}"#)
        // Explicit values: the job's input and json, so its JSON answer comes back.
        run.check(
            "job-explicit",
            is: #"{"ok":true,"kind":"json","value":{"json":{"clear":true,"colour":"blue"}}}"#)
        // An answer the module consumes and acts on: the rows as the client got them, then the
        // notification, the storage round trip and the panel, all made from the two that need
        // you. The notification has no body, another old default.
        run.check(
            "sessions",
            is: #"""
                {"ok":true,"value":[
                {"branch":"main","folder":"/work/alpha","name":"alpha","state":"needs-you"},
                {"branch":null,"folder":"/work/beta","name":"beta","state":"working"},
                {"branch":"fix-tests","folder":"/work/gamma","name":"gamma","state":"needs-you"}]}
                """#)
        run.check(
            "notify", is: #"{"ok":true,"type":"undefined","value":null,"title":"\#(heading)"}"#)
        #expect(
            run.services.contains("Sample data: a notification, \(heading)"),
            "[notify] the sample service logged \(run.services)")
        run.check(
            "storage-roundtrip", is: #"{"ok":true,"type":"object","value":["alpha","gamma"]}"#)
        #expect(run.texts.contains(heading), "[panel] the panel holds \(run.texts)")
        // A permission refusal, as the SDK's own error with the code the client branches on.
        run.check(
            "refusal",
            is: #"{"ok":false,"code":"not-allowed","callError":true,"name":"BifrostCallError"}"#)
    }

    static func checkSlackClient(_ run: OldClientRun) {
        run.checkRan()
        run.check(
            "channels",
            is: #"""
                {"ok":true,"value":[{"id":"C0123ABCD","name":"team-chat"},
                {"id":"C0456EFGH","name":"releases"}]}
                """#)
        // An old default: a read that leaves limit out gets the newest 30 of the channel's 32.
        let newest30 = (0..<30).map { #""\#(1_765_103_100 - $0 * 100).000100""# }
        run.check(
            "history-default",
            is: #"""
                {"ok":true,"count":30,"ts":[\#(newest30.joined(separator: ","))],
                "fetchedAt":null,"pending":false}
                """#)
        // An explicit limit, and the page the module then acts on.
        run.check(
            "history-explicit",
            is: #"""
                {"ok":true,"value":{"fetchedAt":null,"pending":false,"messages":[
                {"edited":false,"replies":2,
                "text":"The release build is green, so I'll tag it after lunch.",
                "threadTs":"1765103100.000100","ts":"1765103100.000100","user":"U0456EFGH"},
                {"edited":true,"replies":0,"text":"Message 31 of the day.","threadTs":null,
                "ts":"1765103000.000100","user":"U0123ABCD"}]}}
                """#)
        run.check("user", is: #"{"ok":true,"value":{"id":"U0456EFGH","name":"user-b"}}"#)
        // The block checks took both SourceLinks, the Slack one made from the newest message.
        let links = [
            #"""
            {"label":"Open the newest message",
            "slack":{"channel":"C0123ABCD","thread":"1765103100.000100","ts":"1765103100.000100"}}
            """#,
            #"{"label":"About this check","href":"https://example.com/"}"#,
        ].map { compactJSON(wire($0)) }
        expectEqual(
            run.sourceLinks.map { compactJSON($0) }, links, "[panel] the panel's SourceLinks")
        // Native policy: a channel the user didn't choose, then a permission the manifest
        // doesn't ask for.
        run.check(
            "not-chosen",
            is: #"""
                {"ok":false,"code":"channel-not-chosen","callError":true,"name":"BifrostCallError"}
                """#)
        run.check(
            "refusal",
            is: #"{"ok":false,"code":"not-allowed","callError":true,"name":"BifrostCallError"}"#)
    }
}
