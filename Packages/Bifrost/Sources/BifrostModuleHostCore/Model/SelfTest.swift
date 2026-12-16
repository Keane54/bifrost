import Foundation

// What the host's self-test found once the sandbox was on: whether any descriptor past 0 to 2 was
// open, and whether a read of /etc/passwd, a TCP socket, a process start, a file write in /tmp and
// a Mach lookup of cfprefsd got through. It goes out in the hello either way, so the parent always
// sees the real outcomes.
package struct SelfTestResult: Codable, Equatable, Sendable {
    package enum Outcome: String, Codable, Sendable {
        // unproven is a probe whose call failed in a way that says nothing about the sandbox. It
        // fails the self-test just as a call that got through does, but the log then says the
        // probe proved nothing rather than that the sandbox let it through. Only the write gives
        // it.
        case closed, denied, open, allowed, unproven

        // What bootstrap_look_up gives when the sandbox refuses a lookup, BOOTSTRAP_NOT_PRIVILEGED
        // in servers/bootstrap.h.
        package static let lookupRefused: Int32 = 1100

        // How a probe reads the errno of its call, where 0 means the call worked. Only EPERM or
        // EACCES is the sandbox refusing, and any other failure, a missing file for one, says
        // nothing about the sandbox, so it counts as allowed and the self-test fails closed.
        package static func of(failure code: Int32) -> Outcome {
            code == EPERM || code == EACCES ? .denied : .allowed
        }

        // The errno of the write, where 0 means the file was made. Anyone may make a file in its
        // folder, so EACCES there would come from the folder's own modes rather than the sandbox,
        // which answers EPERM, and only EPERM counts as denied. Any other failure, EACCES, a
        // missing folder or a file someone planted at the name among them, is unproven.
        package static func of(write code: Int32) -> Outcome {
            switch code {
            case 0: .allowed
            case EPERM: .denied
            default: .unproven
            }
        }

        // The same for the kern_return_t of a Mach lookup, where 0 means it found the service.
        // Only the sandbox's own refusal counts as denied, so an unknown service, for one, still
        // fails the self-test.
        package static func of(lookup code: Int32) -> Outcome {
            code == lookupRefused ? .denied : .allowed
        }
    }

    package let fds: Outcome
    package let read: Outcome
    package let socket: Outcome
    package let spawn: Outcome
    package let write: Outcome
    package let lookup: Outcome

    package init(
        fds: Outcome, read: Outcome, socket: Outcome, spawn: Outcome, write: Outcome,
        lookup: Outcome
    ) {
        self.fds = fds
        self.read = read
        self.socket = socket
        self.spawn = spawn
        self.write = write
        self.lookup = lookup
    }

    // The host only goes on to read code when every probe hit the sandbox, so a sandbox that
    // quietly stopped working fails closed.
    package var passed: Bool {
        fds == .closed && read == .denied && socket == .denied && spawn == .denied
            && write == .denied && lookup == .denied
    }
}
