import Observation

// The values of the look that the panel bodies read: the Interface scale and the Panel
// transparency. The app sets them at each change of the settings.
@MainActor
@Observable
package final class PanelLook {
    package var interfaceScale = 100
    // The Panel transparency in percent: the header of an Overview table has the panel colour.
    package var panelTransparency = ThemeTokens.defaultTransparency

    package init() {}

    package var metrics: CanvasMetrics { CanvasMetrics(interfaceScale: interfaceScale) }
}
