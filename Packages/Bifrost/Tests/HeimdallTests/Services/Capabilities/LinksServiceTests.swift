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

@MainActor
@Suite("Links service", .testTimeLimit)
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
        #expect(rig.asked?.url == other)
        rig.desk.answerLink(false, item: try #require(rig.desk.current?.id))
        rig.service.open(.web(held), module: entry)
        #expect(rig.desk.current?.kind == .linkRefused(moduleName: "Demo"))
        await rig.service.waitForBrowser()
        let stamp = SlackFixtures.ts(5).filter { $0 != "." }
        #expect(
            rig.calls.opened.values.map(\.absoluteString) == [
                "https://example.com/a",
                "\(SlackFixtures.teamURL)archives/\(SlackFixtures.channel)/p\(stamp)",
            ])
        // Sorted rather than a set, so a line written twice fails.
        #expect(
            rig.lines.sorted()
                == [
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
            #expect(
                rig.asked
                    == LinkAsk(module: "demo", moduleName: "Demo", source: entry.source, url: link))
            change(rig.switches)
            rig.desk.answerLink(true, item: try #require(rig.desk.current?.id))
            await rig.service.waitForBrowser()
            #expect(rig.desk.current == nil, "\(name)")
            if name == "nothing" {
                #expect(rig.calls.opened.values == [link])
                #expect(rig.lines == [asked, "demo: opened a link to other.example."])
            } else {
                #expect(rig.calls.opened.values.isEmpty, "\(name)")
                #expect(rig.lines == [asked], "\(name)")
            }
        }
    }
}
