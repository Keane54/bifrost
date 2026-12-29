import AppKit
import SwiftUI

// The view behind a button that a menu opens below. It takes no pointer input and is hidden from
// accessibility.
@MainActor
package final class AnchorBox {
    package weak var view: NSView?

    package init() {}
}

package struct ButtonAnchor: NSViewRepresentable {
    private let box: AnchorBox

    package init(box: AnchorBox) { self.box = box }

    package func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        box.view = view
        return view
    }

    package func updateNSView(_ view: AnchorView, context: Context) {
        box.view = view
    }
}

package final class AnchorView: NSView {
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }
    package override func isAccessibilityElement() -> Bool { false }
}
