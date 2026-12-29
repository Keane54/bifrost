// The send box of Selected Item (docs/behaviour/actions.md, "The send box"): an AppKit text
// view in a scroll view, with the send box mark, so the keys of the window know the zone.
// SendBoxModel has the drafts and the sends, and MessageView draws the edge and the button.
//
// - The box shows the draft of the selected session of now. It follows the selection and the
//   model with Observations while it is in a window.
// - It's one line high and grows with the text, up to seven lines, and then it scrolls.
// - Enter sends, also with Option or Ctrl (KeyEvent.isSendKey: not during a composition), and
//   Shift+Enter adds a line. The rule also sends Cmd+Enter, but with the default keys the key
//   filter of the window takes Cmd+Enter first (Open). Tab and Shift+Tab move the focus, as in a
//   text area.
// - The box is off while Send message is off, and read-only while a send of its session runs.
// - A change of the session, or a box that goes off, takes the focus from the field at once. The
//   box itself gets it, not the window, where the rest of what's being typed would be commands.
//   When the box goes because its session has ended, the window keeps the keyboard out of the way
//   for the same reason (BifrostWindow.rest).
//   Before each change of the text and each key, the box reads the selection of now, so a key
//   never types into the draft of another session (for example after Take control selected it),
//   also before the next turn of Observations.
// - Send message and Run slash command focus the box at once (takeFocus(for:slash:)), when the
//   box shows the session. Run slash command first puts "/" in an empty draft.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions

// How high the box is and whether it has the keyboard, for what's drawn round it.
@MainActor
@Observable
package final class SendBoxLook {
    package fileprivate(set) var height = 0.0
    package fileprivate(set) var hasKeys = false
    // Somebody went to the field, or typed there since the last send. It stays on while the box
    // holds the keyboard because sending went off.
    package fileprivate(set) var isWriting = false
}

@MainActor
package final class SendBoxView: NSView {
    // One line, seven of them, and the space round the text, in layout units.
    package static let line = 18.0
    package static let most = 7 * line + 2
    package static let insetX = 9.0
    package static let insetY = 7.0

    // What the box shows.
    private struct Shown: Equatable {
        var sessionId: String?
        var draft: String
        var placeholder: String
        var enabled: Bool
        var sending: Bool
    }

    package let model: SendBoxModel
    package let look = SendBoxLook()
    package let scroll = NSScrollView()
    package let field = SendTextView()
    // The session that the box shows, or nil.
    package private(set) var sessionId: String?
    // The session of the selection now.
    private let selected: () -> String?
    private var following: Task<Void, Never>?
    package private(set) var metrics = CanvasMetrics(interfaceScale: 100)

    // selected gives the session ID of the selected row of now, or nil.
    package init(model: SendBoxModel, selected: @escaping () -> String?) {
        self.model = model
        self.selected = selected
        super.init(frame: .zero)
        identifier = FocusMark.sendBox
        field.owner = self
        field.setAccessibilityLabel("Message")
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.isContinuousSpellCheckingEnabled = false
        field.isGrammarCheckingEnabled = false
        field.isAutomaticSpellingCorrectionEnabled = false
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticLinkDetectionEnabled = false
        field.isAutomaticDataDetectionEnabled = false
        field.smartInsertDeleteEnabled = false
        field.usesFindBar = false
        field.textColor = SoftLook.strong.nsColor
        field.insertionPointColor = SoftLook.strong.nsColor
        field.drawsBackground = false
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.lineFragmentPadding = 0
        field.delegate = field
        scroll.documentView = field
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        addSubview(scroll)
        setMetrics(metrics)
        apply(current())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    isolated deinit {
        following?.cancel()
    }

    override package var isFlipped: Bool { true }

    package func setMetrics(_ metrics: CanvasMetrics) {
        self.metrics = metrics
        let lines = NSMutableParagraphStyle()
        let line = metrics.points(Self.line)
        (lines.minimumLineHeight, lines.maximumLineHeight) = (line, line)
        field.defaultParagraphStyle = lines
        field.typingAttributes[.paragraphStyle] = lines
        field.font = Fonts.look(.name, metrics: metrics)
        let whole = NSRange(location: 0, length: field.string.utf16.count)
        field.textStorage?.addAttribute(.paragraphStyle, value: lines, range: whole)
        field.textContainerInset = NSSize(
            width: metrics.points(Self.insetX), height: metrics.points(Self.insetY))
        needsLayout = true
        measure()
    }

    // The height that the draft needs. What's past the first 4,000 characters is out of sight
    // whatever the width is, so a long paste costs nothing.
    private func measure() {
        let line = metrics.points(Self.line)
        let width = bounds.width - 2 * metrics.points(Self.insetX)
        var height = line
        if width > 0, !field.string.isEmpty {
            // An empty last line counts as well.
            let text = String(field.string.prefix(4000)) + " "
            let room = NSSize(width: width, height: .greatestFiniteMagnitude)
            height = (text as NSString).boundingRect(
                with: room, options: .usesLineFragmentOrigin,
                attributes: field.typingAttributes
            ).height
        }
        let whole = max(height, line) + 2 * metrics.points(Self.insetY)
        let next = min(whole, metrics.points(Self.most)).rounded(.up)
        if look.height != next { look.height = next }
    }

    // True while the field has the key focus.
    package var hasFocus: Bool { window?.firstResponder === field }

    // The box holds the focus for a field that had to let go of it. Its mark keeps the plain keys
    // from acting, and Esc gives the focus to the window. Tab never stops here.
    override package var acceptsFirstResponder: Bool { true }
    override package var canBecomeKeyView: Bool { false }

    override package func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        look.isWriting = false
        return true
    }

    override package func viewWillMove(toWindow new: NSWindow?) {
        super.viewWillMove(toWindow: new)
        guard new == nil, let window = window as? BifrostWindow else { return }
        let isHolding = window.firstResponder === self
        if isHolding || (hasFocus && selected() != sessionId) { window.rest() }
    }

    // MARK: - The follow

    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        following?.cancel()
        following = nil
        guard window != nil else { return }
        let changes = Observations { [weak self] in self?.current() }
        following = Task { [weak self] in
            for await state in changes {
                guard let self, let state else { return }
                apply(state)
            }
        }
    }

    // The state of now: the selection and the model.
    private func current() -> Shown {
        let id = selected()
        guard let id else {
            return Shown(
                sessionId: nil, draft: "", placeholder: "", enabled: false, sending: false)
        }
        return Shown(
            sessionId: id, draft: model.draft(id), placeholder: model.placeholder(id),
            enabled: model.state(id).enabled, sending: model.isSending(id))
    }

    private func apply(_ state: Shown) {
        if state.sessionId != sessionId {
            // The focus goes at once, so the next key does not type into the new draft. The
            // field shows the new draft, and an undo cannot bring back the old one.
            if hasFocus { window?.makeFirstResponder(self) }
            sessionId = state.sessionId
            field.show(state.draft)
        } else if field.string != state.draft {
            field.show(state.draft)
        }
        if !state.enabled && hasFocus {
            let isWriting = look.isWriting
            window?.makeFirstResponder(self)
            look.isWriting = isWriting
        }
        field.isEnabled = state.enabled
        field.isEditable = state.enabled && !state.sending
        field.isSelectable = state.enabled
        field.textColor = (state.enabled ? SoftLook.strong : SoftLook.second).nsColor
        field.placeholder = state.placeholder
        field.setAccessibilityPlaceholderValue(state.placeholder)
        field.needsDisplay = true
        measure()
    }

    // MARK: - The focus

    // Send message or Run slash command of the session: the box takes the focus, with the caret
    // at the end of the draft. The box first shows the selection of now, so it takes the focus
    // only when it shows the session. A box in no window, and a box that is off, take no focus.
    // A Bifrost menu that started the action closed before the action, so the focus stays.
    package func takeFocus(for id: String, slash: Bool) {
        apply(current())
        guard sessionId == id, let window, model.prepareFocus(for: id, slash: slash) else {
            return
        }
        // The "/" of Run slash command shows at once.
        let draft = model.draft(id)
        if field.string != draft { field.show(draft) }
        window.makeFirstResponder(field)
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        // In a low panel the box can be below the visible part: the panel scrolls to it.
        scrollToVisible(bounds)
    }

    // MARK: - The inputs of the field

    // The field asks before each change of its text and each key. When the selection of now is
    // another session, the box shows that session at once, and the change or the key does not
    // go through.
    func sessionStays() -> Bool {
        let state = current()
        guard state.sessionId == sessionId else {
            apply(state)
            return false
        }
        return true
    }

    // True while a send of the shown session runs: the text cannot change, also before the
    // follow made the field read-only.
    var isSending: Bool {
        sessionId.map(model.isSending) ?? false
    }

    // The text of the field changed.
    func textChanged() {
        guard let sessionId else { return }
        model.setDraft(sessionId, field.string)
        if hasFocus, !look.isWriting { look.isWriting = true }
        measure()
    }

    // The send key, and the button, which says what session it was drawn for.
    func send(for id: String? = nil) {
        guard sessionStays(), let sessionId, id ?? sessionId == sessionId else { return }
        model.startSubmit(sessionId)
        if model.isSending(sessionId) { look.isWriting = false }
    }

    func focusChanged(_ hasKeys: Bool) {
        look.hasKeys = hasKeys
        look.isWriting = hasKeys
    }

    // The field fills the box at least, so a click anywhere in the box puts the caret in it.
    override package func layout() {
        super.layout()
        scroll.frame = bounds
        let size = scroll.contentSize
        field.minSize = NSSize(width: 0, height: size.height)
        field.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if field.frame.width != size.width || field.frame.height < size.height {
            let height = max(field.frame.height, size.height)
            field.setFrameSize(NSSize(width: size.width, height: height))
        }
        measure()
    }
}

// The field of the send box. It draws the placeholder while it is empty. It has its own undo
// manager, and a text that the box puts in clears it, so an undo never brings back the text of
// another session.
@MainActor
package final class SendTextView: NSTextView, NSTextViewDelegate {
    weak var owner: SendBoxView?
    // What shows while the field is empty.
    var placeholder = ""
    // False while Send message is off: the field then takes no focus.
    var isEnabled = true
    private let undo = UndoManager()

    // Show a text of the box (a draft of another session, a cleared draft or the "/" of Run
    // slash command), with the caret at its end. The change is not a change of the user. The
    // typing that the undo manager groups ends first, so no group stays open after the clear. A
    // new text also ends that group, so the break is a guard: no test can see it.
    func show(_ text: String) {
        breakUndoCoalescing()
        string = text
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        undo.removeAllActions()
        needsDisplay = true
    }

    package func undoManager(for view: NSTextView) -> UndoManager? { undo }

    override package var acceptsFirstResponder: Bool { isEnabled && super.acceptsFirstResponder }

    override package func becomeFirstResponder() -> Bool {
        guard isEnabled, super.becomeFirstResponder() else { return false }
        owner?.focusChanged(true)
        return true
    }

    override package func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        owner?.focusChanged(false)
        return true
    }

    override package func keyDown(with event: NSEvent) {
        guard owner?.sessionStays() ?? true else { return }
        let key = KeyEvent(event, isComposing: hasMarkedText())
        if let key, key.isSendKey {
            owner?.send()
            return
        }
        if let key, key.key == .named(.enter), key.modifiers == .shift, !key.isComposing {
            insertNewlineIgnoringFieldEditor(nil)
            return
        }
        super.keyDown(with: event)
    }

    // Tab and Shift+Tab move the focus, as in a text area.
    override package func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(self)
    }

    override package func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(self)
    }

    // Esc does not open the completions of the text view.
    override package func complete(_ sender: Any?) {}

    override package func shouldChangeText(
        in affectedCharRange: NSRange, replacementString: String?
    ) -> Bool {
        guard owner?.sessionStays() ?? true, !(owner?.isSending ?? false) else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    package func textDidChange(_ notification: Notification) {
        owner?.textChanged()
        needsDisplay = true
    }

    override package func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        var attributes = typingAttributes
        attributes[.foregroundColor] = (isEnabled ? SoftLook.faint : SoftLook.second).nsColor
        let room = NSRect(
            origin: textContainerOrigin,
            size: NSSize(width: bounds.width - 2 * textContainerOrigin.x, height: bounds.height))
        (placeholder as NSString).draw(
            with: room, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: attributes, context: nil)
    }
}
