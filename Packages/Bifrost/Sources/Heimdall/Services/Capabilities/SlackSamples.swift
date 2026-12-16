import BifrostModuleHostCore

// A sample mode run's answers to slack.json's calls, from the module's sample-data.json. The
// channels the file's slack.channels lists are the ones the module counts as having chosen, which
// the router checks before a call gets here, so slack.channels gives them all. A channel's page
// is its newest limit messages and a thread's is its parent and replies, each under its own key,
// a page was never read from Slack, so its fetchedAt is null and it's never pending, and the
// generated serve cuts it to fit the host's line as a real page is. A user the file doesn't name
// is null, as one Slack doesn't know is. A call the file has no answer for is no-sample-data, and
// no read writes an Event log line.
@MainActor
package final class SlackSamples: SlackCalls {
    private let channelList: [SlackChannel]?
    private let historyPages: [String: [SlackMessage]]?
    private let threadPages: [String: [SlackMessage]]?
    private let userNames: [String: String]?

    // The file's answers as SampleData read them, each nil when the file gives none. Nonisolated,
    // so a sample run's services, which aren't made on the main actor, can make it.
    package nonisolated init(
        channels: [SlackChannel]?, history: [String: [SlackMessage]]?,
        threads: [String: [SlackMessage]]?, users: [String: String]?
    ) {
        channelList = channels
        historyPages = history
        threadPages = threads
        userNames = users
    }

    package func channels(for module: CallingModule) async -> Result<[SlackChannel], CallRefusal> {
        guard let channelList else { return .failure(.noSampleData) }
        return .success(channelList)
    }

    package func history(channel: String, limit: Int, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        guard let messages = historyPages?[channel] else { return .failure(.noSampleData) }
        return .success(Self.page(Array(messages.prefix(limit))))
    }

    package func thread(channel: String, ts: String, for module: CallingModule) async
        -> Result<SlackPage, CallRefusal>
    {
        let key = SampleData.threadKey(channel: channel, ts: ts)
        guard let messages = threadPages?[key] else { return .failure(.noSampleData) }
        return .success(Self.page(messages))
    }

    package func user(id: String, for module: CallingModule) async
        -> Result<SlackUser?, CallRefusal>
    {
        guard let userNames else { return .failure(.noSampleData) }
        return .success(userNames[id].map { SlackUser(id: id, name: $0) })
    }

    private static func page(_ messages: [SlackMessage]) -> SlackPage {
        SlackPage(messages: messages, fetchedAt: nil, pending: false)
    }
}
