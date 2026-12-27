// The text box of a comment or a reply: the Mac's own text view, which grows with its text. It
// tells every letter at once and keeps nothing itself. Its undo is its own, so Cmd+Z in it never
// takes back a viewed file. Cmd+Return adds to the draft, and Esc closes it with the text kept.
import AppKit
import BifrostLook
import SwiftUI

struct WritingField: NSViewRepresentable {
    // Both are asked for when they're needed. SwiftUI can still update a box with what it knew
    // before your last key, and that would bring back an older text, or the focus to a box that's
    // closing.
    let text: () -> String
    let wantsFocus: () -> Bool
    let label: String
    // 0: it's as high as its text, for a box of one line that grows.
    var leastHeight = WritingLook.leastHeight
    let type: (String) -> Void
    let finish: () -> Void
    let close: () -> Void
    let tookFocus: () -> Void
    // Which box it is, for one that can close while you're typing in another.
    var box: UUID?
    // The room its buttons take under it, which comes into view along with it.
    var foot: CGFloat = 0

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
        // It can be code, and straight quotes have to stay straight.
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
        view.finish = finish
        view.tookFocus = tookFocus
        view.box = box
        view.foot = foot
        view.show(text())
        view.wantsFocus = wantsFocus
        view.takeFocus()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView view: WritingTextView, context: Context
    ) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 400
        return CGSize(width: width, height: max(leastHeight, view.height(at: width)))
    }

    @MainActor
    final class Keeper: NSObject, NSTextViewDelegate {
        var shown: WritingField

        init(_ shown: WritingField) { self.shown = shown }

        func textDidChange(_ note: Notification) {
            guard let view = note.object as? WritingTextView else { return }
            view.invalidateIntrinsicContentSize()
            // Only what's typed here is told. A text it was given comes from the draft already.
            if !view.isGiven { shown.type(view.string) }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { (view as? WritingTextView)?.undo }

        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            shown.close()
            return true
        }
    }
}

final class WritingTextView: NSTextView {
    let undo = UndoManager()
    var finish: () -> Void = {}
    var tookFocus: () -> Void = {}
    var box: UUID?
    var foot: CGFloat = 0
    var wantsFocus: () -> Bool = { false }
    // Its text is being put in from the draft.
    private(set) var isGiven = false

    // The accent is round it while you type.
    private var isFocused = false { didSet { needsDisplay = true } }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { isFocused = true }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let left = super.resignFirstResponder()
        if left { isFocused = false }
        return left
    }

    override func draw(_ dirty: NSRect) {
        // Before the text, as drawing that leaves only the room inside the insets to draw in.
        (isFocused ? Look.accent : Look.controlEdge).nsColor.setFill()
        bounds.frame(withWidth: 1, using: .sourceOver)
        super.draw(dirty)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // A text from somewhere else: a suggestion, or the same draft in Feedback. Cmd+Z takes it back.
    func show(_ text: String) {
        guard string != text, !hasMarkedText() else { return }
        isGiven = true
        defer { isGiven = false }
        let whole = NSRange(location: 0, length: string.utf16.count)
        guard shouldChangeText(in: whole, replacementString: text) else { return }
        textStorage?.replaceCharacters(
            in: whole, with: NSAttributedString(string: text, attributes: typingAttributes))
        didChangeText()
        setSelectedRange(NSRange(location: text.utf16.count, length: 0))
    }

    func height(at width: Double) -> Double {
        guard let textContainer, let layoutManager else { return 0 }
        let inset = textContainerInset
        let size = NSSize(width: max(1, width - 2 * inset.width), height: .greatestFiniteMagnitude)
        if textContainer.size != size { textContainer.size = size }
        layoutManager.ensureLayout(for: textContainer)
        return (layoutManager.usedRect(for: textContainer).height + 2 * inset.height).rounded(.up)
    }

    // Only a box you can see takes it.
    func takeFocus() {
        guard wantsFocus(), let window, !isHiddenOrHasHiddenAncestor else { return }
        if window.firstResponder !== self {
            guard window.makeFirstResponder(self) else { return }
            setSelectedRange(NSRange(location: string.utf16.count, length: 0))
        }
        // The page changes on this, and SwiftUI may be in the middle of an update.
        Task { [weak self] in
            guard let self else { return }
            tookFocus()
            var shown = bounds
            shown.size.height += foot
            scrollToVisible(shown)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        takeFocus()
    }

    // It can be asked for while its tab isn't the one that shows yet.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        takeFocus()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if window?.firstResponder === self, flags == .command, event.specialKey == .carriageReturn {
            finish()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
