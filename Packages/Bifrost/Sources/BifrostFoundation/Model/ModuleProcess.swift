import Foundation

// A process Bifrost runs for a module, which the Performance panel shows in a group of its own:
// the module's host, or the CLI of one of its jobs. module is the module's id and name the name
// the module shows.
package struct ModuleProcess: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        case host, job
    }

    package var pid: pid_t
    package var module: String
    package var name: String
    package var kind: Kind

    package init(pid: pid_t, module: String, name: String, kind: Kind) {
        self.pid = pid
        self.module = module
        self.name = name
        self.kind = kind
    }
}
