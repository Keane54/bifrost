// Your draft: everything you've typed for GitHub on one PR and haven't sent, in that PR's file
// (SavedReview; docs/behaviour/reviews.md, "Your draft"). It's the one home for such a text, so a
// box that closes, a quit or a crash has nothing of its own to lose.
// - The text of a box that's still open is in here too, as not finished. It's never sent and never
//   lost.
// - A comment is anchored to the lines it's about, on the commits they were read at, with their
//   text. Neither a push nor another target moves it by itself: you move the whole draft, and a
//   comment whose lines have changed stays where it was until you've looked at it.
// - A draft keeps what this Bifrost doesn't know, in each comment, reply and tick too, and one that
//   doesn't read stays as it is beside the others.
import BifrostFoundation
import Foundation

// A comment on lines of the diff.
package struct DraftNote: Sendable, Equatable, Identifiable {
    package let id: UUID
    package var anchor: Anchor
    package var text: String
    // False while its box is still open.
    package var finished: Bool
    // The finding it was made from (SavedFinding.id), or nil.
    package var finding: String?
    private var unknown = UnknownFields()

    package init(
        id: UUID = UUID(), anchor: Anchor, text: String, finished: Bool, finding: String? = nil
    ) {
        self.id = id
        self.anchor = anchor
        self.text = text
        self.finished = finished
        self.finding = finding
    }

    fileprivate var isNothing: Bool { text.trimmed().isEmpty && unknown.values.isEmpty }
}

// A change Bifrost has ready that you want to push. You put it in from its own page, so commit is
// the one you've seen. The ID is its owner's (HeldChange.owner), as every rebuild gives it another
// commit.
package struct DraftFix: Sendable, Equatable, Identifiable {
    package let id: NodeID
    package let commit: CommitID
    private var unknown = UnknownFields()

    package init(id: NodeID, commit: CommitID) {
        self.id = id
        self.commit = commit
    }
}

// An answer in a conversation.
package struct DraftReply: Sendable, Equatable, Identifiable {
    package let id: UUID
    package let conversation: NodeID
    // The time of what was newest there on the screen when you wrote it: the last changedAt of its
    // comments. A later one is a new comment, or one that was edited since.
    package var lastSeen: Date
    package var text: String
    package var finished: Bool
    // The fix it's about (DraftFix.id), or nil. It can't go without that one.
    package var fix: NodeID?
    private var unknown = UnknownFields()

    package init(
        id: UUID = UUID(), conversation: NodeID, lastSeen: Date, text: String, finished: Bool,
        fix: NodeID? = nil
    ) {
        self.id = id
        self.conversation = conversation
        self.lastSeen = lastSeen
        self.text = text
        self.finished = finished
        self.fix = fix
    }

    fileprivate var isNothing: Bool { text.trimmed().isEmpty && unknown.values.isEmpty }
}

// A conversation you ticked to resolve.
package struct ResolveTick: Sendable, Equatable {
    package let conversation: NodeID
    // As in DraftReply, for when you ticked it.
    package let lastSeen: Date
    // The fix it came with (DraftFix.id), or nil for one you ticked yourself. It goes with that
    // one, since nothing would be fixed.
    package var fix: NodeID?
    private var unknown = UnknownFields()

    package init(conversation: NodeID, lastSeen: Date, fix: NodeID? = nil) {
        self.conversation = conversation
        self.lastSeen = lastSeen
        self.fix = fix
    }
}

package struct ReviewDraft: Sendable, Equatable {
    package var comments: [DraftNote] = []
    package var replies: [DraftReply] = []
    package var summary = ""
    // The conversations you ticked to resolve. It's a list of its own, so a tick never touches
    // anything you wrote there.
    package var resolves: [ResolveTick] = []
    // The fixes to push, in the order you put them in.
    package var fixes: [DraftFix] = []
    // What this Bifrost can't read of the comments, the replies, the ticks and the fixes, as it's
    // in the file.
    private var unread: [String: [JSONValue]] = [:]
    private var unknown = UnknownFields()

    package init() {}

    // True when nobody would miss it. An empty box is nothing, but a tick is something you did.
    package var isSpent: Bool {
        comments.allSatisfy(\.isNothing) && replies.allSatisfy(\.isNothing)
            && summary.trimmed().isEmpty && resolves.isEmpty && fixes.isEmpty && unread.isEmpty
            && unknown.values.isEmpty
    }

    // True when it has something only a later Bifrost can read, so what this one shows isn't all of
    // it.
    package var hasUnread: Bool { !unread.isEmpty || !unknown.values.isEmpty }

    // MARK: - The fixes

    // Put the fix in as you've just seen it. One that's in already takes the commit you see now.
    package mutating func include(_ fix: DraftFix) {
        if let index = fixes.firstIndex(where: { $0.id == fix.id }) {
            fixes[index] = fix
        } else {
            fixes.append(fix)
        }
    }

    package mutating func leaveOut(_ fix: NodeID) { fixes.removeAll { $0.id == fix } }

    // A fix goes without having been pushed: you took it out, or it isn't needed any more. What
    // you say about it isn't true then, so its replies wait until you've looked at them. They still
    // know the fix, for when it comes back. A tick that came with it goes.
    package mutating func takeOut(_ fix: NodeID) {
        leaveOut(fix)
        resolves.removeAll { $0.fix == fix }
        for index in replies.indices where replies[index].fix == fix {
            replies[index].finished = false
        }
    }

    // The replies about a fix that isn't in the draft any more.
    package var repliesWithoutFix: [DraftReply] { replies.filter(lacksFix) }

    package func lacksFix(_ reply: DraftReply) -> Bool {
        reply.fix.map { fix in !fixes.contains { $0.id == fix } } ?? false
    }

    // MARK: - After a push

    // Where one comment goes: the anchor it had when somebody looked, and the one on the new head.
    package struct Move: Sendable, Equatable {
        let id: UUID
        let from: Anchor
        let to: Anchor
    }

    // The comments whose lines aren't surely the ones on the screen: after a push all of them,
    // after a change of the merge base the ones on old lines, and after Move draft the ones that
    // are still to be placed by hand. base: the merge base the diff starts from.
    package func notPlaced(on head: CommitID, base: CommitID) -> [DraftNote] {
        comments.filter { !$0.anchor.isPlaced(on: head, base: base) }
    }

    // Look up where each of those comments goes. find gives the anchor there, or nil when the lines
    // have changed (CloneReader.move). An error gives no moves at all.
    package func moves(
        to head: CommitID, base: CommitID, _ find: (Anchor) async throws -> Anchor?
    ) async throws -> [Move] {
        var moves: [Move] = []
        for note in notPlaced(on: head, base: base) {
            guard let to = try await find(note.anchor) else { continue }
            moves.append(Move(id: note.id, from: note.anchor, to: to))
        }
        return moves
    }

    // Move the comments, and nothing else, so what you typed while the look-up ran stays. A comment
    // on the wrong line is public, so a place only counts when it holds the very same lines on the
    // same side, and a comment you placed yourself meanwhile stays there.
    package mutating func move(_ moves: [Move], to head: CommitID, base: CommitID) {
        for move in moves {
            guard let index = comments.firstIndex(where: { $0.id == move.id }),
                comments[index].anchor == move.from, move.to.isPlaced(on: head, base: base),
                move.to.text == move.from.text, move.to.place.side == move.from.place.side,
                move.to.place.count == move.from.place.count
            else { continue }
            comments[index].anchor = move.to
        }
    }

    // MARK: - To read

    // Everything in it as texts to copy, each comment with its place above it, for a PR that has no
    // window to show it in.
    package var texts: [String] {
        let written =
            [summary] + comments.filter { !$0.text.trimmed().isEmpty }.map(\.placed)
            + replies.map(\.text)
        var texts = written.filter { !$0.trimmed().isEmpty }
        switch resolves.count {
        case 0: break
        case 1: texts.append("1 conversation to resolve")
        case let count: texts.append("\(count) conversations to resolve")
        }
        switch fixes.count {
        case 0: break
        case 1: texts.append("1 fix to push")
        case let count: texts.append("\(count) fixes to push")
        }
        if hasUnread { texts.append("Something only a newer Bifrost can read") }
        return texts
    }

    // You deleted all that. What this Bifrost can't read stays, as you haven't seen it.
    package mutating func delete() {
        (comments, replies, summary, resolves, fixes) = ([], [], "", [], [])
    }
}

extension DraftNote {
    fileprivate var placed: String { "\(anchor.place.path) line \(anchor.place.line)\n\(text)" }
}

extension Anchor {
    // Only old lines are lines of the merge base. A new line is one of the head, whatever that's
    // compared with.
    package func isPlaced(on head: CommitID, base: CommitID) -> Bool {
        commit == head && (place.side == .right || self.base == base)
    }
}

extension FindingPlace {
    // How many lines it has.
    fileprivate var count: Int { line - (startLine ?? line) + 1 }
}

// MARK: - The JSON

// Your comments and your private notes keep their lines in the same fields.
extension Anchor {
    // The place and its lines have the names they have in a finding.
    static let names: Set = ["commit", "base", "path", "line", "side", "startLine", "lines"]

    init?(_ fields: [String: JSONValue]) {
        guard let commit = fields["commit"]?.commitID, let base = fields["base"]?.commitID,
            let path = fields["path"]?.string,
            let line = fields["line"]?.wholeNumber, line >= 1,
            let side = fields["side"]?.string.flatMap(DiffSide.init(rawValue:)),
            let lines = fields["lines"]?.string
        else { return nil }
        let start = fields["startLine"]
        if let start { guard let first = start.wholeNumber, first >= 1 else { return nil } }
        self.init(
            commit: commit, base: base,
            place: FindingPlace(path: path, line: line, side: side, startLine: start?.wholeNumber),
            text: lines)
    }

    var fields: [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "commit": .string(commit.hex), "base": .string(base.hex), "path": .string(place.path),
            "line": .int(place.line), "side": .string(place.side.rawValue), "lines": .string(text),
        ]
        if let start = place.startLine { fields["startLine"] = .int(start) }
        return fields
    }
}

extension DraftNote {
    init?(_ value: JSONValue) {
        guard let fields = value.object,
            let id = fields["id"]?.string.flatMap(UUID.init(uuidString:)),
            let anchor = Anchor(fields), let text = fields["text"]?.string,
            let finished = fields["finished"]?.flag
        else { return nil }
        if let finding = fields["finding"], finding.string == nil { return nil }
        self.init(
            id: id, anchor: anchor, text: text, finished: finished,
            finding: fields["finding"]?.string)
        unknown = UnknownFields(
            fields, known: Anchor.names.union(["id", "text", "finished", "finding"]))
    }

    var json: JSONValue {
        var fields = anchor.fields
        fields["id"] = .string(id.uuidString.lowercased())
        fields["text"] = .string(text)
        fields["finished"] = .bool(finished)
        if let finding { fields["finding"] = .string(finding) }
        return .object(unknown.merged(with: fields))
    }
}

extension DraftFix {
    init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["item"]?.nodeID,
            let commit = fields["commit"]?.commitID
        else { return nil }
        self.init(id: id, commit: commit)
        unknown = UnknownFields(fields, known: ["item", "commit"])
    }

    var json: JSONValue {
        .object(
            unknown.merged(with: ["item": .string(id.text), "commit": .string(commit.hex)]))
    }
}

extension DraftReply {
    init?(_ value: JSONValue) {
        guard let fields = value.object,
            let id = fields["id"]?.string.flatMap(UUID.init(uuidString:)),
            let conversation = fields["conversation"]?.nodeID,
            let lastSeen = fields["lastSeen"]?.time, let text = fields["text"]?.string,
            let finished = fields["finished"]?.flag
        else { return nil }
        if let fix = fields["fix"], fix.nodeID == nil { return nil }
        self.init(
            id: id, conversation: conversation, lastSeen: lastSeen, text: text, finished: finished,
            fix: fields["fix"]?.nodeID)
        unknown = UnknownFields(
            fields, known: ["id", "conversation", "lastSeen", "text", "finished", "fix"])
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id.uuidString.lowercased()),
            "conversation": .string(conversation.text), "lastSeen": .time(lastSeen),
            "text": .string(text), "finished": .bool(finished),
        ]
        if let fix { fields["fix"] = .string(fix.text) }
        return .object(unknown.merged(with: fields))
    }
}

extension ResolveTick {
    init?(_ value: JSONValue) {
        guard let fields = value.object, let conversation = fields["conversation"]?.nodeID,
            let lastSeen = fields["lastSeen"]?.time
        else { return nil }
        if let fix = fields["fix"], fix.nodeID == nil { return nil }
        self.init(conversation: conversation, lastSeen: lastSeen, fix: fields["fix"]?.nodeID)
        unknown = UnknownFields(fields, known: ["conversation", "lastSeen", "fix"])
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [
            "conversation": .string(conversation.text), "lastSeen": .time(lastSeen),
        ]
        if let fix { fields["fix"] = .string(fix.text) }
        return .object(unknown.merged(with: fields))
    }
}

extension ReviewDraft {
    // nil when a part has another form than this Bifrost knows, as with the file itself.
    init?(_ value: JSONValue) {
        guard let fields = value.object else { return nil }
        self.init()
        if let summary = fields["summary"] {
            guard let text = summary.string else { return nil }
            self.summary = text
        }
        var unread: [String: [JSONValue]] = [:]
        func items<Item>(_ name: String, _ make: (JSONValue) -> Item?) -> [Item]? {
            guard let value = fields[name] else { return [] }
            guard let list = value.array else { return nil }
            var items: [Item] = []
            for value in list {
                if let item = make(value) {
                    items.append(item)
                } else {
                    unread[name, default: []].append(value)
                }
            }
            return items
        }
        guard let comments = items("comments", DraftNote.init),
            let replies = items("replies", DraftReply.init),
            let resolves = items("resolves", ResolveTick.init),
            let fixes = items("fixes", DraftFix.init)
        else { return nil }
        (self.comments, self.replies, self.resolves) = (comments, replies, resolves)
        self.fixes = fixes
        self.unread = unread
        unknown = UnknownFields(
            fields, known: ["comments", "replies", "summary", "resolves", "fixes"])
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [:]
        func put(_ name: String, _ items: [JSONValue]) {
            let all = unread[name, default: []] + items
            if !all.isEmpty { fields[name] = .array(all) }
        }
        put("comments", comments.map(\.json))
        put("replies", replies.map(\.json))
        put("resolves", resolves.map(\.json))
        put("fixes", fixes.map(\.json))
        if !summary.isEmpty { fields["summary"] = .string(summary) }
        return .object(unknown.merged(with: fields))
    }
}

extension ViewedMark {
    // nil when it has neither blob, or one that isn't a text.
    init?(_ value: JSONValue) {
        guard let fields = value.object, fields["old"] != nil || fields["new"] != nil else {
            return nil
        }
        for name in ["old", "new", "oldMode", "newMode", "oldPath"] where fields[name] != nil {
            guard fields[name]?.string != nil else { return nil }
        }
        self.init(
            old: fields["old"]?.string, new: fields["new"]?.string,
            oldMode: fields["oldMode"]?.string, newMode: fields["newMode"]?.string,
            oldPath: fields["oldPath"]?.string)
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = [:]
        if let old { fields["old"] = .string(old) }
        if let new { fields["new"] = .string(new) }
        if let oldMode { fields["oldMode"] = .string(oldMode) }
        if let newMode { fields["newMode"] = .string(newMode) }
        if let oldPath { fields["oldPath"] = .string(oldPath) }
        return .object(fields)
    }
}

extension LinePlace {
    init?(_ value: JSONValue) {
        guard let fields = value.object, let path = fields["path"]?.string,
            let side = fields["side"]?.string.flatMap(DiffSide.init(rawValue:)),
            let line = fields["line"]?.wholeNumber, line >= 1
        else { return nil }
        self.init(path: path, side: side, line: line)
    }

    var json: JSONValue {
        ["path": .string(path), "side": .string(side.rawValue), "line": .int(line)]
    }
}
