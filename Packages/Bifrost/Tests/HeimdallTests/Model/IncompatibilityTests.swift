import Testing

@testable import Heimdall

// A manifest that requires these revisions, at version 1.5.0.
private func manifest(_ requires: [String: Int]?) -> ModuleManifest {
    ModuleManifest(
        id: "finder", name: "Finder", framework: 1, panels: [ModulePanel(id: "main", title: "A")],
        requires: requires, version: ModuleVersion.parse("1.5.0") ?? .zero)
}

// An inventory with Slack at revision 2 and Discuss at 1, and the releases given.
private func inventory(releases: [HostInventory.ReleaseRow] = []) -> HostInventory {
    HostInventory(
        capabilities: [
            "slack": .init(title: "Slack", revision: 2),
            "discuss": .init(title: "Discuss", revision: 1),
        ],
        releases: releases)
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
        #expect(found.unmet.map(\.capability) == ["discuss", "slack", "storage"])
        #expect(found.minimumRelease == nil)
    }

    // With no release known to meet the requirements, the texts never name one or say to update
    // (user decision, 2026-12-17), and a capability this build doesn't have at all gets the same
    // text, as this build doesn't know its title and the raw id stays in the Event log.
    @Test func withNoKnownReleaseTheTextsNameNone() throws {
        let below = try #require(inventory().incompatibility(of: manifest(["slack": 3])))
        #expect(below.text == "Incompatible with this version of Bifrost.")
        #expect(below.updateText(keeping: "1.4.2") == "1.5.0 is incompatible. Keeping 1.4.2.")
        #expect(below.goBackText == "Previous version incompatible with Bifrost.")
        let missing = try #require(
            inventory().incompatibility(of: manifest(["slack": 3, "github": 1])))
        #expect(missing.text == "Incompatible with this version of Bifrost.")
        #expect(!missing.text.contains("github"))
        #expect(missing.updateText(keeping: "1.4.2") == "1.5.0 is incompatible. Keeping 1.4.2.")
        #expect(missing.goBackText == "Previous version incompatible with Bifrost.")
        #expect(LoadRefusal.needsNewerBifrost(below).text == below.text)
        #expect(ModuleNotice.needsNewerBifrost(below).text == below.text)
        #expect(ModuleNotice.needsNewerBifrost(below).action == nil)
        #expect(ModuleNotice.of(.needsNewerBifrost(below)) == .needsNewerBifrost(below))
        #expect(
            InstallRefusal.updateNeedsNewerBifrost(below, installed: "1.4.2").text
                == "1.5.0 is incompatible. Keeping 1.4.2.")
        #expect(
            InstallRefusal.goBackNeedsNewerBifrost(below).text
                == "Previous version incompatible with Bifrost.")
        #expect(InstallRefusal.load(.needsNewerBifrost(below)).text == below.text)
    }

    // Once the release table knows the first release that meets every requirement, each text
    // names it, missing capability or not.
    @Test func aKnownReleaseIsNamed() throws {
        let releases = [
            HostInventory.ReleaseRow(bifrost: "1.8.0", capabilities: ["slack": 2, "discuss": 1]),
            HostInventory.ReleaseRow(bifrost: "1.9.0", capabilities: ["slack": 3, "discuss": 1]),
            HostInventory.ReleaseRow(
                bifrost: "1.10.0", capabilities: ["slack": 3, "discuss": 2, "github": 1]),
        ]
        let known = inventory(releases: releases)
        let below = try #require(known.incompatibility(of: manifest(["slack": 3])))
        #expect(below.minimumRelease == "1.9.0")
        #expect(below.text == "Requires Bifrost 1.9.0 or later.")
        #expect(
            below.updateText(keeping: "1.4.2") == "1.5.0 requires Bifrost 1.9.0. Keeping 1.4.2.")
        #expect(below.goBackText == "Previous version requires Bifrost 1.9.0.")
        let missing = try #require(known.incompatibility(of: manifest(["slack": 3, "github": 1])))
        #expect(missing.minimumRelease == "1.10.0")
        #expect(missing.text == "Requires Bifrost 1.10.0 or later.")
        // Past the last row there's no release to name yet.
        let later = try #require(known.incompatibility(of: manifest(["slack": 4])))
        #expect(later.minimumRelease == nil)
        #expect(later.text == "Incompatible with this version of Bifrost.")
    }

    // The Event log's line has the technical detail the texts leave out: every unmet requirement
    // in name order, as capability@revision with what this build has of it, in the user's words
    // (2026-12-17). A requirement this build meets isn't listed.
    @Test func theLogLineHasEveryUnmetRequirement() throws {
        let found = try #require(
            inventory().incompatibility(of: manifest(["slack": 3, "github": 1, "discuss": 1])))
        #expect(
            found.logLine
                == "finder 1.5.0 incompatible. Requires github@1 (unavailable), slack@3 "
                + "(available: 2).")
    }
}
