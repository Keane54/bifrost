import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The Event log lines of Permissive reads and links, at most one a minute for each module, part
// and target, on a clock the test gives as a Duration.

private let module = "example-owner.demo-module"
private let channel = "C0123ABCD"

@Suite("Permissive log")
struct PermissiveLogTests {
    // The same module, part and target 30 s apart log once and 61 s apart twice, while another
    // target, another part and another module each log at once.
    @Test func eachPermissiveCallLogsOnceAMinute() {
        var log = PermissiveLog()
        func line(
            _ part: PermissivePart, _ target: String, at seconds: Int, by who: String = module
        ) -> String? {
            log.line(module: who, part: part, target: target, at: .seconds(seconds))
        }
        let read = "\(module): read Slack channel \(channel)."
        expectEqual(line(.history, channel, at: 0), read)
        #expect(line(.history, channel, at: 30) == nil)
        #expect(line(.history, channel, at: 59) == nil)
        expectEqual(line(.history, channel, at: 61), read)
        #expect(line(.history, channel, at: 91) == nil)
        expectEqual(line(.history, "C0123WXYZ", at: 91), "\(module): read Slack channel C0123WXYZ.")
        expectEqual(line(.channels, "", at: 91), "\(module): listed its Slack channels.")
        expectEqual(
            line(.history, channel, at: 91, by: "other"), "other: read Slack channel \(channel).")
        expectEqual(line(.history, channel, at: 121), read)
    }

    // R4: a thread's ts and a user's id are the module's to pick, so those two log once a minute
    // for each module whatever they name, and a module asking for a new one every time can't
    // fill the log. A thread's line names the channel of the first one in that minute, and a
    // user lookup's names no one (user decision, 2026-12-10).
    @Test func threadsAndUsersLogOnceAMinuteWhateverTheyName() {
        var log = PermissiveLog()
        var lines: [String] = []
        for index in 0..<1_000 {
            let at = Duration.seconds(index / 20)
            let user = String(format: "U%09d", index)
            if let line = log.line(module: module, part: .user, target: user, at: at) {
                lines.append(line)
            }
            let other = String(format: "C%09d", index)
            if let line = log.line(module: module, part: .thread, target: other, at: at) {
                lines.append(line)
            }
        }
        expectEqual(
            lines,
            [
                "\(module): looked up Slack users.",
                "\(module): read a Slack thread in C000000000.",
            ])
        expectEqual(
            log.line(module: module, part: .user, target: "U0123ABCD", at: .seconds(60)),
            "\(module): looked up Slack users.")
    }

    // Each part has its line, naming its target, apart from a user lookup's, and nothing it read.
    @Test func eachPartHasItsLine() {
        let rows: [(PermissivePart, String, String)] = [
            (.history, channel, "read Slack channel C0123ABCD."),
            (.thread, channel, "read a Slack thread in C0123ABCD."),
            (.channels, "", "listed its Slack channels."),
            (.user, "U0123ABCD", "looked up Slack users."),
            (.linkOpened, "example.com", "opened a link to example.com."),
            (.linkAsked, "example.com", "asked to open a link to example.com."),
            (
                .linkRefused, "example.com",
                "a link to example.com wasn't opened, as it held what looks like a secret."
            ),
            (.slackLink, channel, "opened a Slack message in C0123ABCD."),
        ]
        for (part, target, text) in rows {
            var log = PermissiveLog()
            let line = log.line(module: "demo", part: part, target: target, at: .zero)
            expectEqual(line, "demo: \(text)")
        }
    }
}
