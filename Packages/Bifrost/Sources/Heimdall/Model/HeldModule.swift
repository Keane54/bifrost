// A module whose entry Bifrost keeps but can't use, as a later Bifrost wrote it in a form this
// one can't read or it isn't one Bifrost could have written. It never runs and nothing in it is
// trusted: its row only names it as far as the entry can be read, and offers Remove. The entry
// goes back to the file as it came, so a Bifrost that can read it finds the module as it was.
package struct HeldModule: Sendable, Equatable {
    package enum Why: Sendable, Equatable {
        // The manifest reads, and says it needs something this build doesn't have.
        case incompatible(Incompatibility)
        case unreadable
    }

    package let id: String
    // The name and version the manifest gives, when each is one Bifrost would show.
    package let name: String?
    package let version: String?
    // The folder on this Mac it was loaded or installed from, when the entry names one.
    package let folder: String?
    package let why: Why
}
