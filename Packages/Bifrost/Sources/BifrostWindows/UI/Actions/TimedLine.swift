// A line of text that goes by itself, such as the notice line of the action runner
// (docs/behaviour/actions.md, "Notices and errors"). A text shows for its time, or until a hide
// when it is untilHidden. A new text replaces the last one and gets the full time, and the last
// text that is untilHidden is back after it.
import BifrostFoundation
import Observation

@MainActor
@Observable
package final class TimedLine {
    // The text that shows, or nil.
    package private(set) var text: String?
    // The ID of the text that shows. The owner gives each show an ID, and a hide acts only on the
    // text of its ID.
    @ObservationIgnored private var shownId: Int?
    // The texts that stay until their hide, the newest last.
    @ObservationIgnored private var lasting: [(id: Int, text: String)] = []
    @ObservationIgnored private let time: Duration
    @ObservationIgnored private let timer: TimerSlot

    package init(time: Duration, clock: any Clock<Duration>) {
        self.time = time
        timer = TimerSlot(clock: clock)
    }

    #if DEBUG
    // The task of the timer that removes the text, or nil. A test waits for it.
    package var timerTask: Task<Void, Never>? { timer.task }
    #endif

    // Show the text with the ID. A text that is not untilHidden goes after the time of the line.
    package func show(_ text: String, id: Int, untilHidden: Bool) {
        timer.stop()
        shownId = id
        self.text = text
        lasting.removeAll { $0.id == id }
        guard !untilHidden else { return lasting.append((id, text)) }
        timer.start(after: time) { [weak self] in self?.hide(id) }
    }

    // The text of the ID goes. Another text that shows stays.
    package func hide(_ id: Int) {
        lasting.removeAll { $0.id == id }
        guard shownId == id else { return }
        timer.stop()
        shownId = lasting.last?.id
        text = lasting.last?.text
    }

    // Remove the text that shows now.
    package func clear() {
        if let shownId { hide(shownId) }
    }
}
