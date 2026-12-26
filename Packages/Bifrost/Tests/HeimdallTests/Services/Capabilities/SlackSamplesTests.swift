import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Slack in a sample mode run, through Heimdall's own router over a sample run's policy and
// samples, so every check the real one makes still runs, the channel check among them, with a
// manual clock for the caps. Nothing here can reach Slack, as a sample's answers only come from
// its file.

@MainActor
private struct SampleRig {
    let clock = ManualClock()
    let log: Recorder<String>
    let router: HeimdallRouter

    init(asks: [ModulePermission], data: SampleData = SampleData()) {
        let manifest = ModuleManifest(
            id: "ideas", name: "Ideas", framework: 1,
            panels: [ModulePanel(id: "main", title: "Ideas")],
            permissions: asks.map { PermissionRequest(permission: $0, reason: "To try it.") })
        let log = Recorder<String>()
        self.log = log
        router = HeimdallRouter(
            policy: .sample(manifest: manifest, data: data, isOn: { true }),
            services: .samples(
                data: data, limits: .standard, clock: clock, log: { log.record($0) }),
            limits: .standard, clock: clock)
    }

    func call(_ name: String, _ args: [String: WireValue] = [:]) async -> CallOutcome {
        await router.answer(name: name, args: .object(args))
    }
}

private let general = SlackChannel(id: "C0123ABCD", name: "general")
private let parent = SlackMessage(
    ts: "1733740000.000100", user: "U0123ABCD", text: "Lunch?", threadTs: "1733740000.000100",
    replies: 1, edited: false)
private let older = SlackMessage(
    ts: "1733739000.000100", user: "U0123ABCD", text: "Morning", threadTs: nil, replies: 0,
    edited: false)
private let reply = SlackMessage(
    ts: "1733740060.000100", user: "W0123ABCD", text: "Yes", threadTs: "1733740000.000100",
    replies: 0, edited: true)
private let slackSample = SampleData(
    slackChannels: [general], slackHistory: ["C0123ABCD": [parent, older]],
    slackThreads: ["C0123ABCD/1733740000.000100": [parent, reply]],
    slackUsers: ["U0123ABCD": "user-a"])

private func page(_ messages: [SlackMessage]) -> CallOutcome {
    .value(SlackPage(messages: messages, fetchedAt: nil, pending: false).wire)
}

@MainActor
@Suite("Slack samples")
struct SlackSamplesTests {
    // Each Slack call answers from the file in the real call's shape: the channels, a channel's
    // newest messages up to the limit, a thread's parent and replies, and a user's name, or null
    // for a user the file doesn't name. A page was never read from Slack, so its fetchedAt is
    // null, and no read writes an Event log line.
    @Test func sampleDataAnswersSlackCalls() async {
        let rig = SampleRig(asks: [.slackRead], data: slackSample)
        let channel: WireValue = .string("C0123ABCD")
        await expectEqual(rig.call("slack.channels"), .value(.array([general.wire])))
        await expectEqual(rig.call("slack.history", ["channel": channel]), page([parent, older]))
        await expectEqual(
            rig.call("slack.history", ["channel": channel, "limit": .number(1)]),
            page([parent]))
        await expectEqual(
            rig.call("slack.thread", ["channel": channel, "ts": .string(parent.ts)]),
            page([parent, reply]))
        await expectEqual(
            rig.call("slack.user", ["id": .string("U0123ABCD")]),
            .value(.object(["id": .string("U0123ABCD"), "name": .string("user-a")])))
        await expectEqual(rig.call("slack.user", ["id": .string("W0123ABCD")]), .value(.null))
        // A thread the file doesn't hold has no answer, and neither does any Slack call when
        // the file gives none.
        let missing = CallRefusal.noSampleData.outcome
        await expectEqual(
            rig.call("slack.thread", ["channel": channel, "ts": .string(older.ts)]),
            missing)
        let empty = SampleRig(asks: [.slackRead], data: SampleData(slackChannels: [general]))
        await expectEqual(empty.call("slack.history", ["channel": channel]), missing)
        await expectEqual(empty.call("slack.user", ["id": .string("U0123ABCD")]), missing)
        await expectEqual(SampleRig(asks: [.slackRead]).call("slack.channels"), missing)
        #expect(rig.log.values.isEmpty)
        // A manifest that doesn't ask for slack-read is refused, as the real router would.
        let quiet = SampleRig(asks: [], data: slackSample)
        await expectEqual(quiet.call("slack.channels"), CallRefusal.notAllowed.outcome)
    }

    // The sample's slack.channels are the chosen ones: a channel it doesn't list is refused
    // channel-not-chosen, as one the user hadn't ticked would be, and with no slack.channels in
    // the file no channel is chosen.
    @Test func aChannelNotInTheSampleIsNotChosen() async {
        let rig = SampleRig(asks: [.slackRead], data: slackSample)
        let other: WireValue = .string("C0123WXYZ")
        let notChosen = CallRefusal.channelNotChosen.outcome
        await expectEqual(rig.call("slack.history", ["channel": other]), notChosen)
        let thread: [String: WireValue] = ["channel": other, "ts": .string(parent.ts)]
        await expectEqual(rig.call("slack.thread", thread), notChosen)
        let unlisted = SampleRig(
            asks: [.slackRead], data: SampleData(slackHistory: ["C0123ABCD": [parent]]))
        let history: [String: WireValue] = ["channel": .string("C0123ABCD")]
        await expectEqual(unlisted.call("slack.history", history), notChosen)
    }

    // A direct or a group message's id has a channel's form, but no user could have chosen one, so
    // a file that lists one gets what a real run would: it isn't in the list and isn't read.
    @Test(arguments: ["D0123ABCD", "G0123ABCD"])
    func aDirectMessageInTheSampleIsNotChosen(id: String) async {
        let data = SampleData(
            slackChannels: [general, SlackChannel(id: id, name: "direct")],
            slackHistory: [id: [parent]],
            slackThreads: [SampleData.threadKey(channel: id, ts: parent.ts): [parent, reply]])
        let rig = SampleRig(asks: [.slackRead], data: data)
        let notChosen = CallRefusal.channelNotChosen.outcome
        await expectEqual(rig.call("slack.channels"), .value(.array([general.wire])))
        await expectEqual(rig.call("slack.history", ["channel": .string(id)]), notChosen)
        let thread: [String: WireValue] = ["channel": .string(id), "ts": .string(parent.ts)]
        await expectEqual(rig.call("slack.thread", thread), notChosen)
    }
}
