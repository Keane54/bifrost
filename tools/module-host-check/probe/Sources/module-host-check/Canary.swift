import Darwin
import Foundation

// A descriptor the check app holds open without FD_CLOEXEC while it starts every host, so a spawn
// that let descriptors through would show up in the self-test as fds "open". Its file is removed
// straight away, so nothing is left on disk, but the descriptor stays good.
struct Canary {
    let descriptor: Int32
    // True when the descriptor would really reach a child that inherited everything.
    let inheritable: Bool

    static func open() -> Canary? {
        var template = Array((NSTemporaryDirectory() + "module-host-check.XXXXXX").utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { return nil }
        unlink(template)
        let flags = fcntl(descriptor, F_GETFD)
        return Canary(descriptor: descriptor, inheritable: flags >= 0 && flags & FD_CLOEXEC == 0)
    }

    func close() {
        Darwin.close(descriptor)
    }
}
