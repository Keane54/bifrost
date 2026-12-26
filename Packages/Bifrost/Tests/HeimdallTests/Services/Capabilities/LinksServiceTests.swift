import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Link opening's own service over a desk of its own and the fake links HeimdallCoreTests uses,
// whose browser writes down each link it's handed. The test holds the module's switches, which
// the service reads as the core reads them from the record, and writes down each Permissive line.
// Nothing here opens a browser.

// The module's open-links and slack-read switches in Settings, and whether it's still listed.
@MainActor
private final class Switches {
    var openLinks = true
    var slackRead = true
    var listed = true
}

// A module that reads Slack and opens links, with example.com allowed straight away.
private func demoEntry() -> ModuleEntry {
    let manifest = ModuleManifest(
        id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")],
        permissions: [
            PermissionRequest(permission: .slackRead, reason: "To read the team."),
            PermissionRequest(
                permission: .openLinks, reason: "To show where it came from.",
                hosts: ["example.com"]),
        ])
    return ModuleEntry(
        manifest: manifest, folder: "", codeSha256: "", manifestSha256: nil, origin: .dev)
}

// The service over a desk that starts no session. A Slack message's link is built from the
// example workspace's address while slack-read is on, and example.com opens straight away while
// open-links is.
@MainActor
private final class Rig {
    let calls = LinkCalls()
    let switches = Switches()
    private(set) var lines: [String] = []
    let desk: HeimdallDesk
    private(set) var service: LinksService!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: ManualClock(), roots: { [] },
            startSession: { _, _ in .success("row-1") }, recordSession: { _ in }, open: {},
            close: {})
        let switches = switches
        service = LinksService(
            links: calls.links, desk: desk,
            slackLink: { channel, ts, thread, _ in
                guard switches.slackRead else { return nil }
                return LinkRule.slackURL(
                    teamURL: SlackFixtures.teamURL, channel: channel, ts: ts, thread: thread)
            },
            hosts: { _ in switches.openLinks ? ["example.com"] : nil },
            current: { id in switches.listed && id == "demo" ? demoEntry() : nil },
            log: { [unowned self] part, module, target in
                lines.append("\(module): \(part.line(target))")
            })
    }

    // The link confirm the desk shows, if it shows one.
    var asked: LinkAsk? {
        guard case .link(let ask)? = desk.current?.kind else { return nil }
        return ask
    }
}

// The Event log lines about links, in order.
private func linkLines(_ lines: Recorder<String>) -> [String] {
    lines.values.filter { $0.contains("link to") }
}

@MainActor
@Suite("Links service", .testTimeLimit, .waitsForCleanup)
struct LinksServiceTests {
    // A press after the module's switch went off, while its link may still be drawn on, opens
    // nothing, asks nothing and writes no line, whether it's a web link to an allowed host, to any
    // other host or holding a token, or a Slack message, as the press reads the switch again in
    // its own turn. Back on, the same presses open, ask and refuse, so it's only the switch that
    // kept them shut.
    @Test func aSwitchTurnedOffBeforeThePressOpensNothing() async throws {
        let rig = Rig()
        let entry = demoEntry()
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let allowed = try #require(LinkRule.web("https://example.com/a"))
        let other = try #require(LinkRule.web("https://other.example/b"))
        let held = try #require(LinkRule.web("https://example.com/?t=\(token)"))
        let message = SourceLinkTarget.slack(
            channel: SlackFixtures.channel, ts: SlackFixtures.ts(5), thread: nil)
        let targets: [SourceLinkTarget] = [.web(allowed), .web(other), .web(held), message]
        for target in targets {
            #expect(rig.service.canOpen(target, module: entry), "\(target)")
        }

        rig.switches.openLinks = false
        rig.switches.slackRead = false
        for target in targets {
            #expect(!rig.service.canOpen(target, module: entry), "\(target)")
            rig.service.open(target, module: entry)
        }
        await rig.service.waitForBrowser()
        #expect(rig.desk.current == nil)
        #expect(rig.calls.opened.values.isEmpty)
        #expect(rig.lines.isEmpty)

        rig.switches.openLinks = true
        rig.switches.slackRead = true
        rig.service.open(.web(allowed), module: entry)
        rig.service.open(message, module: entry)
        rig.service.open(.web(other), module: entry)
        expectEqual(rig.asked?.url, other)
        rig.desk.answerLink(false, item: try #require(rig.desk.current?.id))
        rig.service.open(.web(held), module: entry)
        expectEqual(rig.desk.current?.kind, .linkRefused(moduleName: "Demo"))
        await rig.service.waitForBrowser()
        let stamp = SlackFixtures.ts(5).filter { $0 != "." }
        expectEqual(
            rig.calls.opened.values.map(\.absoluteString),
            [
                "https://example.com/a",
                "\(SlackFixtures.teamURL)archives/\(SlackFixtures.channel)/p\(stamp)",
            ])
        // Sorted rather than a set, so a line written twice fails.
        expectEqual(
            rig.lines.sorted(),
            [
                "demo: opened a link to example.com.",
                "demo: opened a Slack message in \(SlackFixtures.channel).",
                "demo: asked to open a link to other.example.",
                "demo: a link to example.com wasn't opened, as it held what looks like a "
                    + "secret.",
            ].sorted())
    }

    // The user's Open link in a confirm that went up while the module held open-links opens
    // nothing and writes no line once the switch has gone off or the module's no longer listed,
    // as the confirm reads both again. With neither, the same answer opens the link.
    @Test func aConfirmAnsweredAfterTheSwitchWentOffOpensNothing() async throws {
        let entry = demoEntry()
        let link = try #require(LinkRule.web("https://other.example/b"))
        let asked = "demo: asked to open a link to other.example."
        let changes: [(name: String, change: @MainActor (Switches) -> Void)] = [
            ("nothing", { _ in }), ("open-links off", { $0.openLinks = false }),
            ("removed", { $0.listed = false }),
        ]
        for (name, change) in changes {
            let rig = Rig()
            rig.service.open(.web(link), module: entry)
            expectEqual(
                rig.asked,
                LinkAsk(module: "demo", moduleName: "Demo", source: entry.source, url: link))
            change(rig.switches)
            rig.desk.answerLink(true, item: try #require(rig.desk.current?.id))
            await rig.service.waitForBrowser()
            #expect(rig.desk.current == nil, "\(name)")
            if name == "nothing" {
                expectEqual(rig.calls.opened.values, [link])
                expectEqual(rig.lines, [asked, "demo: opened a link to other.example."])
            } else {
                #expect(rig.calls.opened.values.isEmpty, "\(name)")
                expectEqual(rig.lines, [asked], "\(name)")
            }
        }
    }

    // MARK: Through the core

    // A web link to a host the user allowed opens straight away, a plain name only itself and a
    // wildcard what's under it, with its Event log line once the browser has it, and nothing goes
    // on the desk.
    @Test(.tags(.realProcess)) func anAllowedHostOpensStraightAway() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com", "*.example.org"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let links = try ["https://example.com/a", "https://docs.example.org/b"].map {
            try #require(LinkRule.web($0))
        }
        for link in links {
            #expect(rig.core.linksService.canOpen(.web(link), module: demo))
            rig.core.linksService.open(.web(link), module: demo)
        }
        #expect(await waitUntil { rig.links.opened.values.count == 2 })
        expectEqual(rig.links.opened.values, links)
        #expect(rig.core.desk.current == nil)
        #expect(
            await waitUntil {
                linkLines(rig.lines).sorted() == [
                    "demo: opened a link to docs.example.org.",
                    "demo: opened a link to example.com.",
                ]
            })
    }

    // Any other host puts the confirm on the desk with the whole link and nothing opens until the
    // user's Open link, which opens exactly that link. So does a module whose open-links names no
    // host, and a wildcard's own domain.
    @Test(.tags(.realProcess)) func anyOtherHostAsks() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["*.example.org"])
        let bare = rig.module("bare", asks: [.openLinks])
        rig.list(demo, bare)
        #expect(await rig.allow(demo))
        #expect(await rig.allow(bare))
        var opened: [URL] = []
        for (module, text) in [(demo, "https://example.org/a?b=c"), (bare, "https://example.com/")]
        {
            let link = try #require(LinkRule.web(text))
            rig.core.linksService.open(.web(link), module: module)
            let want = LinkAsk(
                module: module.id, moduleName: "Demo", source: module.source, url: link)
            expectEqual(rig.core.desk.current?.kind, .link(want))
            expectEqual(rig.links.opened.values, opened)
            rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
            opened.append(link)
            #expect(await waitUntil { rig.links.opened.values == opened })
            #expect(rig.core.desk.current == nil)
        }
    }

    // Cancel, or a close of the panel, opens nothing.
    @Test(.tags(.realProcess)) func cancelOpensNothing() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let link = try #require(LinkRule.web("https://example.com/"))
        rig.core.linksService.open(.web(link), module: demo)
        rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
        rig.core.linksService.open(.web(link), module: demo)
        #expect(rig.core.desk.current != nil)
        rig.core.desk.panelClosed()
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.links.seen.values.contains("openInBrowser"))
    }

    // A module without open-links, or with it turned off, has its web links off: a press puts
    // nothing on the desk, opens nothing and writes no line, and turning it off takes a confirm
    // that's showing off the desk (R11).
    @Test(.tags(.realProcess)) func withoutOpenLinksAWebLinkIsOff() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let quiet = rig.module("quiet", asks: [.notify])
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(quiet, demo)
        #expect(await rig.allow(quiet))
        #expect(await rig.allow(demo))
        let allowed = try #require(LinkRule.web("https://example.com/"))
        let other = try #require(LinkRule.web("https://other.example/"))
        #expect(!rig.core.linksService.canOpen(.web(other), module: quiet))
        rig.core.linksService.open(.web(other), module: quiet)
        #expect(rig.core.desk.current == nil)

        rig.core.linksService.open(.web(other), module: demo)
        #expect(rig.core.desk.current != nil)
        rig.core.setPermission(.openLinks, on: false, module: "demo")
        #expect(rig.core.desk.current == nil)
        #expect(!rig.core.linksService.canOpen(.web(allowed), module: demo))
        rig.core.linksService.open(.web(allowed), module: demo)
        rig.core.linksService.open(.web(other), module: demo)
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        expectEqual(linkLines(rig.lines), ["demo: asked to open a link to other.example."])
    }

    // A Reload whose manifest no longer asks for open-links takes the module's waiting link
    // confirm off the desk, so an Open link pressed on it afterwards opens nothing.
    @Test(.tags(.realProcess)) func allowDropsAWaitingLinkConfirm() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        rig.core.linksService.open(
            .web(try #require(LinkRule.web("https://example.com/"))), module: demo)
        let confirm = try #require(rig.core.desk.current)
        let other = Task {
            await rig.core.desk.ask(
                ApprovalRequest(
                    module: "other", name: "Other", source: "/tmp/other", tier: .standard,
                    permissions: [PermissionRequest(permission: .notify, reason: "To say.")],
                    new: [.notify], kind: .load))
        }
        #expect(await waitUntil { rig.core.desk.held == 2 })
        let narrower = rig.module("demo", asks: [.notify])
        rig.list(narrower)
        rig.core.allow(narrower)
        #expect(rig.core.desk.current?.id != confirm.id)
        expectEqual(rig.core.desk.held, 1)
        rig.core.desk.answerLink(true, item: confirm.id)
        rig.core.desk.answer(false, item: try #require(rig.core.desk.current?.id))
        await expectEqual(ended(other), false)
        await rig.core.linksService.waitForBrowser()
        #expect(rig.links.opened.values.isEmpty)
        #expect(!rig.core.record("demo").grants.allowed.contains(.openLinks))
    }

    // A link holding a token of a known form or one of Bifrost's own secrets is refused, even to
    // an allowed host: Heimdall's notice says so when the desk is free, and the Event log names
    // the host only.
    @Test(.tags(.realProcess)) func aLinkHoldingATokenIsRefused() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let own = "bifrost-own-secret-4815"
        rig.links.secretList.set([own])
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        for text in ["https://example.com/?t=\(token)", "https://example.com/?k=\(own)"] {
            rig.core.linksService.open(.web(try #require(LinkRule.web(text))), module: demo)
            expectEqual(rig.core.desk.current?.kind, .linkRefused(moduleName: "Demo"))
            rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        }
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        expectEqual(
            linkLines(rig.lines),
            [
                "demo: a link to example.com wasn't opened, as it held what looks like a secret."
            ])
        #expect(rig.lines.values.allSatisfy { !$0.contains(token) && !$0.contains(own) })
    }

    // R12: Open link runs the rule again with the secrets as they are now, and needs the module
    // still listed with open-links, so a secret that came in while the confirm showed is refused
    // and a module removed meanwhile opens nothing.
    @Test(.tags(.realProcess)) func openLinkChecksAgain() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let link = try #require(LinkRule.web("https://example.com/?k=bifrost-new-secret-1"))
        rig.core.linksService.open(.web(link), module: demo)
        rig.links.secretList.set(["bifrost-new-secret-1"])
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        expectEqual(rig.core.desk.current?.kind, .linkRefused(moduleName: "Demo"))
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))

        rig.links.secretList.set([])
        rig.core.linksService.open(.web(link), module: demo)
        rig.core.lists.list([])
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        #expect(rig.core.desk.current == nil)
        await rig.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
    }

    // A press while the desk shows anything else asks nothing, opens nothing and writes no line,
    // as a DiscussButton's press does, while a link to an allowed host still opens.
    @Test(.tags(.realProcess)) func aPressWhileTheDeskIsBusyAsksNothing() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let other = ApprovalRequest(
            module: "other", name: "Other", source: "/tmp/other", tier: .standard,
            permissions: [PermissionRequest(permission: .notify, reason: "To say.")],
            new: [.notify], kind: .load)
        let waiting = Task { await rig.core.desk.ask(other) }
        #expect(await waitUntil { rig.core.desk.current != nil })
        let busy = try #require(rig.core.desk.current)
        rig.core.linksService.open(
            .web(try #require(LinkRule.web("https://other.example/"))), module: demo)
        expectEqual(rig.core.desk.current, busy)
        expectEqual(rig.core.desk.held, 1)
        let allowed = try #require(LinkRule.web("https://example.com/"))
        rig.core.linksService.open(.web(allowed), module: demo)
        #expect(await waitUntil { rig.links.opened.values == [allowed] })
        #expect(await waitUntil { linkLines(rig.lines) == ["demo: opened a link to example.com."] })
        rig.core.desk.answer(false, item: busy.id)
        await expectEqual(ended(waiting), false)
    }

    // A link to a Slack message opens straight away, built by Heimdall from the workspace's own
    // address, with the thread for a reply, and writes its line naming the channel.
    @Test(.tags(.realProcess)) func aSlackLinkIsBuiltByHeimdall() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let (channel, ts) = (SlackFixtures.channel, SlackFixtures.ts)
        let message = SourceLinkTarget.slack(channel: channel, ts: ts(5), thread: nil)
        let reply = SourceLinkTarget.slack(channel: channel, ts: ts(6), thread: ts(5))
        #expect(bed.core.linksService.canOpen(message, module: bed.demo))
        bed.core.linksService.open(message, module: bed.demo)
        bed.core.linksService.open(reply, module: bed.demo)
        #expect(await waitUntil { rig.links.opened.values.count == 2 })
        let stamp = { (n: Int) in ts(n).filter { $0 != "." } }
        expectEqual(
            rig.links.opened.values.map(\.absoluteString),
            [
                "\(SlackFixtures.teamURL)archives/\(channel)/p\(stamp(5))",
                "\(SlackFixtures.teamURL)archives/\(channel)/p\(stamp(6))"
                    + "?thread_ts=\(ts(5))&cid=\(channel)",
            ])
        #expect(bed.core.desk.current == nil)
        let line = "demo: opened a Slack message in \(channel)."
        #expect(await waitUntil { bed.lines.values.contains(line) })
        await bed.stop()
    }

    // A Slack message in a channel the user didn't choose for the module does nothing.
    @Test(.tags(.realProcess)) func aSlackLinkForAChannelNotChosenDoesNothing() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let link = SourceLinkTarget.slack(
            channel: SlackFixtures.otherChannel, ts: SlackFixtures.ts(5), thread: nil)
        #expect(!bed.core.linksService.canOpen(link, module: bed.demo))
        bed.core.linksService.open(link, module: bed.demo)
        await bed.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        #expect(bed.core.desk.current == nil)
        await bed.stop()
    }

    // With slack-read off, or from the start of a Disconnect, a Slack message does nothing, and
    // once both are back it opens again.
    @Test(.tags(.realProcess)) func aSlackLinkWithSlackReadOffDoesNothing() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let link = SourceLinkTarget.slack(
            channel: SlackFixtures.channel, ts: SlackFixtures.ts(5), thread: nil)
        bed.core.setPermission(.slackRead, on: false, module: "demo")
        #expect(!bed.core.linksService.canOpen(link, module: bed.demo))
        bed.core.linksService.open(link, module: bed.demo)
        let turnOn = bed.core.setPermission(.slackRead, on: true, module: "demo")
        #expect(await waitUntil { bed.core.desk.current != nil })
        bed.core.desk.answer(true, item: try #require(bed.core.desk.current?.id))
        await turnOn.value
        #expect(bed.core.linksService.canOpen(link, module: bed.demo))

        await bed.account.onDisconnect()
        #expect(!bed.core.linksService.canOpen(link, module: bed.demo))
        bed.core.linksService.open(link, module: bed.demo)
        await bed.core.waitForWrites()
        #expect(rig.links.opened.values.isEmpty)
        bed.account.onConnect()
        bed.core.linksService.open(link, module: bed.demo)
        #expect(await waitUntil { rig.links.opened.values.count == 1 })
        await bed.stop()
    }

    // Each open, ask and refusal writes its Event log line, once a minute at most for the same
    // module, part and host, and an open that the browser turns down writes none. The test waits
    // for each open to come back from the fake browser, so the turned-down one has had its
    // chance to write a line before the check, and the open after it, a minute on, shows the
    // minute's limit isn't what kept it out.
    @Test(.tags(.realProcess)) func eachOpenAskAndRefusalIsLogged() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let open = try #require(LinkRule.web("https://example.com/a"))
        let ask = try #require(LinkRule.web("https://other.example/b"))
        let refused = try #require(LinkRule.web("https://example.com/?t=\(token)"))
        for _ in 0..<2 {
            rig.core.linksService.open(.web(open), module: demo)
            rig.core.linksService.open(.web(ask), module: demo)
            rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
            rig.core.linksService.open(.web(refused), module: demo)
            rig.core.desk.answerLink(false, item: try #require(rig.core.desk.current?.id))
        }
        await rig.core.linksService.waitForBrowser()
        expectEqual(rig.links.opened.values.count, 2)
        // The ask and the refusal write theirs in the press's turn, and the open once the
        // browser has it.
        let lines = [
            "demo: asked to open a link to other.example.",
            "demo: a link to example.com wasn't opened, as it held what looks like a secret.",
            "demo: opened a link to example.com.",
        ]
        expectEqual(linkLines(rig.lines), lines)
        rig.clock.advance(by: .seconds(61))
        rig.links.browserOpens = false
        rig.core.linksService.open(.web(open), module: demo)
        await rig.core.linksService.waitForBrowser()
        expectEqual(rig.links.opened.values.count, 3)
        expectEqual(linkLines(rig.lines), lines)
        rig.links.browserOpens = true
        rig.core.linksService.open(.web(open), module: demo)
        await rig.core.linksService.waitForBrowser()
        expectEqual(linkLines(rig.lines), lines + ["demo: opened a link to example.com."])
    }

    // The core's closures read its own state in the press's turn, so a module being removed opens
    // no link, even once an Allow has given it open-links and its hosts again before the forget
    // ends, as an install's Allow comes straight after its forget, and once Bifrost is quitting
    // nothing opens either. Neither puts anything on the desk or writes a line.
    @Test(.tags(.realProcess)) func aModuleBeingRemovedOrAQuitOpensNoLink() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let allowed = try #require(LinkRule.web("https://example.com/"))
        let other = try #require(LinkRule.web("https://other.example/"))
        let links = rig.core.linksService
        let forget = rig.core.startForget("demo")
        rig.core.allow(demo)
        expectEqual(rig.core.record("demo").allowedHosts(in: demo.manifest), ["example.com"])
        #expect(!links.canOpen(.web(allowed), module: demo))
        #expect(!links.canOpen(.web(other), module: demo))
        links.open(.web(allowed), module: demo)
        links.open(.web(other), module: demo)
        #expect(rig.core.desk.current == nil)
        await ended(forget)
        #expect(await waitUntil { links.canOpen(.web(allowed), module: demo) })

        rig.core.stopAll()
        #expect(!links.canOpen(.web(allowed), module: demo))
        #expect(!links.canOpen(.web(other), module: demo))
        links.open(.web(allowed), module: demo)
        links.open(.web(other), module: demo)
        #expect(rig.core.desk.current == nil)
        await links.waitForBrowser()
        #expect(rig.links.opened.values.isEmpty)
        #expect(linkLines(rig.lines).isEmpty)
    }

    // Once Bifrost is quitting a Slack message opens nothing either, though the module still
    // holds slack-read, chose the channel and Slack's still connected.
    @Test(.tags(.realProcess)) func aSlackLinkOpensNothingOnceBifrostIsQuitting() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let bed = try await SlackBed(rig)
        let link = SourceLinkTarget.slack(
            channel: SlackFixtures.channel, ts: SlackFixtures.ts(5), thread: nil)
        let links = bed.core.linksService
        #expect(links.canOpen(link, module: bed.demo))
        bed.core.stopAll()
        #expect(bed.core.isSlackConnected)
        #expect(!links.canOpen(link, module: bed.demo))
        links.open(link, module: bed.demo)
        await links.waitForBrowser()
        #expect(rig.links.opened.values.isEmpty)
        await bed.stop()
    }

    // Open link in the confirm needs the module able to ask as well as listed, so one answered
    // while it can't, as a dev module can't once Developer mode is off, opens nothing, and the
    // same answer opens the link once it can again.
    @Test(.tags(.realProcess)) func anOpenLinkWhileTheModuleCantAskOpensNothing() async throws {
        try TestSandbox.require()
        let rig = try CoreRig()
        defer { rig.remove() }
        let demo = rig.module("demo", asks: [.openLinks], hosts: ["example.com"])
        rig.list(demo)
        #expect(await rig.allow(demo))
        let other = try #require(LinkRule.web("https://other.example/"))
        let links = rig.core.linksService
        links.open(.web(other), module: demo)
        rig.core.lists.developerOn = false
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        #expect(rig.core.desk.current == nil)
        await links.waitForBrowser()
        #expect(rig.links.opened.values.isEmpty)

        rig.core.lists.developerOn = true
        links.open(.web(other), module: demo)
        rig.core.desk.answerLink(true, item: try #require(rig.core.desk.current?.id))
        #expect(await waitUntil { rig.links.opened.values == [other] })
    }
}
