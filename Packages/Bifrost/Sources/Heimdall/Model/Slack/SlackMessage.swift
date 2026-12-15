import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// What the reader takes from Slack's answers and hands a module. Slack's text is untrusted, so a
// message keeps only what the module's answer has room for: its ts, its user's id when it's one of
// Slack's, its text cleaned of anything that could change how it reads and cut to textUnits, the
// thread it's in, how many replies it has and whether it was edited. Joins, leaves, topic,
// purpose, name and pin messages aren't messages anyone wrote, so they're left out.

// One message, as slack.history and slack.thread give it to a module.
package struct SlackMessage: Sendable, Equatable {
    package let ts: String
    package let user: String?
    package let text: String
    package let threadTs: String?
    package let replies: Int
    package let edited: Bool

    // The most UTF-16 units one message's text keeps, "…" included.
    package static let textUnits = 4_000
    // The subtypes Slack gives the messages it writes itself, which never reach a module.
    package static let leftOut: Set<String> = [
        "channel_join", "channel_leave", "channel_topic", "channel_purpose", "channel_name",
        "pinned_item", "unpinned_item",
    ]

    package init(
        ts: String, user: String?, text: String, threadTs: String?, replies: Int, edited: Bool
    ) {
        self.ts = ts
        self.user = user
        self.text = text
        self.threadTs = threadTs
        self.replies = replies
        self.edited = edited
    }

    package var wire: WireValue {
        .object([
            "edited": .bool(edited), "replies": .number(Double(replies)), "text": .string(text),
            "threadTs": threadTs.map(WireValue.string) ?? .null, "ts": .string(ts),
            "user": user.map(WireValue.string) ?? .null,
        ])
    }

    // A message read back from the shape wire gives it, which is how a sample file gives a
    // module the messages a real read would: exactly wire's keys, ids of Slack's own form and a
    // whole count, or nil. The text is cleaned and cut as Slack's is.
    package init?(wire: WireValue) {
        guard case .object(let fields) = wire, Set(fields.keys) == Self.wireKeys,
            case .string(let ts)? = fields["ts"], SlackIDs.isTimestamp(ts),
            let user = Self.nullableID(fields["user"], SlackIDs.isUser),
            case .string(let text)? = fields["text"],
            let thread = Self.nullableID(fields["threadTs"], SlackIDs.isTimestamp),
            case .number(let count)? = fields["replies"], isWhole(count, in: 0...1_000_000),
            case .bool(let edited)? = fields["edited"]
        else { return nil }
        self.init(
            ts: ts, user: user, text: Self.clean(text), threadTs: thread, replies: Int(count),
            edited: edited)
    }

    private static let wireKeys: Set<String> = [
        "edited", "replies", "text", "threadTs", "ts", "user",
    ]

    // .some(nil) for null, .some(the id) for an id the check takes, and nil for anything else.
    private static func nullableID(_ value: WireValue?, _ isValid: (String) -> Bool)
        -> String??
    {
        switch value {
        case .null?: .some(nil)
        case .string(let id)? where isValid(id): .some(id)
        default: nil
        }
    }

    // A message from one object of Slack's messages list, or nil for one that's left out or that
    // has no ts of Slack's form. An id that isn't a user's, a thread ts that isn't a ts and a
    // count that isn't a whole number are each dropped rather than passed on.
    init?(slack object: [String: Any]) {
        guard let ts = object["ts"] as? String, SlackIDs.isTimestamp(ts) else { return nil }
        if let subtype = object["subtype"] as? String, Self.leftOut.contains(subtype) {
            return nil
        }
        let user = (object["user"] as? String).flatMap { SlackIDs.isUser($0) ? $0 : nil }
        let thread = (object["thread_ts"] as? String).flatMap {
            SlackIDs.isTimestamp($0) ? $0 : nil
        }
        let count = (object["reply_count"] as? NSNumber).map(\.doubleValue) ?? 0
        let replies = isWhole(count, in: 0...1_000_000) ? Int(count) : 0
        self.init(
            ts: ts, user: user, text: Self.clean(object["text"] as? String ?? ""),
            threadTs: thread, replies: replies, edited: object["edited"] is [String: Any])
    }

    // The text with every unsafe character gone but the tab and LF (cleanText), cut to
    // textUnits with "…" at the end when it's longer.
    static func clean(_ text: String) -> String {
        let clean = cleanText(text, lines: true)
        guard clean.utf16.count > textUnits else { return clean }
        return FieldText.cut(clean[...], to: textUnits - 1) + "\u{2026}"
    }

    // The users a message names: its author, and everyone it mentions as <@U…> or <@U…|name>.
    var users: [String] {
        let mentioned = text.matches(of: /<@([UW][A-Z0-9]{8,12})(?:\|[^>]*)?>/).map {
            String($0.output.1)
        }
        return (user.map { [$0] } ?? []) + mentioned
    }
}

// What a module gets from slack.history or slack.thread: the messages, when Bifrost last read
// them from Slack in whole milliseconds since 1970 (null before the first read), and whether a
// read for them is waiting or running.
package struct SlackPage: Sendable, Equatable {
    package let messages: [SlackMessage]
    package let fetchedAt: Int?
    package let pending: Bool

    package init(messages: [SlackMessage], fetchedAt: Int?, pending: Bool) {
        self.messages = messages
        self.fetchedAt = fetchedAt
        self.pending = pending
    }

    package var wire: WireValue {
        .object([
            "fetchedAt": fetchedAt.map { .number(Double($0)) } ?? .null,
            "messages": .array(messages.map(\.wire)), "pending": .bool(pending),
        ])
    }

    // The most bytes an answer takes: the host's line cap, less a KiB for the rest of the result
    // line, as sessions.list's. The secret filter that runs after only makes text shorter.
    package static let answerBytes = HostLimits.lineBytes - 1_024

    // The page as a module gets it, cut to fit answerBytes, as 50 messages of 4,000 units can be
    // far over the host's line cap and the module would get call-too-large. A channel's page is
    // newest first, so it keeps the newest that fit. A thread's starts with its parent, so it
    // keeps the parent and then the newest replies that fit, oldest first as ever. A page can
    // then hold fewer messages than the module asked for.
    package func fitted(thread: Bool = false) -> WireValue {
        let empty = SlackPage(messages: [], fetchedAt: fetchedAt, pending: pending)
        // The page with no messages, brackets included, then each message and the comma before
        // every one but the first.
        guard var bytes = try? JSONFile.encode(empty.wire, form: .compact).count else {
            return empty.wire
        }
        var kept: [SlackMessage] = []
        func fits(_ message: SlackMessage) -> Bool {
            guard let size = try? JSONFile.encode(message.wire, form: .compact).count else {
                return false
            }
            let more = size + (kept.isEmpty ? 0 : 1)
            guard bytes + more <= Self.answerBytes else { return false }
            bytes += more
            kept.append(message)
            return true
        }
        if thread, let parent = messages.first {
            guard fits(parent) else { return empty.wire }
            for reply in messages.dropFirst().reversed() {
                guard fits(reply) else { break }
            }
            kept = [parent] + kept.dropFirst().reversed()
        } else {
            for message in messages {
                guard fits(message) else { break }
            }
        }
        return SlackPage(messages: kept, fetchedAt: fetchedAt, pending: pending).wire
    }
}

// A public channel, by its id and its name without the #.
package struct SlackChannel: Sendable, Equatable {
    package let id: String
    package let name: String

    // Slack's own cap on a channel's name.
    package static let nameUnits = 80

    package init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    // As slack.channels gives it.
    package var wire: WireValue {
        .object(["id": .string(id), "name": .string(name)])
    }

    // A channel read back from the shape wire gives it, as a sample file gives one: exactly an
    // id of a public channel's form and a name, cleaned, on one line and cut as Slack's are, that
    // isn't empty, or nil.
    package init?(wire: WireValue) {
        guard case .object(let fields) = wire, Set(fields.keys) == ["id", "name"],
            case .string(let id)? = fields["id"], SlackIDs.isChannel(id),
            case .string(let given)? = fields["name"]
        else { return nil }
        let name = FieldText.cut(cleanText(given).trimmed()[...], to: Self.nameUnits)
        guard !name.isEmpty else { return nil }
        self.init(id: id, name: name)
    }

    // The flags of a channel that isn't public. Each has to be missing or false.
    static let notPublic = ["is_private", "is_im", "is_mpim", "is_group"]

    // A channel from one object of Slack's answers, or nil for anything that isn't a public
    // channel: an id that isn't a C id, or any of notPublic set, or set to anything but false. A
    // C id doesn't prove a channel is public, as private channels have them too, so the flags are
    // checked as well, though the scopes are the real barrier.
    init?(slack object: [String: Any]) {
        guard let id = object["id"] as? String, SlackIDs.isChannel(id),
            Self.notPublic.allSatisfy({ object[$0] == nil || object[$0] as? Bool == false })
        else { return nil }
        let name = FieldText.cut(
            cleanText(object["name"] as? String ?? "").trimmed()[...], to: Self.nameUnits)
        guard !name.isEmpty else { return nil }
        self.init(id: id, name: name)
    }
}

// Reading Slack's answers for the reader. Each gives Slack's error code, cut to Slack's own form,
// for an answer that says ok: false, and badAnswer for one that isn't JSON in Slack's shape.
enum SlackReads {
    // One page of conversations.history or conversations.replies: the messages Bifrost keeps, in
    // Slack's order, the ts of everything on the page, the left-out messages included, whether
    // Slack has more, and the cursor for the next page. The stamps say how far the page reaches,
    // as its oldest or newest may well be a join that Bifrost doesn't keep.
    struct Page: Equatable {
        let messages: [SlackMessage]
        let stamps: [String]
        let hasMore: Bool
        let cursor: String?
    }

    static func page(_ data: Data) -> Result<Page, SlackProblem> {
        answer(data).flatMap { object in
            guard let list = object["messages"] as? [Any] else { return .failure(.badAnswer) }
            let objects = list.compactMap { $0 as? [String: Any] }
            let messages = objects.compactMap(SlackMessage.init)
            let stamps = objects.compactMap { $0["ts"] as? String }.filter(SlackIDs.isTimestamp)
            let hasMore = object["has_more"] as? Bool ?? false
            return .success(
                Page(messages: messages, stamps: stamps, hasMore: hasMore, cursor: cursor(object)))
        }
    }

    // One page of conversations.list: the public channels on it and the cursor for the next.
    static func channels(_ data: Data)
        -> Result<(channels: [SlackChannel], cursor: String?), SlackProblem>
    {
        answer(data).flatMap { object in
            guard let list = object["channels"] as? [Any] else { return .failure(.badAnswer) }
            let channels = list.compactMap { ($0 as? [String: Any]).flatMap(SlackChannel.init) }
            return .success((channels, cursor(object)))
        }
    }

    // conversations.info's channel, or nil when it isn't a public channel any more.
    static func channel(_ data: Data) -> Result<SlackChannel?, SlackProblem> {
        answer(data).flatMap { object in
            guard let channel = object["channel"] as? [String: Any] else {
                return .failure(.badAnswer)
            }
            return .success(SlackChannel(slack: channel))
        }
    }

    // users.info's name for the user: the display name, else the real name, else the user name,
    // cleaned, on one line and cut to a channel name's length. nil when none has anything in it.
    static func userName(_ data: Data) -> Result<String?, SlackProblem> {
        answer(data).flatMap { object in
            guard let user = object["user"] as? [String: Any] else { return .failure(.badAnswer) }
            let profile = user["profile"] as? [String: Any] ?? [:]
            let names = [
                profile["display_name"], profile["real_name"], user["real_name"], user["name"],
            ]
            let name = names.lazy.compactMap { $0 as? String }
                .map { FieldText.cut(cleanText($0).trimmed()[...], to: SlackChannel.nameUnits) }
                .first { !$0.isEmpty }
            return .success(name)
        }
    }

    // Slack's error code from an answer that says ok: false, or nil for any other answer.
    static func code(_ data: Data) -> String? {
        guard case .failure(.slack(let code)) = answer(data) else { return nil }
        return code
    }

    private static func answer(_ data: Data) -> Result<[String: Any], SlackProblem> {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let ok = object["ok"] as? Bool
        else { return .failure(.badAnswer) }
        guard ok else {
            return .failure(.slack(SlackCode.clean(object["error"] as? String ?? "")))
        }
        return .success(object)
    }

    // The next page's cursor, which goes back to Slack in a form. Slack's cursors are short
    // base64, so anything else is taken as no next page.
    private static func cursor(_ object: [String: Any]) -> String? {
        let metadata = object["response_metadata"] as? [String: Any]
        guard let cursor = metadata?["next_cursor"] as? String,
            cursor.wholeMatch(of: /[A-Za-z0-9+\/=_\-%]{1,512}/) != nil
        else { return nil }
        return cursor
    }
}
