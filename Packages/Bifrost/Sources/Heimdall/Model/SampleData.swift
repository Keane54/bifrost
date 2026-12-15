import BifrostFoundation
import BifrostModuleHostCore
import BifrostSessions
import Foundation

// A dev module's sample-data.json, which answers its calls while Use sample data is on, in place
// of Bifrost's real services. storage is what the module's storage holds at the start of each
// run. Each call's answer is nil when the file gives none, and the call is then refused with
// no-sample-data. usage's inner nil is the file's null, which usage.get gives before Bifrost has
// read any usage, and a job's text and JSON answers are separate, as a text job and a JSON job
// each want their own.
//
// Slack's answers are the channels slack.channels lists, up to 20 and each once, which are the
// channels the module counts as having been chosen, each channel's messages newest first, keyed
// by its id, each thread's parent and replies, keyed "C…/ts", and each user's name, keyed by their
// id. A user the file doesn't name is null, as one Slack doesn't know is.
package struct SampleData: Sendable, Equatable {
    package var storage: [String: WireValue]
    package var sessions: [SessionSummary]?
    package var usage: UsageSummary??
    package var serviceStatus: [ServiceSummary]?
    package var jobText: String?
    package var jobJSON: WireValue?
    package var slackChannels: [SlackChannel]?
    package var slackHistory: [String: [SlackMessage]]?
    package var slackThreads: [String: [SlackMessage]]?
    package var slackUsers: [String: String]?

    package static let fileName = "sample-data.json"

    // The keys at the top of the file and in calls.
    private static let topKeys: Set<String> = ["version", "storage", "calls"]
    private static let callKeys: Set<String> = [
        sessionsList, usageGet, serviceStatusGet, llmJob, slackChannelsKey, slackHistoryKey,
        slackThreadKey, slackUserKey,
    ]
    private static let sessionsList = "sessions.list"
    private static let usageGet = "usage.get"
    private static let serviceStatusGet = "serviceStatus.get"
    private static let llmJob = "llm.job"
    private static let slackChannelsKey = "slack.channels"
    private static let slackHistoryKey = "slack.history"
    private static let slackThreadKey = "slack.thread"
    private static let slackUserKey = "slack.user"
    // The longest a key's path gets in a refusal, in scalars, as in a manifest's.
    private static let pathLength = 60

    package init(
        storage: [String: WireValue] = [:], sessions: [SessionSummary]? = nil,
        usage: UsageSummary?? = nil, serviceStatus: [ServiceSummary]? = nil,
        jobText: String? = nil, jobJSON: WireValue? = nil, slackChannels: [SlackChannel]? = nil,
        slackHistory: [String: [SlackMessage]]? = nil,
        slackThreads: [String: [SlackMessage]]? = nil, slackUsers: [String: String]? = nil
    ) {
        self.storage = storage
        self.sessions = sessions
        self.usage = usage
        self.serviceStatus = serviceStatus
        self.jobText = jobText
        self.jobJSON = jobJSON
        self.slackChannels = slackChannels
        self.slackHistory = slackHistory
        self.slackThreads = slackThreads
        self.slackUsers = slackUsers
    }

    // The key of a thread's answer, its channel and its parent's ts with a slash between.
    package static func threadKey(channel: String, ts: String) -> String {
        "\(channel)/\(ts)"
    }

    // Reads the file, or says what's wrong with it. It's the author's, so the size and nesting go
    // first, on the raw bytes, as the decoder recurses. Then the version, so a file for a later
    // Bifrost hears that rather than something about a key it doesn't know yet, then the keys at
    // the top and in calls, the storage, and each answer, which has to have the shape the real
    // call gives. Storage has to be what a real module's could hold: keys storage.set takes and
    // values that fit the storage cap.
    package static func parse(
        _ data: Data, limits: CallLimits, install: InstallLimits = .standard
    ) -> Result<SampleData, SampleRefusal> {
        guard data.count <= install.sampleDataBytes,
            JSONNesting.isWithin(data, depth: install.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value
        else { return .failure(.notJSON) }
        do throws(SampleRefusal) {
            guard case .number(1)? = fields["version"] else { throw .badAnswer("version") }
            try refuseUnknownKey(in: fields, known: topKeys, path: "")
            var calls: [String: WireValue] = [:]
            if let given = fields["calls"] {
                guard case .object(let object) = given else { throw .badAnswer("calls") }
                try refuseUnknownKey(in: object, known: callKeys, path: "calls.")
                calls = object
            }
            var sample = SampleData(storage: try Self.storage(fields["storage"], limits: limits))
            sample.sessions = try answer(calls, sessionsList, Self.sessions)
            sample.usage = try answer(calls, usageGet, Self.usage)
            sample.serviceStatus = try answer(calls, serviceStatusGet, Self.services)
            if let answers = try answer(calls, llmJob, Self.job) {
                sample.jobText = answers.text
                sample.jobJSON = answers.json
            }
            sample.slackChannels = try answer(calls, slackChannelsKey, Self.channels)
            sample.slackHistory = try answer(calls, slackHistoryKey) {
                Self.messages($0, keyedBy: SlackIDs.isChannel)
            }
            sample.slackThreads = try answer(calls, slackThreadKey) {
                Self.messages($0, keyedBy: Self.isThreadKey)
            }
            sample.slackUsers = try answer(calls, slackUserKey, Self.users)
            return .success(sample)
        } catch {
            return .failure(error)
        }
    }

    // When a level has more than one unknown key, the first in sorted order is named, so the
    // refusal doesn't change from one read to the next. Only the author's key is made printable.
    private static func refuseUnknownKey(
        in fields: [String: WireValue], known: Set<String>, path: String
    ) throws(SampleRefusal) {
        guard let key = fields.keys.filter({ !known.contains($0) }).min() else { return }
        throw .unknownKey(shown(path, key))
    }

    private static func shown(_ path: String, _ key: String) -> String {
        String((path + ModuleManifest.printableKey(key, limit: pathLength)).prefix(pathLength))
    }

    // The call's answer read with read, nil when the file has none, or badAnswer naming the call
    // when read can't take it.
    private static func answer<T>(
        _ calls: [String: WireValue], _ name: String, _ read: (WireValue) -> T?
    ) throws(SampleRefusal) -> T? {
        guard let value = calls[name] else { return nil }
        guard let answer = read(value) else { throw .badAnswer(name) }
        return answer
    }

    // A null value is no value, as storage.set removes a key it's given null for.
    private static func storage(_ value: WireValue?, limits: CallLimits) throws(SampleRefusal)
        -> [String: WireValue]
    {
        guard let value else { return [:] }
        guard case .object(let fields) = value else { throw .badAnswer("storage") }
        if let key = fields.keys.filter({ !ModuleCall.isStorageKey($0, limits: limits) }).min() {
            throw .badAnswer(shown("storage.", key))
        }
        let values = fields.filter { $0.value != .null }
        guard let size = try? JSONFile.encode(WireValue.object(values), form: .compact).count,
            size <= limits.storageBytes
        else { throw .badAnswer("storage") }
        return values
    }

    // Each row as sessions.list gives it. A row's id is sample-<index>, and its activity time
    // falls with each row, so the list keeps the file's order.
    private static func sessions(_ value: WireValue) -> [SessionSummary]? {
        guard case .array(let rows) = value else { return nil }
        let sessions = rows.enumerated().compactMap { index, row in
            SessionSummary(wire: row, id: "sample-\(index)", lastActivity: rows.count - index)
        }
        return sessions.count == rows.count ? sessions : nil
    }

    // usage.get's answer, where null is the answer before Bifrost has read any usage.
    private static func usage(_ value: WireValue) -> UsageSummary?? {
        guard value != .null else { return .some(nil) }
        return UsageSummary(wire: value).map { .some($0) }
    }

    private static func services(_ value: WireValue) -> [ServiceSummary]? {
        guard case .array(let items) = value else { return nil }
        let read = items.compactMap(ServiceSummary.init(wire:))
        return read.count == items.count ? read : nil
    }

    // A job's answers, {"text": …} for a text job and {"json": …} for a JSON one, at least one of
    // them. The JSON can be any value, null included, as a real JSON job's can.
    private static func job(_ value: WireValue) -> (text: String?, json: WireValue?)? {
        guard case .object(let fields) = value, !fields.isEmpty,
            fields.keys.allSatisfy({ $0 == "text" || $0 == "json" })
        else { return nil }
        guard let given = fields["text"] else { return (nil, fields["json"]) }
        guard case .string(let text) = given else { return nil }
        return (text, fields["json"])
    }

    // At most the 20 channels a module can have chosen, each once, as the real call gives them.
    private static func channels(_ value: WireValue) -> [SlackChannel]? {
        guard case .array(let items) = value, items.count <= ModuleRecord.mostChannels else {
            return nil
        }
        let read = items.compactMap(SlackChannel.init(wire:))
        guard read.count == items.count, Set(read.map(\.id)).count == read.count else {
            return nil
        }
        return read
    }

    // An object whose every key the check takes, each holding an array of messages in the shape
    // slack.history and slack.thread give them.
    private static func messages(_ value: WireValue, keyedBy isKey: (String) -> Bool)
        -> [String: [SlackMessage]]?
    {
        guard case .object(let fields) = value, fields.keys.allSatisfy(isKey) else { return nil }
        var read: [String: [SlackMessage]] = [:]
        for (key, list) in fields {
            guard case .array(let items) = list else { return nil }
            let messages = items.compactMap(SlackMessage.init(wire:))
            guard messages.count == items.count else { return nil }
            read[key] = messages
        }
        return read
    }

    // C…/ts: a channel id and a message's ts with one slash between.
    private static func isThreadKey(_ key: String) -> Bool {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && SlackIDs.isChannel(String(parts[0]))
            && SlackIDs.isTimestamp(String(parts[1]))
    }

    // Each user's name keyed by their id, cleaned, on one line and cut as Slack's names are, and
    // never empty.
    private static func users(_ value: WireValue) -> [String: String]? {
        guard case .object(let fields) = value else { return nil }
        var read: [String: String] = [:]
        for (id, given) in fields {
            guard SlackIDs.isUser(id), case .string(let text) = given else { return nil }
            let name = FieldText.cut(cleanText(text).trimmed()[...], to: SlackChannel.nameUnits)
            guard !name.isEmpty else { return nil }
            read[id] = name
        }
        return read
    }
}

// Why a dev module's sample data couldn't be read, which the start in sample mode shows on the
// module's row. A file that's a link or isn't a plain file is missing, as Bifrost won't read it,
// and one over the cap isn't valid JSON, as no real sample file is that big. The keys in the
// last two are already made printable.
package enum SampleRefusal: Error, Sendable, Equatable {
    case missing, notJSON
    case unknownKey(String)
    case badAnswer(String)

    // The texts the user approved with the mockup on 2026-12-07.
    package var text: String {
        switch self {
        case .missing: "This module's folder has no sample-data.json."
        case .notJSON: "sample-data.json isn't valid JSON."
        case .unknownKey(let key): "sample-data.json has a key Bifrost doesn't know: \(key)"
        case .badAnswer(let key):
            "sample-data.json has an answer that isn't the shape the real call gives: \(key)"
        }
    }
}
