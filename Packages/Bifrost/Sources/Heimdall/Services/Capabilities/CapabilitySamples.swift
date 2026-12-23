extension CapabilityServices {
    // What a dev module's calls reach while Use sample data is on: the answers in its sample file
    // and a storage in memory that starts from the file's, and nothing else. No sample holds a
    // link to Bifrost's sessions, usage, services, jobs, notifications, Discuss or Slack, so
    // nothing a sample run asks can come from a real service, and a notification or a Discuss
    // request only goes to the Event log. Its Slack reads write no Event log line, and a page was
    // never read from Slack, so its fetchedAt is null. The clock and limits time the wait between
    // two Discuss requests, as the desk's do. What the run may call is the sample policy's to say.
    // It's main-actor, as the storage in memory is.
    @MainActor
    package static func samples(
        data: SampleData, limits: CallLimits, clock: any Clock<Duration>,
        log: @escaping @Sendable (String) -> Void
    ) -> CapabilityServices {
        CapabilityServices(
            storage: StorageSamples(SampleStorage(data.storage, limits: limits)),
            notify: NotifySamples(log: log),
            bifrostData: BifrostDataSamples(
                sessions: data.sessions, usage: data.usage, serviceStatus: data.serviceStatus),
            jobs: JobsSamples(text: data.jobText, json: data.jobJSON),
            discuss: DiscussSamples(clock: clock, wait: limits.discussCooldown, log: log),
            slack: SlackSamples(
                channels: data.chosenChannels, history: data.slackHistory,
                threads: data.slackThreads, users: data.slackUsers),
            links: LinksSamples())
    }
}
