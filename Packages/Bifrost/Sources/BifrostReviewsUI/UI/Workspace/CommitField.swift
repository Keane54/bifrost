// The two boxes for the commit in the sheet of Merge (docs/behaviour/review-window.md, "Merging").
// They're the same text view as the box of a comment, and like that one they keep nothing
// themselves. No key in them merges: Return only makes a new line in the description, Cmd+Return
// does nothing, and Esc closes the sheet.
import AppKit
import BifrostLook
import SwiftUI

struct CommitField: NSViewRepresentable {
    // Asked for when it's needed, as SwiftUI can still update a box with what it knew before your
    // last key.
    let text: () -> String
    let label: String
    // A title. It wraps when it's long, and it never has a line break in it.
    let isOneLine: Bool
    let type: (String) -> Void
    let close: () -> Void

    func makeCoordinator() -> Keeper { Keeper(self) }

    func makeNSView(context: Context) -> WritingTextView {
        // The older text system, as only that one tells how high its text is before it's drawn.
        let view = WritingTextView(usingTextLayoutManager: false)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = WritingLook.font
        view.textColor = SoftLook.text.nsColor
        view.insertionPointColor = SoftLook.strong.nsColor
        let lines = NSMutableParagraphStyle()
        lines.lineSpacing = WritingLook.leading
        view.defaultParagraphStyle = lines
        view.typingAttributes[.paragraphStyle] = lines
        view.textContainerInset = WritingLook.inset
        view.textContainer?.lineFragmentPadding = 0
        // The commit gets what's typed, so nothing turns into something else.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.setAccessibilityLabel(label)
        view.string = text()
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: WritingTextView, context: Context) {
        context.coordinator.shown = self
        view.isEditable = context.environment.isEnabled
        let now = text()
        guard view.string != now, !view.hasMarkedText() else { return }
        // GitHub's text is another one now. Cmd+Z would make the old one yours.
        view.show(now)
        view.undo.removeAllActions()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView view: WritingTextView, context: Context
    ) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 400
        // Its text follows the width of the view, and one with no width yet says that a text which
        // wraps has no height at all.
        if view.frame.width == 0 { view.setFrameSize(NSSize(width: width, height: 0)) }
        let least = isOneLine ? 0 : WritingLook.leastHeight
        return CGSize(width: width, height: max(least, view.height(at: width)))
    }

    @MainActor
    final class Keeper: NSObject, NSTextViewDelegate {
        var shown: CommitField

        init(_ shown: CommitField) { self.shown = shown }

        func textDidChange(_ note: Notification) {
            guard let view = note.object as? WritingTextView else { return }
            view.invalidateIntrinsicContentSize()
            // Only what's typed here is told. A text it was given comes from the model already.
            if !view.isGiven { shown.type(view.string) }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { (view as? WritingTextView)?.undo }

        // Lines that are pasted into a title become one.
        func textView(
            _ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString new: String?
        ) -> Bool {
            guard shown.isOneLine, let new, new.contains(where: \.isNewline) else { return true }
            let line = new.split(whereSeparator: \.isNewline).joined(separator: " ")
            view.insertText(line, replacementRange: range)
            return false
        }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): shown.close()
            case #selector(NSResponder.insertTab(_:)): view.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab(_:)): view.window?.selectPreviousKeyView(nil)
            case #selector(NSResponder.insertNewline(_:)),
                #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                #selector(NSResponder.insertLineBreak(_:)):
                return shown.isOneLine
            default: return false
            }
            return true
        }
    }
}
