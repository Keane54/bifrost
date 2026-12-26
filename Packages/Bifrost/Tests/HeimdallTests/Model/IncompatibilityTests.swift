import BifrostTestSupport
import Testing

@testable import Heimdall

// A manifest that requires these revisions, at version 1.5.0.
private func manifest(_ requires: [String: Int]?) -> ModuleManifest {
    ModuleManifest(
        id: "finder", name: "Finder", framework: 1, panels: [ModulePanel(id: "main", title: "A")],
        requires: requires, version: ModuleVersion.parse("1.5.0") ?? .zero)
}

// An inventory with Slack at revision 2 and Discuss at 1.
private func inventory() -> HostInventory {
    HostInventory(capabilities: [
        "slack": .init(revision: 2),
        "discuss": .init(revision: 1),
    ])
}

@Suite("Incompatibility")
struct IncompatibilityTests {
    // A manifest with no requires, or one the inventory meets, is fine, and one it doesn't has
    // every unmet requirement, sorted, with its id and version.
    @Test func onlyAnUnmetRequirementIsIncompatible() throws {
        #expect(inventory().incompatibility(of: manifest(nil)) == nil)
        #expect(inventory().incompatibility(of: manifest(["slack": 2, "discuss": 1])) == nil)
        let found = try #require(
            inventory().incompatibility(of: manifest(["slack": 3, "discuss": 2, "storage": 1])))
        #expect(found.id == "finder" && found.version.text == "1.5.0")
        expectEqual(found.unmet.map(\.capability), ["discuss", "slack", "storage"])
    }

    // The texts never name a release or say to update, as a build only knows the releases before
    // it, and a capability this build doesn't have at all gets the same text, as a message never
    // names a capability (user decisions, 2026-12-17). The raw id stays in the Event log.
    @Test func theTextsNameNoReleaseAndNoCapability() throws {
        let below = try #require(inventory().incompatibility(of: manifest(["slack": 3])))
        expectEqual(below.text, "Incompatible with this version of Bifrost.")
        expectEqual(below.updateText(keeping: "1.4.2"), "1.5.0 is incompatible. Keeping 1.4.2.")
        expectEqual(below.goBackText, "Previous version incompatible with Bifrost.")
        let missing = try #require(
            inventory().incompatibility(of: manifest(["slack": 3, "github": 1])))
        expectEqual(missing.text, "Incompatible with this version of Bifrost.")
        #expect(!missing.text.contains("github"))
        expectEqual(missing.updateText(keeping: "1.4.2"), "1.5.0 is incompatible. Keeping 1.4.2.")
        expectEqual(missing.goBackText, "Previous version incompatible with Bifrost.")
        expectEqual(LoadRefusal.needsNewerBifrost(below).text, below.text)
        expectEqual(ModuleNotice.needsNewerBifrost(below).text, below.text)
        #expect(ModuleNotice.needsNewerBifrost(below).action == nil)
        expectEqual(ModuleNotice.of(.needsNewerBifrost(below)), .needsNewerBifrost(below))
        expectEqual(
            InstallRefusal.updateNeedsNewerBifrost(below, installed: "1.4.2").text,
            "1.5.0 is incompatible. Keeping 1.4.2.")
        expectEqual(
            InstallRefusal.goBackNeedsNewerBifrost(below).text,
            "Previous version incompatible with Bifrost.")
        expectEqual(InstallRefusal.load(.needsNewerBifrost(below)).text, below.text)
    }

    // The Event log's line has the technical detail the texts leave out: every unmet requirement
    // in name order, as capability@revision with what this build has of it, in the user's words
    // (2026-12-17). A requirement this build meets isn't listed.
    @Test func theLogLineHasEveryUnmetRequirement() throws {
        let found = try #require(
            inventory().incompatibility(of: manifest(["slack": 3, "github": 1, "discuss": 1])))
        expectEqual(
            found.logLine,
            "finder 1.5.0 incompatible. Requires github@1 (unavailable), slack@3 "
                + "(available: 2).")
    }
}
