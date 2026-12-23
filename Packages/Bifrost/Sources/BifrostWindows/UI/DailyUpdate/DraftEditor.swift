// The editor of a draft of the Daily update panel (docs/behaviour/daily-update.md, "The panel").
// The draft is Markdown with **bold** parts (DailyMarkup). The editor shows each bold part in the
// bold face with no stars, and the user changes the text in place. Each change gives the draft
// back as Markdown (DraftEditor.markdown(of:)), so the draft of the service is always the text
// that the editor shows.
//
// The editor is an AppKit text view in a scroll view. A bold part has the bold attribute
// (DraftEditor.boldKey) and the bold face: text typed after a bold part stays bold, as in a
// rich text editor. A paste gives plain text only. The editor shows a new draft from the
// service (Redo, Use new draft) only when it differs from the Markdown of its own text
// (DailyUpdatePanelModel.showsDraftAgain), so a change of the user never moves the caret. The
// editor has its own undo manager, and a new draft clears it, so an undo never acts on the text
// of an earlier draft. A refresh can put new sentences into a draft while the user types in it, so
// the caret stays where they were.
//
// The text is prose, in lines of 20 that stop at 620, and the edge has the accent while the
// keyboard is in it. The space above a heading and the indent of a list item are paragraph styles
// (DraftEditor.setSpaces), so they're in no text that's saved, copied or sent.
import AppKit
import BifrostDailyUpdate
import BifrostLook
import SwiftUI

struct DraftEditor: NSViewRepresentable {
    // The draft as Markdown.
    var draft: String
    var font: NSFont
    var boldFont: NSFont
    // A change of the user, as Markdown.
    var edit: @MainActor (String) -> Void
    // The user moved the caret: how many characters are before it, and the text as it's shown.
    var caret: @MainActor (Int, String) -> Void = { _, _ in }

    // The attribute of a bold part.
    static let boldKey = NSAttributedString.Key("bifrost.draftBold")

    // The draft with each bold part in the bold face and with the bold attribute.
    static func attributed(
        _ markdown: String, font: NSFont, boldFont: NSFont
    ) -> NSAttributedString {
        let parts = DailyMarkup.attributed(markdown)
        let result = NSMutableAttributedString()
        for run in parts.runs {
            let text = String(parts[run.range].characters)
            let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
            var attributes: [NSAttributedString.Key: Any] = [
                .font: bold ? boldFont : font,
                .foregroundColor: (bold ? Look.strong : Look.text).nsColor,
            ]
            if bold { attributes[boldKey] = true }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        setSpaces(in: result, font)
        return result
    }

    // The space between two lines that the look gives prose, at the size of the font.
    static func spacing(_ font: NSFont) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(0, line(font) - (font.ascender - font.descender + font.leading))
        return style
    }

    private static func line(_ font: NSFont) -> CGFloat {
        CGFloat(Look.Role.prose.line / Look.Role.prose.size) * font.pointSize
    }

    // A paragraph that starts bold is a heading, with half a line above it unless it's the first or
    // comes after an empty line. The next lines of a list item start under its words.
    static func setSpaces(in text: NSMutableAttributedString, _ font: NSFont) {
        let words = text.string as NSString
        var isAfterText = false
        var start = 0
        while start < words.length {
            let range = words.paragraphRange(for: NSRange(location: start, length: 0))
            let paragraph = words.substring(with: range)
            let style = spacing(font)
            if isAfterText, text.attribute(boldKey, at: start, effectiveRange: nil) != nil {
                style.paragraphSpacingBefore = line(font) / 2
            }
            if let mark = ["- ", "\u{2022} "].first(where: paragraph.hasPrefix) {
                style.headIndent = (mark as NSString).size(withAttributes: [.font: font]).width
            }
            // Only what differs, so the text view lays out no more than it has to.
            var set = NSRange()
            let old = text.attribute(
                .paragraphStyle, at: start, longestEffectiveRange: &set, in: range)
            if old as? NSParagraphStyle != style || set != range {
                text.addAttribute(.paragraphStyle, value: style, range: range)
            }
            isAfterText = !paragraph.allSatisfy(\.isWhitespace)
            start = NSMaxRange(range)
        }
    }

    // The text as Markdown: each run with the bold attribute is a bold part (DailyMarkup.markdown).
    static func markdown(of text: NSAttributedString) -> String {
        var value = AttributedString()
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(boldKey, in: whole) { mark, range, _ in
            var run = AttributedString(text.attributedSubstring(from: range).string)
            if mark as? Bool == true { run.inlinePresentationIntent = .stronglyEmphasized }
            value.append(run)
        }
        return DailyMarkup.markdown(value)
    }

    // A text view with the setup of the editor.
    static func makeTextView() -> DraftTextView {
        let view = DraftTextView(frame: .zero)
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.lineFragmentPadding = 0
        let most = CGFloat.greatestFiniteMagnitude
        view.maxSize = NSSize(width: most, height: most)
        view.insertionPointColor = Look.accent.nsColor
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        return view
    }

    // Show the draft in the view when the rule asks for it: a draft that is not the text of the
    // view, or a new font.
    static func update(_ view: DraftTextView, draft: String, font: NSFont, boldFont: NSFont) {
        let again = DailyUpdatePanelModel.showsDraftAgain(
            draft, editorText: markdown(of: view.attributedString()),
            fontChanged: view.shownFont != font)
        guard again else { return }
        view.show(attributed(draft, font: font, boldFont: boldFont), font: font)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = Self.makeTextView()
        view.delegate = context.coordinator
        Self.update(view, draft: draft, font: font, boldFont: boldFont)
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? DraftTextView else { return }
        Self.update(view, draft: draft, font: font, boldFont: boldFont)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DraftEditor

        init(_ parent: DraftEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.edit(DraftEditor.markdown(of: view.attributedString()))
        }

        // Only the user's own move counts. A new draft places the caret by itself.
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? DraftTextView, !view.isShowing,
                view.window?.firstResponder === view
            else { return }
            let text = view.string
            let place = Range(NSRange(location: 0, length: view.selectedRange().location), in: text)
            guard let place else { return }
            parent.caret(text[place].count, text)
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            (view as? DraftTextView)?.undo
        }
    }
}

// The text view of the editor. It reads only plain text from a paste. It keeps the font of the
// last draft that it showed, so a new Interface scale shows the draft again, and it has its own
// undo manager.
final class DraftTextView: NSTextView {
    private(set) var shownFont: NSFont?
    // True while a draft of the service goes in.
    private(set) var isShowing = false
    let undo = UndoManager()

    // The space round the text and the width where a line stops, at the size of the font.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        let prose = CGFloat(Look.Role.prose.size)
        let unit = (shownFont?.pointSize ?? prose) / prose
        let inset = NSSize(width: 12 * unit, height: 12 * unit)
        if textContainerInset != inset { textContainerInset = inset }
        let width = min(620 * unit, max(1, frame.width - 24 * unit))
        guard let textContainer, textContainer.size.width != width else { return }
        textContainer.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
    }

    // Each change of the user, an undo too, can make a heading or a list item, or end one.
    override func didChangeText() {
        if let textStorage, let shownFont {
            textStorage.beginEditing()
            DraftEditor.setSpaces(in: textStorage, shownFont)
            textStorage.endEditing()
        }
        super.didChangeText()
    }

    // The edge of the draft has the accent while the keyboard is in it.
    override func becomeFirstResponder() -> Bool {
        let isIn = super.becomeFirstResponder()
        if isIn { showEdge(true) }
        return isIn
    }

    override func resignFirstResponder() -> Bool {
        let isOut = super.resignFirstResponder()
        if isOut { showEdge(false) }
        return isOut
    }

    private func showEdge(_ isOn: Bool) {
        guard let scroll = enclosingScrollView else { return }
        scroll.wantsLayer = true
        scroll.layer?.borderColor = Look.accent.cgColor
        scroll.layer?.borderWidth = isOn ? 1 : 0
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    // Where the caret goes in the new text: after the same words as before, or else in front of the
    // same ones. The nearest place wins when they're there twice, and the end when they're gone.
    static func caret(_ place: Int, from old: String, to new: String) -> Int {
        let (old, new) = (old as NSString, new as NSString)
        let place = min(max(place, 0), old.length)
        if place == 0 { return 0 }
        func nearest(_ words: String) -> NSRange? {
            var found: NSRange?
            var start = 0
            while start < new.length {
                let rest = NSRange(location: start, length: new.length - start)
                let range = new.range(of: words, options: .literal, range: rest)
                guard range.location != NSNotFound else { break }
                if found.map({ abs(range.location - place) < abs($0.location - place) }) ?? true {
                    found = range
                }
                start = range.location + 1
            }
            return found
        }
        for length in [place, 80, 40, 20] where length <= place {
            let before = NSRange(location: place - length, length: length)
            if let range = nearest(old.substring(with: before)) { return NSMaxRange(range) }
        }
        for length in [40, 20] where place + length <= old.length {
            let after = NSRange(location: place, length: length)
            if let range = nearest(old.substring(with: after)) { return range.location }
        }
        let length = min(place, 8)
        let before = NSRange(location: place - length, length: length)
        return nearest(old.substring(with: before)).map(NSMaxRange) ?? new.length
    }

    // Show a draft of the service. The caret goes to its end, or stays with the words it was at
    // while the user is in the text. The change isn't one of the user's, so it gives no undo, and
    // the undo of the earlier text goes.
    func show(_ text: NSAttributedString, font: NSFont) {
        isShowing = true
        defer { isShowing = false }
        breakUndoCoalescing()
        let isUsed = window?.firstResponder === self
        let place = isUsed
            ? Self.caret(selectedRange().location, from: string, to: text.string) : text.length
        textStorage?.setAttributedString(text)
        typingAttributes = [
            .font: font, .foregroundColor: Look.text.nsColor,
            .paragraphStyle: DraftEditor.spacing(font),
        ]
        setSelectedRange(NSRange(location: place, length: 0))
        shownFont = font
        setFrameSize(frame.size)
        undo.removeAllActions()
    }
}
