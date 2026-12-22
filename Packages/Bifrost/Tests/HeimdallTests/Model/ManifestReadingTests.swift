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
            #expect(found.logLine == row.logLine)
            #expect(found.text == "Incompatible with this version of Bifrost.")
        case .refused:
            switch read {
            case .success(let reading):
                #expect(refusal(reading) == row.refusal.map(LoadRefusal.manifest))
            case .failure(let refusal): #expect(refusal == row.refusal)
            }
        }
        switch ModuleManifest.parse(row.manifest) {
        case .success: #expect(row.refusal == nil)
        case .failure(let refusal): #expect(refusal == row.refusal)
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
        #expect(later.requires == ["slack": 2] && later.codeSha256 == nil)
        #expect(later.requiredUnknown == ["calendar-read"])
        #expect(later.first == .unknownKey("theme"))
    }
}
