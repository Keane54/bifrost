import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import Heimdall

// The switches on an approval's optional permissions: which rows have one, how each starts, and
// what Allow then gives.

private func asked(_ permission: ModulePermission, optional: Bool = true) -> PermissionRequest {
    PermissionRequest(permission: permission, reason: "To help.", optional: optional)
}

private func approval(
    _ permissions: [PermissionRequest], kind: ApprovalRequest.Kind = .load,
    refused: Set<ModulePermission> = [], new: Set<ModulePermission>? = nil
) -> ApprovalRequest {
    var approval = ApprovalRequest(
        module: "ideas", name: "Ideas", source: "/Users/test/code/ideas", tier: .standard,
        permissions: permissions, new: new ?? Set(permissions.map(\.permission)), kind: kind)
    approval.refused = refused
    return approval
}

private let twoOptional = [
    asked(.notify, optional: false), asked(.readUsage), asked(.readSessions),
]

@MainActor
private final class SwitchRig {
    let clock = ManualClock()
    let desk: HeimdallDesk
    let panels: HeimdallPanels

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: clock, roots: { [] },
            startSession: { _, _ in .failure(.startGaveNoId) }, recordSession: { _ in },
            open: {}, close: {})
        panels = HeimdallPanels(
            desk: desk, style: { Self.style }, chooseFolder: { nil }, home: "/Users/test",
            clock: clock)
    }

    static var style: PanelStyle {
        PanelStyle(
            metrics: CanvasMetrics(interfaceScale: 100),
            transparency: ThemeTokens.defaultTransparency)
    }

    // Puts the approval up and waits until it has shown long enough for a click to count.
    func ask(_ approval: ApprovalRequest) async throws
        -> (item: DeskItem.ID, outcome: Task<ApprovalOutcome, Never>)
    {
        let desk = desk
        let outcome = Task { await desk.outcome(of: approval) }
        await waitUntil { desk.current != nil }
        let item = try #require(panels.shownItem?.id)
        clock.advance(by: HeimdallPanels.settle)
        return (item, outcome)
    }
}

@MainActor
@Suite("Permission switches", .testTimeLimit, .tags(.window))
struct PermissionSwitchTests {
    // Allow with nothing touched gives everything, and one that's off is what the user declined.
    @Test func allowGivesWhatsOn() async throws {
        let rig = SwitchRig()
        let first = try await rig.ask(approval(twoOptional))
        #expect(rig.panels.switchedOff(item: first.item).isEmpty)
        rig.panels.answer(true, item: first.item)
        #expect(await ended(first.outcome) == .allowed(PermissionChoice()))

        let second = try await rig.ask(approval(twoOptional))
        rig.panels.setPermission(.readUsage, on: false, item: second.item)
        rig.panels.setPermission(.readSessions, on: false, item: second.item)
        rig.panels.setPermission(.readSessions, on: true, item: second.item)
        rig.panels.setPermission(.notify, on: false, item: second.item)
        #expect(rig.panels.switchedOff(item: second.item) == [.readUsage])
        rig.panels.answer(true, item: second.item)
        #expect(
            await ended(second.outcome) == .allowed(PermissionChoice(declined: [.readUsage])))

        // The next approval's switches start afresh.
        let third = try await rig.ask(approval(twoOptional))
        #expect(rig.panels.switchedOff(item: third.item).isEmpty)
        rig.panels.answer(false, item: third.item)
        #expect(await ended(third.outcome) == .denied)
    }

    // One the user turned off before starts off, so Allow alone never turns it back on, and
    // switching it on there does.
    @Test func oneTurnedOffBeforeStartsOff() async throws {
        let rig = SwitchRig()
        let again = approval(
            twoOptional, kind: .reload, refused: [.readUsage], new: [.readSessions])
        let first = try await rig.ask(again)
        #expect(rig.panels.switchedOff(item: first.item) == [.readUsage])
        rig.panels.answer(true, item: first.item)
        #expect(await ended(first.outcome) == .allowed(PermissionChoice()))
        let second = try await rig.ask(again)
        rig.panels.setPermission(.readUsage, on: true, item: second.item)
        rig.panels.answer(true, item: second.item)
        #expect(
            await ended(second.outcome) == .allowed(PermissionChoice(restored: [.readUsage])))
    }

    // llm-jobs-auto only starts jobs, so it goes off with llm-jobs, can't be used until that's
    // back on, and then has the state the user left it in.
    @Test func autoGoesOffWithJobs() async throws {
        let rig = SwitchRig()
        let jobs = approval([asked(.jobs), asked(.jobsAuto)])
        let ask = try await rig.ask(jobs)
        rig.panels.setPermission(.jobs, on: false, item: ask.item)
        let off = rig.panels.switchedOff(item: ask.item)
        #expect(off == [.jobs, .jobsAuto])
        #expect(ApprovalView.rows(jobs, off: off).map(\.toggle?.canSwitch) == [true, false])
        rig.panels.setPermission(.jobs, on: true, item: ask.item)
        #expect(rig.panels.switchedOff(item: ask.item).isEmpty)
        rig.panels.setPermission(.jobs, on: false, item: ask.item)
        rig.panels.answer(true, item: ask.item)
        #expect(
            await ended(ask.outcome)
                == .allowed(PermissionChoice(declined: [.jobs, .jobsAuto])))
    }

    // Every approval but a Settings switch's has them, on its optional rows alone.
    @Test(arguments: [
        ApprovalRequest.Kind.load, .reload, .install, .update, .newPermissions, .askAgain,
        .switchedOn,
    ])
    func onlyOptionalRowsHaveASwitch(_ kind: ApprovalRequest.Kind) {
        let rows = ApprovalView.rows(approval(twoOptional, kind: kind))
        #expect(rows.count == 3)
        for row in rows {
            let has = row.optional && kind != .switchedOn
            #expect((row.toggle != nil) == has, "\(row.title)")
            #expect(row.toggle?.on != false && row.toggle?.canSwitch != false)
        }
    }

    // In the panel each one is a check box named for its permission, and a press of it changes
    // what Allow gives and nothing else.
    @Test func thePanelDrawsAndSwitchesThem() async throws {
        let rig = SwitchRig()
        let request = approval(twoOptional)
        let ask = try await rig.ask(request)
        let shown = ShownBlocks([])
        defer { shown.close() }
        let panels = rig.panels
        shown.show(SwitchedDetails(panels: panels, item: ask.item, approval: request))
        let boxes = {
            shown.elements.filter { $0.role == .checkBox }.compactMap(\.label).sorted()
        }
        let optional = [ModulePermission.readUsage, .readSessions].map(\.title).sorted()
        await shown.render { boxes() == optional }
        #expect(boxes() == optional)
        let box = shown.elements.first {
            $0.role == .checkBox && $0.label == ModulePermission.readUsage.title
        }
        #expect(try #require(box).press())
        #expect(await waitUntil { panels.switchedOff(item: ask.item) == [.readUsage] })
        #expect(rig.desk.current?.id == ask.item)
        panels.answer(true, item: ask.item)
        #expect(await ended(ask.outcome) == .allowed(PermissionChoice(declined: [.readUsage])))
    }

    // What a module's start asks says why, that nothing's given meanwhile and that Not now lasts.
    @Test func theStartsAskSaysWhy() {
        let one =
            " It runs without it until you allow it, and Not now leaves it off. You can change "
            + "it later in Settings > Modules."
        let more =
            " It runs without these until you allow them, and Not now leaves them off. You can "
            + "change any of them later in Settings > Modules."
        // What counts is what it lists, the unanswered ones, not all the module asks for.
        let both = [asked(.readUsage), asked(.notify)]
        let cases: [(Set<ModulePermission>, String)] = [
            ([.readUsage], one), ([.readUsage, .notify], more),
        ]
        for (unanswered, ending) in cases {
            let new = approval(both, kind: .newPermissions, new: unanswered)
            #expect(
                ApprovalView.intro(new)
                    == "This version of Bifrost can give Ideas something it asked for before."
                    + ending)
            let again = approval(both, kind: .askAgain, new: unanswered)
            #expect(
                ApprovalView.intro(again)
                    == "Bifrost has no saved answer for what Ideas may do." + ending)
        }
        for kind in [ApprovalRequest.Kind.newPermissions, .askAgain] {
            let ask = approval([asked(.readUsage)], kind: kind)
            #expect(ApprovalView.heading(ask) == "Allow Ideas?")
            #expect(ApprovalView.buttons(ask.kind) == ("Not now", "Allow"))
            #expect(ApprovalView.rows(ask).allSatisfy { !$0.new })
        }
    }
}

// The part of the panel above its buttons, drawn as ApprovalView draws it but outside its scroll
// view, which the fixture can't see into.
private struct SwitchedDetails: View {
    let panels: HeimdallPanels
    let item: DeskItem.ID
    let approval: ApprovalRequest

    var body: some View {
        let (panels, item) = (panels, item)
        ApprovalDetails(
            approval: approval, source: "~/code/ideas", style: SwitchRig.style,
            off: panels.switchedOff(item: item),
            set: { panels.setPermission($0, on: $1, item: item) })
    }
}
