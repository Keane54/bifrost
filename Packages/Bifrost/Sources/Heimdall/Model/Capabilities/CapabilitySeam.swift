import BifrostModuleHostCore

// The seam between the router and each capability's service, which the generated code of every
// spec builds on. A service is handed the module a call came from as a CallingModule and reads
// its switches only through allows, in the same main-actor turn as whatever it does, so a switch
// the user turns off while a call waits stops that call.

// The module a call came from, as the router saw it in its last check. The router makes one only
// inside its main-actor serve and hands it straight to the service, so it never crosses an actor.
@MainActor package struct CallingModule {
    package let entry: ModuleEntry
    package let isOn: () -> Bool
    package let allows: (ModulePermission) -> Bool
    package var id: String { entry.id }
}

// What every capability's service hears from the core as a module's life goes on: a run ending, a
// permission switched off, a Remove, and Bifrost quitting, after which flush waits for any write
// still to land. Each has a default that does nothing, so a service only writes the ones it needs.
// runEnded can come more than once for one run, as a Remove of a running module ends its run and
// then forgets it, and for a module that isn't running at all, so a service keeps it idempotent.
// It's Sendable, as the router holds its services across actors, and every main-actor class is.
@MainActor package protocol CapabilityService: AnyObject, Sendable {
    func runEnded(module: String)
    func revoked(_ permission: ModulePermission, module: String)
    func forget(module: String) async
    func stopAll()
    func flush() async
}

extension CapabilityService {
    package func runEnded(module: String) {}
    package func revoked(_ permission: ModulePermission, module: String) {}
    package func forget(module: String) async {}
    package func stopAll() {}
    package func flush() async {}
}

// The chosen target a call reads, such as a Slack channel, which the router checks the user chose
// for the module before the call goes any further, refusing it with refusal when they haven't.
package struct CallTarget: Sendable, Equatable {
    package let permission: ModulePermission
    package let value: String
    package let refusal: CallRefusal
}

// The parts of CallRefusal that aren't in a spec, as the generator writes its cases and messages.
extension CallRefusal {
    package var code: String { rawValue }

    // What the module gets back in place of an answer.
    package var outcome: CallOutcome { .refused(code: code, message: message) }
}
