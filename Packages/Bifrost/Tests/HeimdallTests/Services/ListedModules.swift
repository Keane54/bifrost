@testable import Heimdall

// Puts modules on the lists of a core that has no hub and no stores, as Loads in Developer mode
// would, so the core finds them by id and they may ask.
extension ModuleLists {
    func list(_ modules: ModuleEntry...) { list(modules) }

    func list(_ modules: [ModuleEntry]) {
        dev = modules
        developerOn = true
    }
}
