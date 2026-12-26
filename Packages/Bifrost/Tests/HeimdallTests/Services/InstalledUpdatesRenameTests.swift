import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// An update of an installed module whose release renames it (1C M3), on InstallRig's real store
// and core.

extension InstalledUpdatesTests {
    // The approval names the module as the user installed it and carries the new name for the
    // rename line, and on Update the record takes the new name, so the next release that keeps
    // it asks under that name with no rename line.
    @Test func anUpdateNamesTheInstalledModule() async throws {
        let rig = try InstallRig()
        defer { rig.remove() }
        #expect(await rig.install(try prepared("1.2.0")) == nil)
        expectEqual(rig.demo?.manifest.name, "Demo")
        try scriptRelease(rig.host, tag: "v1.3.0", files: moduleBytes("1.3.0", name: "Demo Board"))
        let update = rig.updating()
        let approval = try #require(await rig.approval())
        #expect(approval.kind == .update && approval.name == "Demo Board")
        expectEqual(approval.fromName, "Demo")
        expectEqual(ApprovalView.heading(approval), "Update Demo to 1.3.0?")
        expectEqual(ApprovalView.renamed(approval), "This version renames it to Demo Board.")
        #expect(rig.answer(true))
        #expect(await ended(update) == nil)
        expectEqual(rig.demo?.manifest.name, "Demo Board")

        try scriptRelease(rig.host, tag: "v1.4.0", files: moduleBytes("1.4.0", name: "Demo Board"))
        let next = rig.updating()
        let kept = try #require(await rig.approval())
        #expect(kept.name == "Demo Board" && kept.fromName == "Demo Board")
        expectEqual(ApprovalView.heading(kept), "Update Demo Board to 1.4.0?")
        #expect(ApprovalView.renamed(kept) == nil)
        #expect(rig.answer(false))
        await expectEqual(ended(next), .cancelled)
    }
}
