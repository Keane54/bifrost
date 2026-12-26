import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// How a manifest that only a later SDK would write reads: what's malformed, what's incompatible
// and what's most likely a typo.
@Suite("Reading a later manifest")
struct ManifestReadingTests {
    // What an install, a Load or a start would say of the manifest, nil when it can run.
    private func refusal(_ read: ManifestReading) -> LoadRefusal? {
        switch read {
        case .manifest(let manifest):
            HostInventory.current.incompatibility(of: manifest).map(LoadRefusal.needsNewerBifrost)
        case .later(let later): HostInventory.current.refusal(of: later)
        }
    }

    // A manifest that says it needs something this build hasn't got is incompatible, whatever else
    // in it Bifrost doesn't know. A broken one never is, whatever it requires, and with everything
    // it requires met, something Bifrost doesn't know in it is a typo.
    @Test(arguments: try ReadingCase.all())
    func eachManifestReadsAsTheSharedTableSays(_ row: ReadingCase) {
        let read = ModuleManifest.read(row.manifest)
        switch row.reads {
        case .taken:
            guard case .success(.manifest(let manifest)) = read else {
                Issue.record("It didn't read as a manifest: \(read)")
                return
            }
            #expect(refusal(.manifest(manifest)) == nil && row.refusal == nil)
        case .incompatible:
            guard case .success(let reading) = read,
                case .needsNewerBifrost(let found)? = refusal(reading)
            else {
                Issue.record("It wasn't incompatible: \(read)")
                return
            }
            expectEqual(found.logLine, row.logLine)
            expectEqual(found.text, "Incompatible with this version of Bifrost.")
        case .refused:
            switch read {
            case .success(let reading):
                expectEqual(refusal(reading), row.refusal.map(LoadRefusal.manifest))
            case .failure(let refusal): expectEqual(refusal, row.refusal)
            }
        }
        switch ModuleManifest.parse(row.manifest) {
        case .success: #expect(row.refusal == nil)
        case .failure(let refusal): expectEqual(refusal, row.refusal)
        }
    }

    // What's kept of a manifest that only a later Bifrost can read in full is enough to say which
    // module and version it is, and what it needs.
    @Test func aLaterManifestKeepsWhatSaysWhyItCantRun() throws {
        let text = #"{"id":"notes","name":"Notes","framework":1,"version":"2.0.0","theme":"dark","#
            + #""panels":[{"id":"main","title":"Notes"}],"requires":\#(laterRequires),"#
            + #""permissions":[\#(laterEntry()),\#(laterEntry(optional: true, id: "contacts"))]}"#
        guard case .later(let later) = try ModuleManifest.read(Data(text.utf8)).get() else {
            Issue.record("It read as a manifest this Bifrost knows all of")
            return
        }
        #expect(later.id == "notes" && later.version.text == "2.0.0")
        #expect(later.requires == ["slack": slackLater] && later.codeSha256 == nil)
        expectEqual(later.requiredUnknown, ["calendar-read"])
        expectEqual(later.first, .unknownKey("theme"))
    }

    // A list over its cap is walked to its end, so what bounds the work is the file's own cap. Each
    // of these is a manifest of exactly that size whose one list fills it, and it reads as a later
    // Bifrost's well within the limit, which reading each entry against all the others wouldn't.
    @Test(.timeLimit(.minutes(1)), arguments: LongList.allCases)
    func theLargestManifestReadsInTime(_ list: LongList) throws {
        let data = list.manifest(bytes: ModuleFolder.manifestBytes)
        expectEqual(data.count, ModuleFolder.manifestBytes)
        let clock = ContinuousClock()
        let start = clock.now
        let read = ModuleManifest.read(data)
        guard case .success(let reading) = read,
            case .needsNewerBifrost(let found)? = refusal(reading)
        else {
            Issue.record("It wasn't incompatible")
            return
        }
        #expect(clock.now - start < .seconds(30))
        #expect(found.logLine.utf8.count < 4_000)
    }
}

// The lists in a manifest with a cap on their count, and a manifest filled with one of them.
enum LongList: String, CaseIterable, Sendable {
    case panels, permissions, hosts, requires

    private func entry(_ index: Int) -> String {
        switch self {
        case .panels: #"{"id":"p\#(index)","title":"P"}"#
        case .permissions: #"{"id":"p\#(index)","reason":"R"}"#
        case .hosts: #""h\#(index).example.com""#
        case .requires: #""c\#(index)":1"#
        }
    }

    func manifest(bytes: Int) -> Data {
        let start = #"{"id":"notes","name":"Notes","framework":1,"version":"2.0.0","#
        let panels = #""panels":[{"id":"main","title":"Notes"}],"#
        let later = #""requires":{"later-capability":1},"#
        let (open, close) =
            switch self {
            case .panels: (start + later + #""panels":["#, "]}")
            case .permissions: (start + panels + later + #""permissions":["#, "]}")
            case .hosts:
                (
                    start + panels + later
                        + #""permissions":[{"id":"open-links","reason":"R","hosts":["#, "]}]}"
                )
            case .requires: (start + panels + #""requires":{"#, "}}")
            }
        var text = open + entry(0)
        var index = 1
        while true {
            let next = "," + entry(index)
            guard text.utf8.count + next.utf8.count + close.utf8.count <= bytes else { break }
            text += next
            index += 1
        }
        text += close
        return Data((text + String(repeating: " ", count: bytes - text.utf8.count)).utf8)
    }
}
