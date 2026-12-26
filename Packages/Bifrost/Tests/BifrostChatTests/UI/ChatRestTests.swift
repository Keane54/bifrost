import AppKit
import BifrostChatTestSupport
import BifrostFoundation
import BifrostLayout
import BifrostSessions
import BifrostTestSupport
import BifrostWindows
import Testing

@testable import BifrostChat

// The rest of a chat that's been hidden for half an hour (docs/behaviour/chat.md, "The attach"),
// and what holds it off. Each test uses the fake PTY and the manual clock of the fixture.
@Suite("chat rest", .serialized, .testTimeLimit, .tags(.window))
@MainActor
struct ChatRestTests {
    private let id = FakeSession.first

    // A chat that's attached and then hidden in a minimised frame.
    private func hidden(_ chat: ChatFixture) async throws -> (FrameID, ChatTerminal, FakeChild) {
        let frame = chat.open()
        try #require(await chat.waitForAttach())
        let terminal = try chat.terminal()
        chat.model.apply(.minimise(frame))
        return (frame, terminal, try #require(chat.fakeChild()))
    }

    // Move the clock to the time of the chat's timer, and wait until the timer has acted.
    private func pass(_ time: Duration, _ chat: ChatFixture) async throws {
        let timer = try #require(chat.chats.restTimer(id))
        chat.clock.advance(by: time)
        await timer.value
    }

    // A session input as the shell wires it, on a clock of its own, so the half hour of the chat
    // doesn't move a send along.
    private func withInput(_ chat: ChatFixture, _ clock: ManualClock) -> SessionInput {
        let input = SessionInput(
            ptys: chat.ptys, sizes: SessionSizeReader(inspector: chat.sizes),
            rows: { [weak chat] in chat?.rows ?? [] }, refresh: { true },
            makeTerminal: { HiddenTerminalModel(size: $0) }, clock: clock)
        chat.chats.attach(ptys: chat.ptys, input: input)
        return input
    }

    @Test func aChatRestsAfterHalfAnHourAndAttachesAgainWhenItShows() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let input = withInput(chat, ManualClock())
        var records: [LogRecord] = []
        chat.chats.log = LogWriter(record: { records.append($0) }, worked: { _ in })
        let (frame, terminal, child) = try await hidden(chat)
        let body = terminal.body
        #expect(terminal.send("fix the"))

        await chat.advance(by: .seconds(29 * 60))
        #expect(try chat.terminal() === terminal)
        #expect(terminal.state.attached)
        try await pass(.seconds(60), chat)
        #expect(chat.chats.terminal(id) == nil)
        expectEqual(child.signals, [.hangup])
        #expect(chat.ptys.list().isEmpty)
        #expect(chat.chats.attachedChats.sessions.isEmpty)
        #expect(records.isEmpty)
        // The text is still known as unsent, so a send can't go out on its end.
        #expect(input.hasUnsentText(id))

        // The next session lists attach nothing.
        chat.sync()
        await chat.advance(by: .seconds(60 * 60))
        chat.sync()
        #expect(chat.chats.terminal(id) == nil)
        expectEqual(chat.fakes.spawns.count, 1)

        chat.model.apply(.restore(frame))
        chat.sync()
        let again = try chat.terminal()
        #expect(again !== terminal)
        #expect(again.body === body)
        #expect(again.view.window === chat.window)
        await waitUntil { again.state.attached }
        expectEqual(chat.fakes.spawns.count, 2)
        await chat.close()
    }

    // Only the time since it was last shown counts.
    @Test func aChatThatShowedInBetweenStartsAgain() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let (frame, terminal, _) = try await hidden(chat)
        await chat.advance(by: .seconds(20 * 60))
        chat.model.apply(.restore(frame))
        #expect(chat.chats.restTimer(id) == nil)
        await chat.advance(by: .seconds(60 * 60))
        chat.model.apply(.minimise(frame))
        await chat.advance(by: .seconds(29 * 60))
        #expect(try chat.terminal() === terminal)
        #expect(terminal.state.attached)
        try await pass(.seconds(60), chat)
        #expect(chat.chats.terminal(id) == nil)
        await chat.close()
    }

    // A send that types through the attach of the chat ends as it would have, and what it wrote
    // gets its second to arrive. Then the chat rests at its next try.
    @Test func aSendHoldsOffTheRest() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let clock = ManualClock()
        let input = withInput(chat, clock)
        let (_, terminal, child) = try await hidden(chat)
        var refusal: InputRefusal?
        var ended = false
        Task {
            do throws(InputRefusal) { try await input.send(id, "hi") } catch { refusal = error }
            ended = true
        }
        await waitUntil { clock.nextDeadline != nil }
        try await pass(ChatTerminals.restAfter, chat)
        #expect(try chat.terminal() === terminal)
        #expect(!ended)

        await waitUntil {
            if !ended, let next = clock.nextDeadline {
                clock.advance(by: clock.now.duration(to: next))
            }
            return ended
        }
        #expect(refusal == nil)
        expectEqual(child.written.flatMap { $0 }, bytes("\u{1b}[200~hi\u{1b}[201~\r"))
        try await pass(ChatTerminals.restRetry, chat)
        #expect(terminal.state.attached)
        clock.advance(by: .seconds(1))
        try await pass(ChatTerminals.restRetry, chat)
        #expect(chat.chats.terminal(id) == nil)
        await chat.close()
    }

    @Test func takeControlHoldsOffTheRest() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let (_, terminal, _) = try await hidden(chat)
        chat.chats.startLoader(id)
        try await pass(ChatTerminals.restAfter, chat)
        #expect(try chat.terminal() === terminal)
        #expect(chat.chats.showsLoader(id))
        chat.chats.stopLoader(id)
        try await pass(ChatTerminals.restRetry, chat)
        #expect(chat.chats.terminal(id) == nil)
        await chat.close()
    }

    // A chat that ended keeps its line and its Reconnect button for as long as it's hidden.
    @Test func aChatThatEndedNeverRests() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let (_, terminal, child) = try await hidden(chat)
        child.emitExit(3)
        await waitUntil { terminal.state.ended }
        try await pass(ChatTerminals.restAfter, chat)
        try await pass(ChatTerminals.restRetry, chat)
        #expect(try chat.terminal() === terminal)
        #expect(chat.screen().contains("[process ended: code 3]"))
        #expect(!terminal.body.reconnect.isHidden)
        expectEqual(chat.fakes.spawns.count, 1)
        await chat.close()
    }

    // The agent view blocks the input of a chat whose row can't attach, until the row can.
    @Test func aBlockedChatDoesNotRest() async throws {
        let chat = try ChatFixture(fakePTY: true)
        let (_, terminal, child) = try await hidden(chat)
        chat.rows = [FakeSession.row(folder: chat.home, state: .parked)]
        chat.sync()
        child.emitData(
            "\u{1b}[2J\u{1b}[H0 awaiting input · 0 working · 6 completed\r\n\r\n"
                + "enter to return · space to reply · ? for shortcuts\r\n")
        await waitUntil { chat.screen().contains("enter to return") }
        await chat.advance(by: AgentView.quiet)
        #expect(terminal.state.blocked)
        try await pass(ChatTerminals.restAfter, chat)
        #expect(try chat.terminal() === terminal)
        #expect(terminal.state.blocked)
        await chat.close()
    }

    // The session of a resting chat still takes what Bifrost types, through a hidden attach.
    @Test func aRestingChatStillTakesASend() async throws {
        let chat = try ChatFixture(
            size: TerminalSize(cols: 97, rows: 41),
            rows: { [FakeSession.row(folder: $0, pid: 4_000_000)] }, fakePTY: true)
        let clock = ManualClock()
        let input = withInput(chat, clock)
        _ = try await hidden(chat)
        try await pass(ChatTerminals.restAfter, chat)
        #expect(chat.chats.terminal(id) == nil)
        var refusal: InputRefusal?
        var ended = false
        Task {
            do throws(InputRefusal) { try await input.send(id, "hi") } catch { refusal = error }
            ended = true
        }
        await waitUntil { chat.fakes.fakes.count == 2 }
        let child = try #require(chat.fakes.fakes.last)
        // Once the input has read the output it waits for 1.5 s of quiet. A clock that moves before
        // that would take the send to the end of its 15 s with no output at all.
        let quiet = clock.now.advanced(by: .milliseconds(1500))
        child.emitData("> ")
        await waitUntil { clock.nextDeadline == quiet }
        await waitUntil {
            if !ended, let next = clock.nextDeadline {
                clock.advance(by: clock.now.duration(to: next))
            }
            return ended
        }
        #expect(refusal == nil)
        expectEqual(child.written.flatMap { $0 }, bytes("\u{1b}[200~hi\u{1b}[201~\r"))
        #expect(chat.chats.terminal(id) == nil)
        await chat.close()
    }
}
