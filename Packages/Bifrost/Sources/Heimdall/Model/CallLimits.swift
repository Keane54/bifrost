// The caps Heimdall keeps on a module's calls. Every module gets `standard`, and the fields are
// vars so a test can lower one. Text caps count UTF-16 units, as ModuleLimits' do, and a text
// cap with no range of its own is the most it can hold: a notification's body and a job's input
// can be empty, and every other text needs at least one unit.
package struct CallLimits: Sendable, Equatable {
    // Every call takes one from a bucket of callBurst that refills at callsPerSecond, so a flood
    // is refused with too-fast rather than queued.
    package var callBurst: Int
    package var callsPerSecond: Int
    // Storage sets and notifications have a bucket of their own as well. Notifications come back
    // one at a time, one every notifyRefill.
    package var setBurst: Int
    package var setsPerSecond: Int
    package var notifyBurst: Int
    package var notifyRefill: Duration
    // A module's storage holds up to storageBytes of encoded values under keys of storageKey
    // units. It waits storageWriteEvery before a write for each storageWriteStep bytes it holds,
    // up to storageWriteMost, so a full storage isn't rewritten with a full sync every second.
    package var storageBytes: Int
    package var storageKey: ClosedRange<Int>
    package var storageWriteEvery: Duration
    package var storageWriteStep: Int
    package var storageWriteMost: Duration
    // A notification's title, on one line, and its body, where LF can go.
    package var notifyTitle: Int
    package var notifyBody: Int
    // A job's prompt and input, measured once they're cleaned. Both fit inside the host's 32 KiB
    // cap on a call's args, which still comes first.
    package var jobPrompt: Int
    package var jobInput: Int
    // The jobs a module can start in a day, unless its manifest suggests a cap in dailyCapRange
    // or the user sets one.
    package var dailyCap: Int
    package var dailyCapRange: ClosedRange<Int>
    // The jobs every module together can start in a day, unless the user sets a cap in
    // dailyCapInAllRange, so the day's use has a ceiling however many modules are installed.
    package var dailyCapInAll: Int
    package var dailyCapInAllRange: ClosedRange<Int>
    // How many jobs can run at once, for one module and in all, how long one can wait for its
    // turn and then run, and the most stdout it can give.
    package var jobsPerModule: Int
    // The places for running jobs, not heimdall.json's jobsInAll, which is the day's count.
    package var jobsInAll: Int
    package var jobWait: Duration
    package var jobRun: Duration
    package var jobOutputBytes: Int
    // A Discuss request's title, on one line, and up to discussCards cards, each with a label on
    // one line and a text where LF and tab can go.
    package var discussTitle: Int
    package var discussCards: Int
    package var discussLabel: Int
    package var discussText: Int
    // A module whose request was cancelled waits discussCooldown before it can ask again, twice
    // that after a second cancel in a row and so on up to discussCooldownMost, until the user
    // starts a session from one. Bifrost remembers the newest discussSessions ids of the sessions
    // Discuss started, so it never lists them, and each start records two, its short id and its
    // row id.
    package var discussCooldown: Duration
    package var discussCooldownMost: Duration
    package var discussSessions: Int
    // How many messages slack.history can ask for, and how many it gets when it leaves limit out.
    package var slackHistory: ClosedRange<Int>
    package var slackHistoryDefault: Int

    package static let standard = CallLimits(
        callBurst: 100, callsPerSecond: 100, setBurst: 10, setsPerSecond: 10, notifyBurst: 10,
        notifyRefill: .seconds(6), storageBytes: 1_048_576, storageKey: 1...64,
        storageWriteEvery: .seconds(1), storageWriteStep: 65_536,
        storageWriteMost: .seconds(16), notifyTitle: 80, notifyBody: 300, jobPrompt: 8_000,
        jobInput: 24_000, dailyCap: 50, dailyCapRange: 1...500, dailyCapInAll: 200,
        dailyCapInAllRange: 1...1_000, jobsPerModule: 1, jobsInAll: 2, jobWait: .seconds(600),
        jobRun: .seconds(120), jobOutputBytes: 1_048_576,
        discussTitle: 80, discussCards: 8, discussLabel: 40, discussText: 4_000,
        discussCooldown: .seconds(5), discussCooldownMost: .seconds(300), discussSessions: 1_000,
        slackHistory: 1...50, slackHistoryDefault: 30)
}
