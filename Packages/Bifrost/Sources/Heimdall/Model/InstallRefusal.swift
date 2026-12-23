// Why Bifrost didn't install or update a module. The text is optional because an install or an
// update that's cancelled, rather than refused, has nothing to tell the user, so it shows nothing
// at all.
package enum InstallRefusal: Error, Sendable, Equatable {
    // The two files, wherever they came from, failed one of Load's checks.
    case load(LoadRefusal)
    // GitHub, or the release itself, didn't give Bifrost the module.
    case release(ReleaseRefusal)
    // The manifest gives no codeSha256, which every install needs so every start can check the
    // copy Bifrost keeps.
    case needsCodeHash
    // The release's tag names another version than its manifest does. The tag has passed
    // ModuleVersion.fromTag, so it's already plain.
    case tagNotVersion(tag: String, version: String)
    // An installed module already has the id, or comes from the same repo.
    case alreadyInstalled(String)
    // The user answered Don't install.
    case notAllowed
    // Bifrost called the install off before it finished, as a second install of the same module
    // does while the first one asks. The user didn't refuse anything.
    case cancelled
    // The module's files couldn't be written into the support folder, didn't read back as the
    // bytes that were written, or the record naming them couldn't be saved.
    case couldntSave
    // The version on offer is the installed one or older, so there's nothing to update.
    case notNewer(new: String, installed: String)
    // A tag the user approved now points at another commit. Like the other tags here it has
    // passed ModuleVersion.fromTag, so it's already plain.
    case tagMoved(String)
    // The release of a tag Bifrost keeps a version of now has other files than that version.
    case filesChanged(String)
    // An update's manifest gives another id than the module it would update, as when the repo or
    // folder now holds another module. It carries that other id, which the manifest's parse has
    // already held to the id rule, so it's plain.
    case differentID(String)
    // Another install, update or Go back of the same module is still running, so this press
    // did nothing. A later press can work once that one ends.
    case busy
    // The older version Go back would return to has files that don't match its record. The
    // version that runs is fine, so only going back is refused.
    case olderCopyDamaged
    // The version on offer requires capability revisions this build doesn't have, so the
    // installed version, which it carries, stays with its folder, record, grants and storage.
    case updateNeedsNewerBifrost(Incompatibility, installed: String)
    // The older version Go back would return to requires capability revisions this build doesn't
    // have, so the version that runs stays.
    case goBackNeedsNewerBifrost(Incompatibility)

    // The texts the user approved with the mockup on 2026-12-07, and the two for capability
    // revisions this build doesn't have with the host inventory decisions on 2026-12-17.
    package var text: String? {
        switch self {
        case .load(.cancelled), .cancelled: nil
        case .load(let refusal): refusal.text
        case .release(let refusal): refusal.text
        case .needsCodeHash:
            "bifrost-module.json needs codeSha256, the SHA-256 of module.js, before it can be "
                + "installed."
        case .tagNotVersion(let tag, let version):
            "The release tag \(tag) doesn't match the module's version, \(version)."
        case .alreadyInstalled(let id): "A module with the id \(id) is already installed."
        case .notAllowed: "This module wasn't installed, as you didn't allow it."
        case .couldntSave: "Bifrost couldn't save this module's files."
        case .notNewer(let new, let installed):
            "\(new) isn't newer than \(installed), so there's nothing to update."
        case .tagMoved(let tag):
            "The tag \(tag) now points to a different commit, so Bifrost won't use it."
        case .filesChanged(let tag):
            "The files of \(tag) have changed since you installed it, so Bifrost won't use them."
        case .differentID(let id):
            "This version has a different id, \(id), so it can't update this module."
        case .busy: "Bifrost is already working on this module, try again when it's done."
        case .olderCopyDamaged:
            "The older copy of this module is corrupted, so Bifrost can't go back to it."
        case .updateNeedsNewerBifrost(let incompatibility, let installed):
            incompatibility.updateText(keeping: installed)
        case .goBackNeedsNewerBifrost(let incompatibility): incompatibility.goBackText
        }
    }

    // True when the refusal only says this try didn't get through: GitHub couldn't be reached,
    // was limiting requests or sent an answer Bifrost couldn't read, or the files or the record
    // couldn't be saved. The same version could still go in on a later press, so a failed update
    // or check keeps it on offer. Every other refusal says the release or folder itself is wrong,
    // or that GitHub can't find the repo or tag, and would come back on every press.
    var isPassing: Bool {
        switch self {
        case .couldntSave, .busy, .release(.offline), .release(.rateLimited),
            .release(.badAnswer):
            true
        case .load, .release, .needsCodeHash, .tagNotVersion, .alreadyInstalled, .notAllowed,
            .cancelled, .notNewer, .tagMoved, .filesChanged, .differentID, .olderCopyDamaged,
            .updateNeedsNewerBifrost, .goBackNeedsNewerBifrost:
            false
        }
    }
}
