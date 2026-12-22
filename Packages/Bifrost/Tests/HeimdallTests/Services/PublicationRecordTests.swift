import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The publication record as Bifrost reads it, and what one read of a dev module's folder makes of
// the record, the marker and the files (DevFolder.read). Every folder is made inside the test's
// own temporary folder.

private let manifest = #"{"framework":1,"id":"ideas","name":"Ideas","#
    + #""panels":[{"id":"main","title":"Ideas"}],"version":"1.0.0"}"#
private let code = "globalThis.ready = true;\n"
private let sample = #"{"version":1}"#

private func hash(_ text: String) -> String { ModuleCode.sha256(of: Data(text.utf8)) }

// A record as the writer gives it, with each hash the test chooses.
private func record(
    code: String = hash(code), manifest: String = hash(manifest), sample: String? = hash(sample),
    format: String = "1"
) -> String {
    let sampleValue = sample.map { #""\#($0)""# } ?? "null"
    return #"{"format":\#(format),"files":{"module.js":"\#(code)","#
        + #""bifrost-module.json":"\#(manifest)","sample-data.json":\#(sampleValue)}}"#
}

private func parse(_ text: String) -> Result<PublicationRecord, PublicationState> {
    PublicationRecord.parse(Data(text.utf8))
}

// A folder with the files given, each left out when it's nil.
private func folder(
    in parent: TemporaryFolder, record: String? = nil, marker: Bool = false,
    files: [String: String?] = [:]
) throws -> URL {
    let folder = URL(filePath: parent.appending("ideas"), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let all: [String: String?] = [
        ModuleFolder.manifestName: manifest, ModuleFolder.codeName: code,
        SampleData.fileName: sample,
    ].merging(files) { _, given in given }
    for case (let name, let text?) in all {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }
    if let record {
        try Data(record.utf8).write(to: folder.appending(path: PublicationRecord.fileName))
    }
    if marker { try Data().write(to: folder.appending(path: PublicationRecord.markerName)) }
    return folder
}

private func state(of folder: URL) async -> PublicationState? {
    guard case .success(let snapshot) = await DevFolder.read(
        folder, limits: .standard, inventory: .current)
    else { return nil }
    return snapshot.state
}

// Records a later SDK could write. They're here with a type, as the compiler gives up on them inside
// the Test macro.
private let laterRecords: [(String, String)] = [
    ("a key", String(record().dropLast()) + #","note":1}"#),
    ("a file", record().replacing(#""files":{"#, with: #""files":{"styles.css":"\#(hash("a"))","#)),
    ("8 levels", String(record().dropLast()) + #","more":[[[[[[[1]]]]]]]}"#),
    ("16 KiB", record() + String(repeating: " ", count: 16_384 - record().utf8.count)),
]

// A folder's case: what it holds and what it reads as.
struct FolderCase: Sendable, CustomTestStringConvertible {
    let name: String
    let record: String?
    let marker: Bool
    let files: [String: String?]
    let state: PublicationState

    var testDescription: String { name }
}

let folderCases: [FolderCase] = [
    FolderCase(
        name: "a matching record", record: record(), marker: false, files: [:], state: .complete),
    FolderCase(
        name: "a matching record with no sample data",
        record: record(sample: nil), marker: false, files: [SampleData.fileName: nil],
        state: .complete),
    FolderCase(
        name: "a matching record and the marker of a writer that hasn't changed anything yet",
        record: record(), marker: true, files: [:], state: .complete),
    FolderCase(name: "no record", record: nil, marker: false, files: [:], state: .legacy),
    FolderCase(name: "the marker alone", record: nil, marker: true, files: [:], state: .incomplete),
    FolderCase(
        name: "the marker in an empty folder", record: nil, marker: true,
        files: [
            ModuleFolder.manifestName: nil, ModuleFolder.codeName: nil, SampleData.fileName: nil,
        ],
        state: .incomplete),
    FolderCase(
        name: "a new module.js under an old record", record: record(), marker: true,
        files: [ModuleFolder.codeName: "globalThis.ready = 2;\n"], state: .incomplete),
    FolderCase(
        name: "new sample data under an old record, with no marker", record: record(),
        marker: false, files: [SampleData.fileName: #"{"version":1,"storage":{}}"#],
        state: .incomplete),
    FolderCase(
        name: "a sample file the record says there isn't", record: record(sample: nil),
        marker: false, files: [:], state: .incomplete),
    FolderCase(
        name: "a sample file the record has that's gone", record: record(), marker: false,
        files: [SampleData.fileName: nil], state: .incomplete),
    FolderCase(
        name: "a truncated record", record: String(record().prefix(30)), marker: false,
        files: [:], state: .malformed),
    FolderCase(
        name: "a newer format", record: record(format: "2"), marker: false, files: [:],
        state: .unsupported(2)),
    FolderCase(
        name: "a newer format a writer is replacing", record: record(format: "2"), marker: true,
        files: [:], state: .incomplete),
    FolderCase(
        name: "a malformed record a writer is replacing", record: "{", marker: true, files: [:],
        state: .incomplete),
]

@Suite("Publication record", .testTimeLimit)
struct PublicationRecordTests {
    @Test func theWritersRecordReads() {
        #expect(
            parse(record())
                == .success(
                    PublicationRecord(
                        codeSha256: hash(code), manifestSha256: hash(manifest),
                        sampleSha256: hash(sample))))
        #expect(
            parse(record(sample: nil))
                == .success(
                    PublicationRecord(
                        codeSha256: hash(code), manifestSha256: hash(manifest), sampleSha256: nil)))
        // JSON has one number type, so 1.0 is format 1, and the writer's own layout reads too.
        #expect((try? parse(record(format: "1.0")).get()) != nil)
        let pretty = "{\n  \"format\": 1,\n  \"files\": {\n    \"module.js\": \"\(hash(code))\",\n"
            + "    \"bifrost-module.json\": \"\(hash(manifest))\",\n"
            + "    \"sample-data.json\": null\n  }\n}\n"
        #expect((try? parse(pretty).get()) != nil)
    }

    @Test(arguments: [
        ("a newer format", record(format: "2"), PublicationState.unsupported(2)),
        ("an older format", record(format: "0"), .unsupported(0)),
        ("a newer format of another shape", #"{"format":7}"#, .unsupported(7)),
        ("not JSON", "format 1", .malformed),
        ("truncated", String(record().dropLast(5)), .malformed),
        ("an array", "[1]", .malformed),
        ("no format", #"{"files":{}}"#, .malformed),
        ("a format that's a string", record(format: #""1""#), .malformed),
        ("a format that's a fraction", record(format: "1.5"), .malformed),
        ("a format that's true", record(format: "true"), .malformed),
        ("no files", #"{"format":1}"#, .malformed),
        (
            "another file in place of the sample data",
            record().replacing(#""sample-data.json""#, with: #""extra.json""#), .malformed
        ),
        ("upper-case hex", record(code: hash(code).uppercased()), .malformed),
        ("a short hash", record(code: String(hash(code).dropLast())), .malformed),
        ("a missing manifest hash", record(manifest: ""), .malformed),
        (
            "a sample hash that isn't a string",
            record().replacing(#""\#(hash(sample))""#, with: "1"), .malformed
        ),
        ("too big", String(repeating: " ", count: PublicationRecord.maxBytes + 1), .malformed),
    ])
    func aRecordBifrostCantUse(_ name: String, _ text: String, _ state: PublicationState) {
        #expect(parse(text) == .failure(state), "\(name)")
    }

    // A later SDK can add to a record within format 1, up to 16 KiB and 8 levels, and this Bifrost
    // still holds the three files it knows to their hashes.
    @Test(arguments: laterRecords)
    func aRecordWithANewKeyStillLoads(_ name: String, _ text: String) async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try folder(in: parent, record: text)
        #expect(await state(of: folder) == .complete, "\(name)")
        try Data("globalThis.ready = 2;\n".utf8).write(
            to: folder.appending(path: ModuleFolder.codeName))
        #expect(await state(of: folder) == .incomplete, "\(name)")
    }

    @Test func aRecordPastTheNewLimitsIsMalformed() {
        let deep = String(record().dropLast()) + #","more":[[[[[[[[1]]]]]]]]}"#
        #expect(parse(deep) == .failure(.malformed))
        #expect(PublicationRecord.maxBytes == 16_384)
    }

    @Test(arguments: folderCases)
    func aFolderReadsAs(_ given: FolderCase) async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let folder = try folder(
            in: parent, record: given.record, marker: given.marker, files: given.files)
        // The empty folder with only the marker has nothing to load, but it's still unfinished
        // rather than a legacy folder with no manifest.
        #expect(await state(of: folder) == given.state)
    }

    // A complete publication's files are the build, checked as a Load checks them, with the
    // sample data as read; a legacy folder's are too, with nothing to vouch for the sample data.
    @Test func aWholeBuildIsCheckedAndKeepsItsSampleData() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let complete = try folder(in: parent, record: record())
        let read = try await DevFolder.read(complete, limits: .standard, inventory: .current).get()
        let build = try #require(read.build)
        #expect(build.verified)
        #expect(build.files.codeSha256 == hash(code))
        #expect(build.sampleSha256 == hash(sample))
        #expect(build.module.sampleSha256 == hash(sample))
        try FileManager.default.removeItem(
            at: complete.appending(path: PublicationRecord.fileName))
        let legacy = try await DevFolder.read(complete, limits: .standard, inventory: .current)
            .get()
        #expect(legacy.state == .legacy)
        #expect(legacy.build?.verified == false)
    }

    // A legacy folder is refused for what it always was, and a complete one whose manifest
    // Bifrost wouldn't take is refused the same way, while a folder part way is never refused for
    // its files.
    @Test func refusalsComeOnlyFromAWholeBuild() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let noManifest = try folder(in: parent, files: [ModuleFolder.manifestName: nil])
        #expect(
            await DevFolder.read(noManifest, limits: .standard, inventory: .current).map(\.state)
                == .failure(.noManifest))
        try FileManager.default.removeItem(at: noManifest)

        let badManifest = "{"
        let complete = try folder(
            in: parent, record: record(manifest: hash(badManifest)),
            files: [ModuleFolder.manifestName: badManifest])
        #expect(
            await DevFolder.read(complete, limits: .standard, inventory: .current).map(\.state)
                == .failure(.manifest(.notJSON)))
        try Data().write(to: complete.appending(path: PublicationRecord.markerName))
        try Data("x".utf8).write(to: complete.appending(path: ModuleFolder.codeName))
        #expect(await state(of: complete) == .incomplete)
    }

    // A file the record names that's over Bifrost's cap can't be hashed, but the writer only ever
    // renames whole files, so with nothing else different it's refused for its size rather than
    // waited on for ever. With the marker there, or another file different, it's still part way.
    @Test func aFileOverTheCapThatTheRecordNamesIsRefusedForItsSize() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let big = "x" + String(repeating: " ", count: ModuleLimits.standard.codeBytes)
        let over = try folder(
            in: parent, record: record(code: hash(big)), files: [ModuleFolder.codeName: big])
        #expect(
            await DevFolder.read(over, limits: .standard, inventory: .current).map(\.state)
                == .failure(.codeTooLarge))
        try Data().write(to: over.appending(path: PublicationRecord.markerName))
        #expect(await state(of: over) == .incomplete)
        try FileManager.default.removeItem(at: over.appending(path: PublicationRecord.markerName))
        try Data("{}".utf8).write(to: over.appending(path: ModuleFolder.manifestName))
        #expect(await state(of: over) == .incomplete)
    }

    // The record and the marker are read through the folder's own open, never through a link: a
    // record that's a link is one Bifrost can't use, and a link named as the marker still counts.
    @Test func linksNeverStandInForTheRecord() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let outside = URL(filePath: parent.appending("record.json"))
        try Data(record().utf8).write(to: outside)
        let linked = try folder(in: parent)
        try FileManager.default.createSymbolicLink(
            at: linked.appending(path: PublicationRecord.fileName), withDestinationURL: outside)
        #expect(await state(of: linked) == .malformed)
        try FileManager.default.removeItem(at: linked.appending(path: PublicationRecord.fileName))
        try FileManager.default.createSymbolicLink(
            at: linked.appending(path: PublicationRecord.markerName), withDestinationURL: outside)
        #expect(await state(of: linked) == .incomplete)
    }

    // DevFolder.load, which the tests and the old-client runs use, refuses a folder with no whole
    // build with what it reads as.
    @Test func loadRefusesAFolderWithNoWholeBuild() async throws {
        let parent = try TemporaryFolder()
        defer { parent.remove() }
        let marked = try folder(in: parent, marker: true)
        #expect(
            await DevFolder.load(marked, limits: .standard, inventory: .current)
                == .failure(.publication(.incomplete)))
    }
}
