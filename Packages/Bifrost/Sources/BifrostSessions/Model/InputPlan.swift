// The text that Bifrost types into a session, and the checks on it. The behaviour list is in
// docs/behaviour/input.md. The session input (SessionInput) runs the plan, for the send box as
// for every other send.
//
// The length limits count Characters, and white space is Character.isWhitespace (TextRules.swift).
// The clean-up and the slash rule read Unicode scalars: Claude reads the first "/" and each line
// break as they are.
import BifrostFoundation

// Wait the delay, then write data.
package struct InputStep: Sendable, Equatable {
    package var delay: Duration
    package var data: String

    package init(delay: Duration = .zero, data: String) {
        self.delay = delay
        self.data = data
    }
}

// How a slash command goes to the session. A hands-on check found that a paste works.
package enum SlashForm: Sendable, Equatable {
    case paste, typed
}

// The reason why Bifrost does not type a text, or does not rename a session. message is the text
// that the user sees.
public enum InputRefusal: Error, Sendable, Equatable {
    // The text: no text, too long, a slash command with a line break.
    case empty, tooLong, slashLines
    // The rename: no name, or a name that is too long.
    case noName, nameTooLong
    // A red box of a prompt blocks the send.
    case prompt
    // The prompt of the session holds text that nobody sent, and a send would go on its end.
    case unsent
    // The session: not an owned session that runs, or no process ID yet.
    case notOwned, noPid
    // The attach of the job.
    case noSize, notReady, endedBeforeReady, agentView, chatGone, attachGone, oldAttach
    // There was no new session list, so a prompt could be open.
    case unchecked
    // The text is in the prompt of the session, but its CR didn't go.
    case halfSent
    // All of it went, and nothing says that the session has it.
    case unconfirmed
    // An Interrupt cancelled the send before its first write.
    case cancelled

    public var message: String {
        switch self {
        case .empty: "Type a message first."
        case .tooLong: "The text is too long. The maximum is 20,000 characters."
        case .slashLines: "A slash command has one line."
        case .noName: "Type a name first."
        case .nameTooLong: "The name is too long. The maximum is 64 characters."
        case .prompt: "Answer the prompt in the chat window first."
        case .unsent: "There's unsent text in the chat. Send or clear it first."
        case .notOwned: "Bifrost can only type into a session that it started and that is running."
        case .noPid: "The session is still starting. Try again in a moment."
        case .noSize:
            "Bifrost cannot read the session size. Open the chat window and send from there."
        case .notReady: "The session did not get ready in 15 seconds. Bifrost sent nothing."
        case .endedBeforeReady:
            "The connection to the session ended before it was ready. Bifrost sent nothing."
        case .agentView:
            "The chat shows the agent view. Press Reconnect there, then send again."
        case .chatGone: "The chat window closed during the send."
        case .attachGone: "The connection to the session ended during the send."
        case .oldAttach:
            "The chat window shows an old connection to the session. Close the window and open "
                + "it again."
        case .halfSent:
            "Your text is typed in the chat but wasn't sent. Send or clear it there first, or it "
                + "goes twice."
        case .unchecked: "Couldn't check the session, so nothing was sent. Try again."
        case .unconfirmed:
            "The message may not have been sent. Check the chat before sending it again."
        case .cancelled: "Interrupt stopped the send before it went."
        }
    }
}

// The steps that send a text, or the reason why the text cannot go.
package enum InputPlan: Sendable, Equatable {
    case ready(slash: Bool, steps: [InputStep])
    case refused(InputRefusal)

    package static let pasteStart = "\u{1b}[200~"
    package static let pasteEnd = "\u{1b}[201~"
    package static let cr = "\r"
    package static let esc = "\u{1b}"

    // The gap between the text and the CR. A hands-on check found that 300 ms works for a paste.
    package static let pasteCRDelay = Duration.milliseconds(300)
    package static let typedCRDelay = Duration.milliseconds(500)
    package static let maxText = 20_000
    package static let maxRename = 64

    package static let slashForm = SlashForm.paste

    // Interrupt sends one Esc. Two Esc open the rewind menu.
    package static let interruptSteps = [InputStep(data: esc)]

    // Make the steps that send the text. Each plan writes the text first, then CR. No plan has
    // only a CR, so Bifrost never sends CR to an empty prompt. The length limit applies to the
    // text as the user typed it, before the clean-up. So the send box can count the Characters
    // itself, and a large text costs no clean-up time.
    package static func plan(_ text: String, form: SlashForm = slashForm) -> InputPlan {
        guard text.count <= maxText else { return .refused(.tooLong) }
        let t = withoutControlCharacters(text).trimmed()
        guard let first = t.unicodeScalars.first else { return .refused(.empty) }
        let slash = first == "/"
        if slash && t.unicodeScalars.contains("\n") { return .refused(.slashLines) }
        if slash && form == .typed {
            return .ready(
                slash: slash, steps: [InputStep(data: t), InputStep(delay: typedCRDelay, data: cr)])
        }
        // A terminal changes each line break in a paste to CR. This plan does the same. After the
        // clean-up, each line break is one LF.
        let body = t.replacing("\n", with: "\r")
        return .ready(
            slash: slash,
            steps: [
                InputStep(data: pasteStart + body + pasteEnd),
                InputStep(delay: pasteCRDelay, data: cr),
            ])
    }

    // Text for the prompt that the user finishes and sends. It has no CR, and it's one line, so it
    // can't send anything by itself.
    package static func quote(_ text: String) -> InputStep {
        let line = withoutControlCharacters(text).replacing("\n", with: " ")
        return InputStep(data: pasteStart + line + pasteEnd)
    }

    // The slash command that renames a session (the Rename action). Each run of white space
    // becomes one space. The 64 Character limit applies to the name after the clean-up. A name
    // that is longer than maxText gets no clean-up.
    package static func rename(_ name: String) -> Result<String, InputRefusal> {
        guard name.count <= maxText else { return .failure(.nameTooLong) }
        var collapsed = ""
        for character in withoutControlCharacters(name) {
            if !character.isWhitespace {
                collapsed.append(character)
            } else if collapsed.last != " " {
                collapsed.append(" ")
            }
        }
        let n = collapsed.trimmed()
        guard !n.isEmpty else { return .failure(.noName) }
        guard n.count <= maxRename else { return .failure(.nameTooLong) }
        return .success("/rename \(n)")
    }
}
