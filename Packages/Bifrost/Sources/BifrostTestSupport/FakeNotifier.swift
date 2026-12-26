import BifrostFoundation

// A notifier that records each notification and keeps its callbacks, so a test can click it or
// refuse it as macOS does. It shows no notification.
@MainActor
package final class FakeNotifier: Notifier {
    package private(set) var shown: [AlertNote] = []
    // The sessions of each needYou, in order: those that need the user, then the unsure ones.
    package private(set) var needs: [[Set<String>]] = []
    package var onOldClick: ((String) -> Void)?
    private var clicks: [(String?) -> Void] = []
    private var failures: [() -> Void] = []

    package init() {}

    package func show(
        _ note: AlertNote, onClick: @escaping (String?) -> Void, onFailed: @escaping () -> Void
    ) {
        shown.append(note)
        clicks.append(onClick)
        failures.append(onFailed)
    }

    package func needYou(_ sessions: Set<String>, unsure: Set<String>) {
        needs.append([sessions, unsure])
    }

    // The user clicks the notification at the index.
    package func click(_ index: Int) {
        clicks[index](shown[index].sessionId)
    }

    // macOS refuses the notification at the index.
    package func refuse(_ index: Int) {
        failures[index]()
    }
}
