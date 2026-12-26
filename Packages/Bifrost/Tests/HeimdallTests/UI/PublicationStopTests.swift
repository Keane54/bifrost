import BifrostFoundation
import BifrostLayout
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import Heimdall

// What Bifrost Dev does when a build's publication into a dev module's folder stops part way and
// recovers later, at every point it can stop, for each kind of change a build makes, in sample
// mode and out of it. The writer is a model of the SDK's publish (modules/framework/src/build/
// publish.ts): it removes what an interrupted publication left in .staging, writes nothing when
// the folder holds the build and its record, and otherwise writes the marker, stages each changed
// file and the record, renames the changed files in the order module.js, sample-data.json (or
// unlinks it), bifrost-module.json, renames the record last and then removes the marker. The fake
// watcher reports each rename as the folder watch would, and the manual clock lets the 300 ms
// wait run out once at the stop and once after the next publication recovers, so the hub reads
// the folder at those two moments. everyStep is a slow publication instead, with the wait running
// out after every step, as it did on a loaded Mac. PublicationWriterTests drives the real writer
// the same way.
//
// Every row has to give one successful reload for a completed publication (none when only the
// sample data changed and the module isn't in sample mode, none when nothing changed), no run whose
// code, manifest and sample data come from two builds, and no refusal on the module's row. A
// panel opened again at the stop runs the last build the module loaded, with nothing on its row.

private let mainPanel = PanelID.module(id: "ideas", panel: "main")
private let usageA = #"{"fiveHour":null,"sevenDay":null,"source":"session","updatedAt":5}"#
private let usageB = #"{"fiveHour":null,"sevenDay":null,"source":"account","updatedAt":6}"#
private let reloadedLine = "ideas: Reloaded after its files changed."

// One build of the module: its code, the version its manifest gives, the usage.get answer in its
// sample data, and the permissions it asks for.
struct PublishedBuild: Equatable, Sendable {
    var code: String
    var version: String
    var usage: String
    var asks: [ModulePermission] = [.readUsage]
    // Keys the manifest gives before its own, such as one a later SDK writes that this Bifrost
    // doesn't know.
    var extra = ""
    // The module's id, which another build in the same folder can change.
    var id = "ideas"

    var manifest: String {
        let hash = ModuleCode.sha256(of: Data(code.utf8))
        let permissions = asks.map { #"{"id":"\#($0.rawValue)","reason":"To try it."}"# }
            .joined(separator: ",")
        return #"{\#(extra)"codeSha256":"\#(hash)","framework":1,"id":"\#(id)","name":"Ideas","#
            + #""panels":[{"id":"main","title":"Ideas"}],"permissions":[\#(permissions)],"#
            + #""version":"\#(version)"}"#
    }

    var sample: String { #"{"version":1,"calls":{"usage.get":\#(usage)}}"# }

    // The bytes the build publishes under the name, nil for none.
    func bytes(of name: String) -> Data? {
        switch name {
        case ModuleFolder.codeName: Data(code.utf8)
        case ModuleFolder.manifestName: Data(manifest.utf8)
        case SampleData.fileName: Data(sample.utf8)
        default: nil
        }
    }

    // The record the writer gives the build, as publish.ts writes it.
    var record: Data {
        let hash = { (name: String) in ModuleCode.sha256(of: bytes(of: name) ?? Data()) }
        return Data(
            """
            {
              "format": 1,
              "files": {
                "module.js": "\(hash(ModuleFolder.codeName))",
                "bifrost-module.json": "\(hash(ModuleFolder.manifestName))",
                "sample-data.json": "\(hash(SampleData.fileName))"
              }
            }

            """.utf8)
    }
}

let publishedA = PublishedBuild(code: "draw(1)", version: "1.0.0", usage: usageA)

// What the new build changes.
enum PublishedChange: String, Sendable, CaseIterable {
    case everything
    // module.js is the same, the manifest and the sample data aren't.
    case notCode
    case sampleOnly
    case nothing

    var build: PublishedBuild {
        switch self {
        case .everything: PublishedBuild(code: "draw(2)", version: "1.0.1", usage: usageB)
        case .notCode: PublishedBuild(code: "draw(1)", version: "1.0.1", usage: usageB)
        case .sampleOnly: PublishedBuild(code: "draw(1)", version: "1.0.0", usage: usageB)
        case .nothing: publishedA
        }
    }
}

// The writer's steps, in order, as publish.ts names them.
enum PublishStep: Int, Sendable, Comparable, CaseIterable {
    case recovered, marked, staged, code, sample, manifest, committed, cleaned

    static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }

    // The name of the file the step renames, for the three files' own steps.
    var file: String? {
        switch self {
        case .code: ModuleFolder.codeName
        case .sample: SampleData.fileName
        case .manifest: ModuleFolder.manifestName
        default: nil
        }
    }

    // The step as publish.ts and publish-stop.ts name it.
    var name: String {
        switch self {
        case .recovered: "recovered"
        case .marked: "marked"
        case .staged: "staged"
        case .code: "module.js"
        case .sample: "sample-data.json"
        case .manifest: "bifrost-module.json"
        case .committed: "committed"
        case .cleaned: "cleaned"
        }
    }
}

// Where the publication stops: after one of its steps, or not at all; everyStep lets the wait run
// out after every step instead. A change that leaves a file alone has no step for it, so a stop
// there is a stop after the step before.
enum PublicationStop: String, Sendable, CaseIterable {
    case marked, staged, afterCode, afterSample, afterManifest, complete, everyStep

    var last: PublishStep {
        switch self {
        case .marked: .marked
        case .staged: .staged
        case .afterCode: .code
        case .afterSample: .sample
        case .afterManifest: .manifest
        case .complete, .everyStep: .cleaned
        }
    }
}

// Successful reloads, runs that mixed two builds, and refusals the module's row showed.
struct PublicationOutcome: Equatable, Sendable, CustomStringConvertible {
    var reloads: Int
    var mixed: Int
    var refused: Int

    var description: String { "\(reloads) reloads, \(mixed) mixed, \(refused) refused" }
}

struct PublicationRow: Sendable, CustomTestStringConvertible {
    let change: PublishedChange
    let sampleMode: Bool
    let stop: PublicationStop
    let target: PublicationOutcome

    var testDescription: String {
        "\(change.rawValue), \(sampleMode ? "sample mode" : "live"), \(stop.rawValue)"
    }
}

let publicationRows: [PublicationRow] = PublishedChange.allCases.flatMap { change in
    [false, true].flatMap { sampleMode in
        let reloads =
            switch change {
            case .everything, .notCode: 1
            case .sampleOnly: sampleMode ? 1 : 0
            case .nothing: 0
            }
        let target = PublicationOutcome(reloads: reloads, mixed: 0, refused: 0)
        // A build the folder already holds publishes nothing, so there's no stop to try.
        let stops: [PublicationStop] = change == .nothing ? [.complete] : PublicationStop.allCases
        return stops.map {
            PublicationRow(change: change, sampleMode: sampleMode, stop: $0, target: target)
        }
    }
}

// publish.ts's file operations on the module's folder, each rename or unlink of a name the hub
// watches reported to the fake watcher. Each publication works out what's changed when it starts,
// from the folder as it is then, as the real writer does.
@MainActor
struct RecordPublish {
    let folder: URL
    let watcher: FakeFolderWatcher

    var staging: URL { folder.appending(path: ".staging", directoryHint: .isDirectory) }
    var marker: URL { folder.appending(path: PublicationRecord.markerName) }
    var record: URL { folder.appending(path: PublicationRecord.fileName) }
    nonisolated static let files = [
        ModuleFolder.codeName, SampleData.fileName, ModuleFolder.manifestName,
    ]

    func path(_ url: URL) -> String { url.path(percentEncoded: false) }

    func bytes(of name: String) -> Data? {
        FileManager.default.contents(atPath: path(folder.appending(path: name)))
    }

    // The publication's steps, from the folder as it is now.
    func steps(_ build: PublishedBuild) -> [(PublishStep, () throws -> Void)] {
        let changed = Self.files.filter { bytes(of: $0) != build.bytes(of: $0) }
        let recover: () throws -> Void = { try? FileManager.default.removeItem(at: staging) }
        let clean: () throws -> Void = {
            try? FileManager.default.removeItem(at: marker)
            try? FileManager.default.removeItem(at: staging)
        }
        guard !changed.isEmpty || bytes(of: PublicationRecord.fileName) != build.record else {
            return [(.recovered, recover), (.cleaned, clean)]
        }
        var steps: [(PublishStep, () throws -> Void)] = [
            (.recovered, recover),
            (.marked, { try Data().write(to: marker) }),
            (
                .staged,
                {
                    try FileManager.default.createDirectory(
                        at: staging, withIntermediateDirectories: false)
                    for name in changed {
                        try build.bytes(of: name)?.write(to: staging.appending(path: name))
                    }
                    try build.record.write(to: staging.appending(path: PublicationRecord.fileName))
                }
            ),
        ]
        for step in [PublishStep.code, .sample, .manifest] {
            guard let name = step.file, changed.contains(name) else { continue }
            steps.append((step, { try move(name, present: build.bytes(of: name) != nil) }))
        }
        steps.append((.committed, { try move(PublicationRecord.fileName, present: true) }))
        steps.append((.cleaned, clean))
        return steps
    }

    private func move(_ name: String, present: Bool) throws {
        let into = path(folder.appending(path: name))
        if present {
            guard Darwin.rename(path(staging.appending(path: name)), into) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } else {
            try FileManager.default.removeItem(atPath: into)
        }
        watcher.change(name, in: folder)
    }

    // Publishes the build in one go.
    func publish(_ build: PublishedBuild) throws {
        for (_, step) in steps(build) { try step() }
    }

    func holds(_ build: PublishedBuild) -> Bool {
        Self.files.allSatisfy { bytes(of: $0) == build.bytes(of: $0) }
            && bytes(of: PublicationRecord.fileName) == build.record
    }
}

// The hub's view of one row: the reloads the Event log says, the runs it has started and checked,
// and the refusals its row has shown.
@MainActor
final class PublicationWatch {
    let rig: HubRig
    let builds: [PublishedBuild]
    let sampleMode: Bool
    var mixed = 0
    var refused = 0
    var restarts = 0
    private var judged = 0
    private var showing = false

    init(rig: HubRig, builds: [PublishedBuild], sampleMode: Bool) {
        self.rig = rig
        self.builds = builds
        self.sampleMode = sampleMode
    }

    var reloads: Int { rig.log.values.filter { $0 == reloadedLine }.count }

    var outcome: PublicationOutcome {
        PublicationOutcome(reloads: reloads, mixed: mixed, refused: refused)
    }

    // Lets the wait run out, waits for the hub to finish what it does then, and looks at the runs
    // that started since the last look: each one's code, the manifest the hub holds and, in sample
    // mode, its sample data have to come from one build. A refusal counts once, when the row starts
    // showing it.
    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        rig.clock.advance(by: .milliseconds(300))
        let hub = rig.hub
        let settled = await waitUntil(sourceLocation: sourceLocation) {
            guard hub.dev.reloadTimers["ideas"]?.isPending != true,
                hub.dev.reloadingAfterChange.isEmpty
            else { return false }
            let runs = 1 + reloads + restarts
            return rig.runs == runs && publishedAnswers(rig).count == runs
        }
        #expect(settled, "the hub settled", sourceLocation: sourceLocation)
        look()
    }

    // Closes the panel and opens it again, which starts the module afresh, and waits for that
    // start to run or show a notice. True when it ran.
    func restart() async -> Bool {
        let hub = rig.hub
        hub.panelClosed(mainPanel)
        hub.panelOpened(mainPanel)
        let runs = rig.runs
        _ = await waitUntil {
            hub.notice(of: "ideas") != nil
                || (rig.runs == runs + 1 && publishedAnswers(rig).count == runs + 1)
        }
        let ran = hub.notice(of: "ideas") == nil
        if ran { restarts += 1 }
        look()
        return ran
    }

    private func look() {
        let problem = rig.hub.problem(of: "ideas") != nil
        if problem, !showing { refused += 1 }
        showing = problem
        let codes = publishedCodes(rig)
        guard codes.count > judged, let code = codes.last,
            let usage = publishedAnswers(rig).last,
            let version = rig.hub.entry("ideas")?.manifest.version.description
        else { return }
        judged = codes.count
        let consistent = builds.contains { build in
            FakeModuleHost.codeLine(build.code) == code && build.version == version
                && (!sampleMode || usage == build.usage)
        }
        if !consistent { mixed += 1 }
    }

    // The code of the newest run, as its code line gives it.
    var lastCode: String? { publishedCodes(rig).last }
}

// A hub with the module loaded from a complete publication of build A, its panel open and running.
@MainActor
func publishedRig(sampleMode: Bool, first: PublishedBuild = publishedA) async throws -> (
    HubRig, FakeFolderWatcher, URL
) {
    let watcher = FakeFolderWatcher()
    let rig = try HubRig(afterCode: publishedUsageEachRun, watcher: watcher)
    let folder = URL(filePath: rig.folder.appending("ideas"), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try RecordPublish(folder: folder, watcher: watcher).publish(first)
    #expect(try await rig.loadAllowing(folder) == nil)
    if sampleMode { rig.hub.dev.setSampleData(true, for: "ideas") }
    rig.hub.panelOpened(mainPanel)
    return (rig, watcher, folder)
}

@MainActor
@Suite("Module hub, a stopped publication", .testTimeLimit, .waitsForCleanup, .tags(.realProcess))
struct PublicationStopTests {
    init() throws { try TestSandbox.require() }

    @Test(arguments: publicationRows)
    func aStoppedPublicationAndItsRecovery(_ row: PublicationRow) async throws {
        let (rig, watcher, folder) = try await publishedRig(sampleMode: row.sampleMode)
        defer { rig.remove() }
        let newBuild = row.change.build
        let watch = PublicationWatch(
            rig: rig, builds: [publishedA, newBuild], sampleMode: row.sampleMode)
        await watch.settle()

        let writer = RecordPublish(folder: folder, watcher: watcher)
        if row.change != .nothing {
            for (step, run) in writer.steps(newBuild) where step <= row.stop.last {
                try run()
                if row.stop == .everyStep { await watch.settle() }
            }
            await watch.settle()
            if row.stop != .everyStep {
                // A panel opened at the stop runs the build the module has now, the last one it
                // loaded, with nothing on its row.
                let loaded = try #require(rig.hub.entry("ideas"))
                let running = [publishedA, newBuild].first {
                    $0.version == loaded.manifest.version.description
                        && ModuleCode.sha256(of: Data($0.code.utf8)) == loaded.codeSha256
                }
                #expect(await watch.restart(), "a start at the stop runs")
                expectEqual(watch.lastCode, running.map { FakeModuleHost.codeLine($0.code) })
            }
        }
        try writer.publish(newBuild)
        await watch.settle()

        #expect(writer.holds(newBuild))
        expectEqual(watch.outcome, row.target, "\(watch.outcome)")
    }
}

// Each run makes one usage.get call, numbered by its run (11, 21 and so on), as
// ModuleHubSampleTests' calls do, so a run's answer says which sample data it had.
let publishedUsageEachRun = #"""
    my $run = 1;
    if (open(my $count, '<', "$folder/runs")) { $run = <$count> + 1; close($count); }
    open(my $runs, '>', "$folder/runs") or die "runs: $!";
    print $runs $run;
    close($runs);
    my $id = $run * 10 + 1;
    print '{"args":{},"id":' . $id . ',"name":"usage.get","type":"call"}', "\n";
    while (my $answer = <STDIN>) {
        if ($answer =~ /^\{"id":(\d+),"type":"ping"\}$/) {
            print "{\"id\":$1,\"type\":\"pong\"}\n";
        }
        print $received $answer;
        last if index($answer, '"id":' . $id . ',"type":"result"') >= 0;
    }

    """#

// The code line of each run, in order.
@MainActor
func publishedCodes(_ rig: HubRig) -> [String] {
    ((try? rig.fake.received()) ?? []).filter(FakeModuleHost.isCodeLine)
}

// The value of each run's usage.get answer, in order of the runs.
@MainActor
func publishedAnswers(_ rig: HubRig) -> [String] {
    let lines = (try? rig.fake.received()) ?? []
    var values: [String] = []
    for run in 1... {
        let prefix = #"{"id":\#(run * 10 + 1),"type":"result","value":"#
        guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { break }
        values.append(String(line.dropFirst(prefix.count).dropLast()))
    }
    return values
}
