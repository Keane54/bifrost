// Notifications from modules behind notify.json's call. One goes out with the module's name in
// front of its title, and only while Settings has Notifications on, and the module gets null
// either way, as it does when it's gone off or lost notify meanwhile. The grant is read in the
// same main-actor turn as the notification goes, so a switch the user turned off while the call
// waited sends nothing.
@MainActor
package final class NotifyService: NotifyCalls {
    private let links: HeimdallLinks

    package init(links: HeimdallLinks) {
        self.links = links
    }

    package func notify(title: String, body: String, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        guard module.allows(.notify) else { return .success(()) }
        send(from: module.entry, title: title, body: body)
        return .success(())
    }

    // The notification itself, with no grant check, which the core's notify(from:) forwards to
    // until notify's step 8 part.
    func send(from module: ModuleEntry, title: String, body: String) {
        guard links.notificationsOn() else { return }
        links.notify(module.id, "\(module.manifest.name): \(title)", body)
    }
}
