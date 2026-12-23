// The module row of the Performance panel's Bifrost section (docs/behaviour/health.md, "The
// panel"). Safety: the snapshots are values of the test and the UI state is in a temporary
// folder.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import BifrostHealth

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(metrics: CanvasMetrics(interfaceScale: 100), transparency: 15)
}

// The height the panel asks for in a window of 520 points with its Details open, showing a
// fresh sample with the use.
@MainActor
private func panelHeight(_ use: BifrostUse, store: UIStateStore) -> Double {
    var shown = PerformanceSnapshot.checking
    shown.level = .ok
    shown.headline = HealthText.ok(use.total)
    shown.bifrost = BifrostSection(use: use, trend: [], frameRate: 60, mainThreadDelay: nil)
    let snapshot = shown
    let model = PerformancePanelModel(
        snapshot: { snapshot }, clear: {}, stop: { _ in }, uiState: store, style: panelStyle,
        zone: .gmt)
    model.setDetailsOpen(true)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 520, height: 460), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = PassiveHostingView(rootView: PerformancePanel(model: model))
    window.contentView?.addSubview(host)
    host.frame = NSRect(x: 0, y: 0, width: 520, height: 460)
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
}

// The height of one line of the panel's text (the UI font at 12 units).
@MainActor
private func lineHeight() -> Double {
    NSHostingView(rootView: Text("B").font(panelStyle().font(12))).fittingSize.height
}

@MainActor
@Suite("performance panel modules")
struct PerformancePanelModulesTests {
    // With no module or job running there's no row at all. A host brings the row and its
    // largest, and a job adds its count.
    @Test func theRowShowsOnlyWhileAModuleOrJobRuns() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = await UIStateStore.open(
            file: folder.url.appending(path: "ui-state.json"), clock: ManualClock(),
            log: Recorder<StoreEvent>())
        var use = BifrostUse(
            app: Use(memory: mb(400), cpu: 2), terminals: .zero, terminalCount: 0,
            largestTerminal: 0)
        #expect(!use.showsModules)
        let none = panelHeight(use, store: store)

        use.modules = Use(memory: mb(120), cpu: 1)
        use.moduleCount = 1
        use.largestModule = ModuleProcessUse(name: "Ideas", memory: mb(120))
        #expect(use.showsModules)
        let host = panelHeight(use, store: store)
        #expect(host > none + 1.5 * lineHeight())

        use.modules = Use(memory: mb(420), cpu: 3)
        use.jobCount = 1
        let hostAndJob = panelHeight(use, store: store)
        #expect(hostAndJob > host + 0.5 * lineHeight())

        // A job whose host has gone still shows the row.
        use.moduleCount = 0
        use.largestModule = nil
        #expect(use.showsModules)
        await store.saveNow()
    }

    @Test func theModuleTextsAreTheApprovedOnes() {
        #expect(PerformanceText.modules(2) == "Modules (2)")
        #expect(
            PerformanceText.largest(ModuleProcessUse(name: "Ideas", memory: mb(120)))
                == "Largest: Ideas, 120 MB")
        #expect(
            PerformanceText.largest(ModuleProcessUse(name: "Ideas", memory: mb(1536)))
                == "Largest: Ideas, 1.5 GB")
        #expect(PerformanceText.moduleJobs(1) == "Module jobs (1)")
    }
}
