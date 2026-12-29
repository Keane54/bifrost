// Something that happened in a session, as Bifrost heard it.
package struct SessionEvent: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable, CaseIterable {
        case finished, failed, error, interrupted, question, approval
    }

    package var id: Int
    package var at: Int
    package var kind: Kind
    // The agent that ended, as it was then, or nil for the session itself.
    package var agent: SessionAgent?
    // The question, the call that waits for a yes, the error, or the start of the response.
    package var text: String?

    package init(
        id: Int, at: Int, kind: Kind, agent: SessionAgent? = nil, text: String? = nil
    ) {
        self.id = id
        self.at = at
        self.kind = kind
        self.agent = agent
        self.text = text
    }
}
