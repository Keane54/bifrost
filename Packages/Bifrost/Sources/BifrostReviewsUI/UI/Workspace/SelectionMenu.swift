// What you can do with selected code (docs/behaviour/review-code.md, "Selecting and
// copying"). The menu under the selection and the one of the right button are made from one list.
import AppKit
import BifrostLook
import SwiftUI

package struct CodeAction: Identifiable {
    package var name: String
    package var symbol: String
    package var key: Character
    var modifiers: NSEvent.ModifierFlags = []
    // It's the agent that does it.
    var isAgents = false
    // It acts on the line or the selection the page knows of.
    var run: @MainActor () -> Void

    package var id: String { name }
    var keyText: String { (modifiers == .command ? "\u{2318}" : "") + key.uppercased() }

    // The code does this by itself, so it's there in every viewer.
    static func copy(_ run: @escaping @MainActor () -> Void) -> Self {
        CodeAction(
            name: "Copy", symbol: "square.on.square", key: "c", modifiers: .command, run: run)
    }
}

// What the page offers for selected code, on top of Copy.
package struct CodeActions {
    package var all: [CodeAction] = []
    // A box stands where the menu under the selection would be.
    package var isCovered = false
    // The same, asked for right after the page has heard of a new selection.
    package var isCoveredNow: @MainActor () -> Bool = { false }

    package init(
        _ all: [CodeAction] = [], isCovered: Bool = false,
        isCoveredNow: @escaping @MainActor () -> Bool = { false }
    ) {
        self.all = all
        self.isCovered = isCovered
        self.isCoveredNow = isCoveredNow
    }
}

extension ReviewPage {
    var codeActions: CodeActions {
        var all = [
            CodeAction(name: "Comment", symbol: "bubble.left", key: "c") { [weak self] in
                self?.writing.comment()
            },
            CodeAction(name: "Private note", symbol: "note.text", key: "n") { [weak self] in
                self?.notes.write()
            },
        ]
        if canExplain {
            all.append(
                CodeAction(name: "Explain", symbol: "sparkle", key: "e", isAgents: true) {
                    [weak self] in self?.explainLines()
                })
        }
        return CodeActions(all, isCovered: writing.hidesMenu) { [weak self] in
            self?.writing.hidesMenu ?? true
        }
    }
}

// Under the end of what's selected.
struct SelectionMenu: View {
    let actions: [CodeAction]
    let copy: CodeAction
    let choose: (CodeAction) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(actions) { row($0) }
            HairLine().padding(.vertical, 4)
            row(copy)
        }
        .padding(.vertical, 4)
        .frame(width: 216)
        .background(SoftLook.band.color)
        .border(Look.controlEdge.color)
    }

    private func row(_ action: CodeAction) -> some View {
        Button {
            choose(action)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: action.symbol).font(.system(size: 12)).frame(width: 14)
                    .foregroundStyle((action.isAgents ? Look.agent : SoftLook.text).color)
                    .accessibilityHidden(true)
                Text(action.name)
                Spacer(minLength: 0)
                Text(action.keyText).font(WritingLook.text(.second))
                    .foregroundStyle(SoftLook.faint.color).accessibilityHidden(true)
            }
        }
        .buttonStyle(RowStyle())
    }

    private struct RowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Face(configuration: configuration)
        }

        private struct Face: View {
            let configuration: Configuration
            @State private var isPointed = false

            var body: some View {
                let isLit = isPointed || configuration.isPressed
                configuration.label
                    .font(WritingLook.name)
                    .foregroundStyle((isLit ? SoftLook.strong : SoftLook.text).color)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(isLit ? Look.accent.opacity(0.18).color : .clear)
                    .contentShape(.rect)
                    .onHover { isPointed = $0 }
            }
        }
    }
}

extension NSMenuItem {
    @MainActor
    static func action(
        _ action: CodeAction, isOn: Bool = true, _ run: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem.running(action.name, isOn: isOn, run)
        item.keyEquivalent = String(action.key)
        item.keyEquivalentModifierMask = action.modifiers
        var image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
        if action.isAgents {
            image = image?.withSymbolConfiguration(.init(paletteColors: [Look.agent.nsColor]))
        }
        item.image = image
        return item
    }
}
