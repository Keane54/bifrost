import BifrostModuleHostCore
import Foundation

// Discuss behind discuss.json's call, and the press of a module's DiscussButton, which both ask
// Heimdall's desk to show a request. The desk shows one thing at a time and asks the user every
// time, and only their Start session starts anything, with their own prompt and folder, so a
// module can never start a session itself. The call needs discuss, read in the same main-actor
// turn as the request goes to the desk, so a switch the user turned off while the call waited
// shows nothing, and a press reads it again too. The desk asks the service for the module folders
// a session can't start in, and hands it each session Discuss starts to keep.
@MainActor
package final class DiscussService: DiscussCalls {
    private let desk: HeimdallDesk
    private let folders: @MainActor () -> [URL]
    private let granted: @MainActor (ModuleEntry) -> Bool
    private let addSession: @MainActor (String) -> Void
    private var stopped = false

    // folders gives every module's own folder, which Discuss refuses as well as module data, as a
    // CLAUDE.md, settings or hooks there would steer a session. granted says whether the module
    // holds discuss as its record has it now, which is false while it's being forgotten, and
    // addSession keeps the id of a session Discuss started, so no module ever lists it.
    package init(
        desk: HeimdallDesk, folders: @escaping @MainActor () -> [URL],
        granted: @escaping @MainActor (ModuleEntry) -> Bool,
        addSession: @escaping @MainActor (String) -> Void
    ) {
        self.desk = desk
        self.folders = folders
        self.granted = granted
        self.addSession = addSession
    }

    // The module's request goes on the desk, which answers at once, so the module gets null
    // before the user does anything, or refuses it with discuss-open while anything else shows
    // and discuss-too-soon for a while after the user cancelled the module's last one.
    package func discuss(title: String, cards: [DiscussCard], for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        guard module.allows(.discuss) else { return .failure(.notAllowed) }
        return desk.discuss(ask(DiscussRequest(title: title, cards: cards), from: module.entry))
    }

    // A press of the module's DiscussButton, which goes straight to the desk and never through
    // the module. It needs discuss, like the call, and only the user's press gets here, so it
    // skips the wait after a cancel. A desk that's busy still refuses it, and then the press does
    // nothing, as it does once Bifrost is quitting.
    package func fromButton(_ request: DiscussRequest, module: ModuleEntry) {
        guard !stopped, granted(module) else { return }
        _ = desk.discuss(ask(request, from: module), pressed: true)
    }

    // The folders Discuss refuses besides module data, which the desk reads as each start checks
    // the folder the user picked.
    func moduleFolders() -> [URL] {
        folders()
    }

    // A session Discuss started, by its short id at its launch and by its row id once it shows.
    func recordSession(_ id: String) {
        addSession(id)
    }

    // MARK: Lifecycle

    // A request stays on the desk when its module's run ends, as it always has, so runEnded does
    // nothing here however often it comes, and the core takes it off when discuss goes off or the
    // module's removed. The quit leaves a press doing nothing, and a call is refused by then, as
    // the module's no longer on.
    package func stopAll() {
        stopped = true
    }

    private func ask(_ request: DiscussRequest, from module: ModuleEntry) -> DiscussAsk {
        DiscussAsk(
            module: module.id, moduleName: module.manifest.name, source: module.source,
            request: request)
    }
}
