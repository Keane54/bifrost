import BifrostModuleHostCore
import Foundation

// Link opening behind links.json, which has no calls: a module's SourceLink block shows a link,
// and only the user's press of it gets here, straight from the hub and never through the module,
// so a module can't open anything without the user's own click. Everything is read again in the
// press's turn. A Slack message opens the link Heimdall builds from the workspace's own address,
// with no confirm. A web link needs open-links and goes through the link rule, with the hosts the
// user allowed that the manifest still names and every secret Bifrost holds: one that looks like
// it holds a token or key is refused, with Heimdall's notice when the desk is free, one to an
// allowed host opens straight away, and any other puts the confirm on the desk when it's free, as
// a DiscussButton's press does, so a press while the desk is busy asks nothing. The user's Open
// link in the confirm reads everything again. Each open, ask and refusal writes its line through
// the core's Permissive log, which keeps it to one a minute, an open once the browser has it.
@MainActor
package final class LinksService: LinksCalls {
    private let links: HeimdallLinks
    private let desk: HeimdallDesk
    private let slackLink: @MainActor (String, String, String?, ModuleEntry) -> URL?
    private let hosts: @MainActor (ModuleEntry) -> [String]?
    private let current: @MainActor (String) -> ModuleEntry?
    private let log: @MainActor (PermissivePart, String, String) -> Void
    // The links handed to the browser that haven't come back yet, by a number of their own, so
    // waitForBrowser can tell when each has written its line.
    private var browsing: [Int: Task<Void, Never>] = [:]
    private var browses = 0

    // slackLink gives the link to a Slack message by its channel, ts and thread, while the module
    // may open it: it holds slack-read, chose the channel and Slack's connected. hosts gives the
    // hosts whose links open straight away, the ones the user allowed that the manifest still
    // names, or nil while the module's web links are off: it doesn't hold open-links, it's being
    // removed or Bifrost is quitting. Both read the module's record as it is now, so a block that
    // asks canOpen redraws as it changes. current gives the module listed under an id while it may
    // still ask, and log writes a Permissive line by part, module and host or channel.
    package init(
        links: HeimdallLinks, desk: HeimdallDesk,
        slackLink: @escaping @MainActor (String, String, String?, ModuleEntry) -> URL?,
        hosts: @escaping @MainActor (ModuleEntry) -> [String]?,
        current: @escaping @MainActor (String) -> ModuleEntry?,
        log: @escaping @MainActor (PermissivePart, String, String) -> Void
    ) {
        self.links = links
        self.desk = desk
        self.slackLink = slackLink
        self.hosts = hosts
        self.current = current
        self.log = log
    }

    // True while a press of the module's SourceLink to the target would do anything, which the
    // hub hands the block so a dead link draws off: a Slack message the module may open, and a
    // web link while it holds open-links.
    package func canOpen(_ target: SourceLinkTarget, module: ModuleEntry) -> Bool {
        switch target {
        case .slack(let channel, let ts, let thread):
            slackLink(channel, ts, thread, module) != nil
        case .web:
            hosts(module) != nil
        }
    }

    // A press of the module's SourceLink, which opens the link, asks about it or refuses it.
    package func open(_ target: SourceLinkTarget, module: ModuleEntry) {
        let id = module.id
        switch target {
        case .slack(let channel, let ts, let thread):
            guard let url = slackLink(channel, ts, thread, module) else { return }
            browse(url) { [log] in log(.slackLink, id, channel) }
        case .web(let url):
            guard let allowed = hosts(module), let host = LinkRule.host(of: url) else { return }
            switch LinkRule.decide(url, allowed: allowed, secrets: links.secrets()) {
            case .open:
                browse(url) { [log] in log(.linkOpened, id, host) }
            case .ask:
                let ask = LinkAsk(
                    module: id, moduleName: module.manifest.name, source: module.source, url: url)
                if desk.confirmLink(ask, open: { [weak self] in self?.confirm($0) }) {
                    log(.linkAsked, id, host)
                }
            case .refused:
                refuse(host, module: module)
            }
        }
    }

    // The user's Open link in the confirm. The module may have been removed, lost open-links or
    // gone with Developer mode while the confirm showed, and a refresh may have brought Bifrost a
    // new secret, so it has to be listed and hold open-links still, and the rule runs again with
    // the secrets as they are now. A link the rule now refuses gets the notice.
    func confirm(_ ask: LinkAsk) {
        let id = ask.module
        guard let module = current(id), let allowed = hosts(module),
            let host = LinkRule.host(of: ask.url)
        else { return }
        switch LinkRule.decide(ask.url, allowed: allowed, secrets: links.secrets()) {
        case .open, .ask:
            browse(ask.url) { [log] in log(.linkOpened, id, host) }
        case .refused:
            refuse(host, module: module)
        }
    }

    // Waits until every link handed to the browser so far has come back from it, and written its
    // line when the browser took it.
    package func waitForBrowser() async {
        while let open = browsing.values.first { await open.value }
    }

    // Hands the link to the browser, and writes the Event log line once it has it.
    private func browse(_ url: URL, then logged: @escaping @MainActor () -> Void) {
        let open = links.openInBrowser
        browses += 1
        let number = browses
        browsing[number] = Task { [weak self] in
            if await open(url) { logged() }
            self?.browsing[number] = nil
        }
    }

    // A link that looked like it held a secret: its line, and the notice when the desk is free.
    private func refuse(_ host: String, module: ModuleEntry) {
        log(.linkRefused, module.id, host)
        _ = desk.refuseLink(moduleName: module.manifest.name)
    }
}
