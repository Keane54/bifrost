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
    package var sessions: [Session]?
    package var usage: UsageSummary??
    package var serviceStatus: [ServiceSummary]?
    package var jobText: String?
    package var jobJSON: WireValue?
    package var slackChannels: [SlackChannel]?
    package var slackHistory: [String: [SlackMessage]]?
    package var slackThreads: [String: [SlackMessage]]?
    package var slackUsers: [String: String]?
    // The channels a sample run counts as chosen: the ones slack.channels lists that a user could
    // have chosen, so an author's direct message id is refused here as it would be for real.
    package var chosenChannels: [SlackChannel]? {
        slackChannels?.filter { SlackEligibility.mayRead($0.id) }
    }
    // What the file gives that this Bifrost has no use for, such as a later one's call, or a field
    // of a later one's answer as "pins in sessions.list", sorted and made printable.
    package var unused: [String] = []

    // The Event log's line for what's unused, naming the first few, as a file can give any number,
    // or nil when there's nothing.
    package var unusedNote: String? {
        guard !unused.isEmpty else { return nil }
        let more = unused.count - Self.unusedShown
        return "\(Self.fileName) has answers this version doesn't use: "
            + unused.prefix(Self.unusedShown).joined(separator: ", ")
            + (more > 0 ? " and \(more) more." : ".")
    }

    private static let unusedShown = 8

    package static let fileName = "sample-data.json"

    // The longest a key's path gets in a refusal, in scalars, as in a manifest's.
    private static let pathLength = 60

    package init(
        storage: [String: WireValue] = [:], sessions: [Session]? = nil,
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
    // first, on the raw bytes, as the decoder recurses. Then the version, so a file of a later kind
    // hears that rather than something about a key this Bifrost doesn't know yet, then the keys at
    // the top, the storage, and each answer, which has to have the shape the real call gives.
    // Storage has to be what a real module's could hold: keys storage.set takes and values that fit
    // the storage cap. A call or an answer's field that only a later Bifrost has is left out and
    // listed in unused, so one file does for them all, and the SDK's build is what catches a typo.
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
            try refuseUnknownKey(in: fields, known: topKeys)
            var calls: [String: WireValue] = [:]
            if let given = fields["calls"] {
                guard case .object(let object) = given else { throw .badAnswer("calls") }
                calls = object
            }
            var sample = SampleData(storage: try Self.storage(fields["storage"], limits: limits))
            sample.sessions = try answer(calls, BifrostDataCall.Name.sessions) {
                BifrostDataSampleData.sessions($0)
            }
            sample.usage = try answer(calls, BifrostDataCall.Name.usage) {
                BifrostDataSampleData.usage($0)
            }
            sample.serviceStatus = try answer(calls, BifrostDataCall.Name.serviceStatus) {
                BifrostDataSampleData.serviceStatus($0)
            }
            if let answers = try answer(calls, JobsCall.Name.job, Self.job) {
                sample.jobText = answers.text
                sample.jobJSON = answers.json
            }
            sample.slackChannels = try answer(calls, SlackCall.Name.channels) {
                SlackSampleData.channels($0)
            }
            sample.slackHistory = try answer(calls, SlackCall.Name.history) {
                SlackSampleData.history($0)
            }
            sample.slackThreads = try answer(calls, SlackCall.Name.thread) {
                SlackSampleData.thread($0)
            }
            sample.slackUsers = try answer(calls, SlackCall.Name.user) { SlackSampleData.user($0) }
            sample.unused = Self.unused(in: calls, by: sample)
            return .success(sample)
        } catch {
            return .failure(error)
        }
    }

    // The calls the file answers that this Bifrost hasn't got or never answers from it, and each
    // field of an answer that what was read from it doesn't have.
    private static func unused(in calls: [String: WireValue], by sample: SampleData) -> [String] {
        var read: [String: WireValue] = [:]
        read[BifrostDataCall.Name.sessions.rawValue] = sample.sessions.map(list(\.wire))
        read[BifrostDataCall.Name.usage.rawValue] = sample.usage.map { $0?.wire ?? .null }
        read[BifrostDataCall.Name.serviceStatus.rawValue] = sample.serviceStatus.map(list(\.wire))
        read[SlackCall.Name.channels.rawValue] = sample.slackChannels.map(list(\.wire))
        read[SlackCall.Name.history.rawValue] = sample.slackHistory.map(pages)
        read[SlackCall.Name.thread.rawValue] = sample.slackThreads.map(pages)
        read[JobsCall.Name.job.rawValue] = .object(["text": .null, "json": .null])
        var names: Set<String> = []
        for (call, given) in calls {
            let name = shown("", call)
            guard callKeys.contains(call) else {
                names.insert(name)
                continue
            }
            // A user's name is text, so it has no fields to compare.
            guard let kept = read[call] else { continue }
            names.formUnion(fields(of: given, notIn: kept).map { "\(shown("", $0)) in \(name)" })
        }
        return names.sorted()
    }

    private static func list<T>(_ wire: @escaping (T) -> WireValue) -> ([T]) -> WireValue {
        { .array($0.map(wire)) }
    }

    private static func pages(_ pages: [String: [SlackMessage]]) -> WireValue {
        .object(pages.mapValues(list(\.wire)))
    }

    // Each key of the given value's objects, however deep, that the same object in kept hasn't got.
    private static func fields(of given: WireValue, notIn kept: WireValue) -> Set<String> {
        switch (given, kept) {
        case (.object(let given), .object(let kept)):
            given.reduce(into: []) { found, field in
                guard let same = kept[field.key] else {
                    found.insert(field.key)
                    return
                }
                found.formUnion(fields(of: field.value, notIn: same))
            }
        case (.array(let given), .array(let kept)):
            zip(given, kept).reduce(into: []) { $0.formUnion(fields(of: $1.0, notIn: $1.1)) }
        default: []
        }
    }

    // When the top has more than one unknown key, the first in sorted order is named, so the
    // refusal doesn't change from one read to the next. Only the author's key is made printable.
    private static func refuseUnknownKey(
        in fields: [String: WireValue], known: Set<String>
    ) throws(SampleRefusal) {
        guard let key = fields.keys.filter({ !known.contains($0) }).min() else { return }
        throw .unknownKey(shown("", key))
    }

    private static func shown(_ path: String, _ key: String) -> String {
        String((path + ModuleManifest.printableKey(key, limit: pathLength)).prefix(pathLength))
    }

    // The call's answer read with read, nil when the file has none, or badAnswer naming the call
    // when read can't take it.
    private static func answer<Name: RawRepresentable<String>, T>(
        _ calls: [String: WireValue], _ name: Name, _ read: (WireValue) -> T?
    ) throws(SampleRefusal) -> T? {
        guard let value = calls[name.rawValue] else { return nil }
        guard let answer = read(value) else { throw .badAnswer(name.rawValue) }
        return answer
    }

    // A null value is no value, as storage.set removes a key it's given null for.
    private static func storage(_ value: WireValue?, limits: CallLimits) throws(SampleRefusal)
        -> [String: WireValue]
    {
        guard let value else { return [:] }
        guard case .object(let fields) = value else { throw .badAnswer("storage") }
        if let key = fields.keys.filter({ !StorageFormats.isKey($0, limits: limits) }).min() {
            throw .badAnswer(shown("storage.", key))
        }
        let values = fields.filter { $0.value != .null }
        guard let size = try? JSONFile.encode(WireValue.object(values), form: .compact).count,
            size <= limits.storageBytes
        else { throw .badAnswer("storage") }
        return values
    }

    // A job's answers, {"text": …} for a text job and {"json": …} for a JSON one, or one a later
    // Bifrost has, at least one of them. The JSON can be any value, null included, as a real JSON
    // job's can.
    private static func job(_ value: WireValue) -> (text: String?, json: WireValue?)? {
        guard case .object(let fields) = value, !fields.isEmpty else { return nil }
        guard let given = fields["text"] else { return (nil, fields["json"]) }
        guard case .string(let text) = given else { return nil }
        return (text, fields["json"])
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
