// A sample mode run's answer to notify.json's call: the notification only goes to the Event log,
// with the approved text after the module's id, which the hub's log puts in front, so nothing
// shows and the module gets null.
@MainActor
package final class NotifySamples: NotifyCalls {
    private let log: @Sendable (String) -> Void

    // Nonisolated, so a sample run's services, which aren't made on the main actor, can make it.
    package nonisolated init(log: @escaping @Sendable (String) -> Void) {
        self.log = log
    }

    package func notify(title: String, body: String, for module: CallingModule) async
        -> Result<Void, CallRefusal>
    {
        log("Sample data: a notification, \(title)")
        return .success(())
    }
}
