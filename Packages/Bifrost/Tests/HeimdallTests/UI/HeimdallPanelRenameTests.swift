import BifrostLayout
import BifrostLook
import BifrostTestSupport
import SwiftUI
import Testing

@testable import Heimdall

// An update's approval in Heimdall's panel when the release renames the module and when it
// doesn't (1C M3). The panel's own tests keep their helpers private, so this file has its own
// small approval and style.

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

private let repo = "github.com/example-owner/ideas-module"

// The Ideas module's update from 1.2.0 to 1.3.0, which the new manifest calls name and the user
// installed as fromName, asking for nothing new.
private func ideasUpdate(
    name: String, fromName: String?, kind: ApprovalRequest.Kind = .update
) -> ApprovalRequest {
    ApprovalRequest(
        module: "ideas", name: name, source: repo, tier: .standard,
        permissions: [PermissionRequest(permission: .notify, reason: "Reminds you about ideas.")],
        new: [], kind: kind, version: "1.3.0", fromVersion: "1.2.0",
        notes: "Fixes the due date.", fromName: fromName)
}

extension HeimdallPanelTests {
    // A release that renames the module keeps the name the user installed in the heading, so
    // they know which module it is, and says what it's called now in a line above the intro.
    @Test func anUpdateThatRenamesSaysTheNewName() async throws {
        let approval = ideasUpdate(name: "Idea Board", fromName: "Ideas")
        expectEqual(ApprovalView.heading(approval), "Update Ideas to 1.3.0?")
        expectEqual(ApprovalView.renamed(approval), "This version renames it to Idea Board.")
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ApprovalDetails(approval: approval, source: repo, style: panelStyle()))
        await shown.render { shown.element("Update Ideas to 1.3.0?") != nil }
        #expect(shown.element("This version renames it to Idea Board.") != nil)
        #expect(shown.element("You're on 1.2.0. Here's what the release says is new:") != nil)
        #expect(shown.element("Update Idea Board to 1.3.0?") == nil)
    }

    // An update that keeps its name has no rename line, and nor does one that doesn't say what
    // it was installed as, which names the module from its manifest as before. Only an update
    // says it, so an install carrying another name never shows the line.
    @Test func anUpdateThatKeepsItsNameHasNoRenameLine() async throws {
        for fromName in ["Ideas", nil] {
            let approval = ideasUpdate(name: "Ideas", fromName: fromName)
            expectEqual(ApprovalView.heading(approval), "Update Ideas to 1.3.0?")
            #expect(ApprovalView.renamed(approval) == nil)
            let shown = ShownBlocks([])
            defer { shown.close() }
            shown.show(ApprovalDetails(approval: approval, source: repo, style: panelStyle()))
            await shown.render { shown.element(ApprovalView.nothingNew) != nil }
            #expect(shown.element("Update Ideas to 1.3.0?") != nil)
            #expect(
                !shown.elements.contains {
                    $0.label?.hasPrefix("This version renames") == true
                        || $0.value?.hasPrefix("This version renames") == true
                })
        }
        let install = ideasUpdate(name: "Idea Board", fromName: "Ideas", kind: .install)
        expectEqual(ApprovalView.heading(install), "Install Idea Board?")
        #expect(ApprovalView.renamed(install) == nil)
    }
}
