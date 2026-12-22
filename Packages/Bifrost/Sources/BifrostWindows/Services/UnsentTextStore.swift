import BifrostFoundation
import Foundation
import Observation

// What unsent-text.json holds: the text the user typed and hasn't sent.
struct UnsentText: Codable, Sendable, Equatable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case messages, newSession, starting
    }

    // The unsent message of each session, by its session ID.
    var messages: [String: String] = [:]
    // The first prompt in the New session dialog.
    var newSession = ""
    // The first prompt of the last start, until that start works.
    var starting = ""
    private var unknown = UnknownFields()
    // False when the file held something the store can't use, which the first save would lose.
    private(set) var understood: Bool

    init(understood: Bool = true) {
        self.understood = understood
    }

    // It reads what it can, as one odd value mustn't cost the user their other texts.
    init(from decoder: any Decoder) throws {
        let value: JSONValue
        do {
            value = try JSONValue(from: decoder)
        } catch {
            throw NoJSONForm()
        }
        self.init()
        guard case .object(let object) = value else {
            understood = false
            return
        }
        var odd = false
        func text(_ value: JSONValue?) -> String? {
            if case .string(let text) = value { return text }
            if value != nil { odd = true }
            return nil
        }
        var messages: [String: String] = [:]
        if case .object(let values) = object["messages"] {
            for (id, value) in values { messages[id] = text(value) }
        } else {
            odd = object["messages"] != nil
        }
        self.messages = messages
        newSession = text(object["newSession"]) ?? ""
        starting = text(object["starting"]) ?? ""
        unknown = UnknownFields(object, known: Set(CodingKeys.allCases.map(\.rawValue)))
        understood = !odd
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messages, forKey: .messages)
        if !newSession.isEmpty { try container.encode(newSession, forKey: .newSession) }
        if !starting.isEmpty { try container.encode(starting, forKey: .starting) }
        try unknown.encode(to: encoder)
    }
}

// The store of unsent-text.json (docs/behaviour/stores.md): the draft of each send box and the
// first prompt of New session, so a quit or a crash doesn't lose them. It saves within saveDelay
// of a change, and at once when a text was sent, so a sent message doesn't come back as a draft.
//
// A session that goes from the list some other way than a Delete in Bifrost keeps its text here,
// as nobody asked for that text to go, and it's there again if the session comes back.
@MainActor
@Observable
public final class UnsentTextStore {
    static let saveDelay = Duration.milliseconds(500)

    private var text: UnsentText
    // Why texts of an earlier run are missing, for the error line, or nil.
    @ObservationIgnored package private(set) var problem: String?
    // Why the text typed now may not be there after a restart: the last save failed. nil once one
    // works, or once the user closed it.
    package private(set) var saveProblem: String?
    @ObservationIgnored private var saveFails = false
    // nil after a read error, as the file can still hold the texts, and for a store with no file.
    @ObservationIgnored private var queue: SaveQueue<UnsentText>?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private let timer: TimerSlot
    // True while the start that has the starting prompt runs.
    @ObservationIgnored private var startRuns = false

    // A store with no file, which keeps the texts until the app quits.
    package init() {
        text = UnsentText()
        problem = nil
        timer = TimerSlot(clock: ContinuousClock())
    }

    private init(
        _ opened: FileSaver.Opened<UnsentText>, problem: String?, clock: any Clock<Duration>
    ) {
        text = opened.value
        self.problem = problem
        timer = TimerSlot(clock: clock)
        queue = opened.saver.map {
            SaveQueue($0, retries: clock) { [weak self] _, saved in self?.saveEnded(saved) }
        }
    }

    // Open unsent-text.json off the main actor (FileSaver). A file with anything the store can't
    // use is copied to <file>.unreadable straight away, and a file it can't read stays as it is,
    // with no saves over it. Both give the problem. A test gives its own log, and the steps of
    // the safe write to make one fail.
    package static func open(
        file: URL, clock: any Clock<Duration>, log: any StoreLog = SystemStoreLog(),
        steps: WriteSteps = .system
    ) async -> UnsentTextStore {
        let path = file.path(percentEncoded: false)
        let copy = "\(path).unreadable"
        // The fallback stands for a file that doesn't parse, and also for one that isn't there,
        // where nothing is missing.
        let isThere = FileManager.default.fileExists(atPath: path)
        let opened = await FileSaver.open(
            file, default: UnsentText(understood: !isThere), what: "the unsent text",
            backup: { $0.understood ? nil : copy }, steps: steps, log: log)
        let shown = { (path: String) in (path as NSString).abbreviatingWithTildeInPath }
        var problem: String?
        if opened.saver == nil {
            problem =
                "Bifrost couldn't open the text you hadn't sent, so what you type now won't be "
                + "there after a restart. The file is still at \(shown(path))."
        } else if !opened.value.understood {
            problem =
                "Bifrost couldn't read some of the text you hadn't sent. It's kept at "
                + "\(shown(copy))."
        }
        let store = UnsentTextStore(opened, problem: problem, clock: clock)
        if opened.saver != nil, !opened.value.understood {
            store.saveSoon(now: true)
            await store.queue?.task?.value
            // With no copy, as on a full disk, the text is still where it was.
            if store.saveFails {
                store.problem =
                    "Bifrost couldn't read some of the text you hadn't sent. It's still at "
                    + "\(shown(path))."
            }
        }
        return store
    }

    // MARK: - The messages

    // The unsent message of the session: an empty text when it has none.
    package func message(_ sessionId: String) -> String {
        text.messages[sessionId] ?? ""
    }

    package func setMessage(_ sessionId: String, _ message: String) {
        change { $0.messages[sessionId] = message.isEmpty ? nil : message }
    }

    // The message was sent, or its session was deleted.
    package func removeMessage(_ sessionId: String) {
        change(now: true) { $0.messages[sessionId] = nil }
    }

    // MARK: - The prompt of New session

    // The prompt for a New session dialog that opens. The prompt of a start that failed, or that
    // a quit cut short, comes back with it, above anything typed since.
    package func promptToShow() -> String {
        if !startRuns, !text.starting.isEmpty {
            change {
                $0.newSession = [$0.starting, $0.newSession].filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                $0.starting = ""
            }
        }
        return text.newSession
    }

    package func setPrompt(_ prompt: String) {
        change { $0.newSession = prompt }
    }

    // A start was accepted, and only one runs at a time. The prompt leaves the dialog, but it
    // stays on disk until the start works. One that failed while this dialog was open waits for
    // the next one.
    package func startAccepted(_ prompt: String) {
        startRuns = true
        change {
            $0.newSession = $0.starting
            $0.starting = prompt
        }
    }

    package func startEnded(worked: Bool) {
        startRuns = false
        if worked { change(now: true) { $0.starting = "" } }
    }

    // MARK: - The saves

    // Save what changed since the last save, at a window close and at a quit, and try a save that
    // failed again. The call waits for the write.
    public func saveNow() async {
        guard dirty else {
            await queue?.retryNow()
            return
        }
        save()
        await queue?.task?.value
    }

    // The user closed the line with saveProblem. It shows again only for a failure after a save
    // that worked.
    package func hideSaveProblem() {
        saveProblem = nil
    }

    private func saveEnded(_ saved: Bool) {
        if saved {
            saveProblem = nil
        } else if !saveFails {
            saveProblem =
                "Bifrost couldn't save the text you haven't sent. It keeps trying, but until that "
                + "works a restart would lose it."
        }
        saveFails = !saved
    }

    private func change(now: Bool = false, _ make: (inout UnsentText) -> Void) {
        var next = text
        make(&next)
        guard next != text else { return }
        text = next
        saveSoon(now: now)
    }

    // The timer keeps its time while the user types on, so a long message isn't one long wait
    // for a pause.
    private func saveSoon(now: Bool) {
        dirty = true
        if now { return save() }
        guard queue != nil, !timer.isRunning else { return }
        timer.start(after: Self.saveDelay) { [weak self] in self?.save() }
    }

    private func save() {
        timer.stop()
        guard let queue, dirty else { return }
        dirty = false
        queue.save(text)
    }
}
