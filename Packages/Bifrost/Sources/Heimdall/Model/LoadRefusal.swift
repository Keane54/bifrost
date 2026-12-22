// A pair of files whose manifest only a later Bifrost can read in full, with the SHA-256 of each
// one's exact bytes, for a caller that holds them to a record.
package struct LaterFiles: Sendable, Equatable {
    package let manifest: LaterManifest
    package let manifestSha256: String
    package let codeSha256: String
}

// Why Bifrost won't load a module from a folder. Settings shows the text under Load from folder…,
// and a module whose folder has gone shows folderGone on its row and in its panels.
package enum LoadRefusal: Error, Sendable, Equatable {
    case noManifest, noCode, manifest(ManifestRefusal), codeTooLarge, codeNotText, codeEmpty
    // Another loaded module already has this id.
    case duplicate(String)
    case unreadable, folderGone
    // installed.json can't be saved, so Bifrost can't tell which ids it holds, and a new one could
    // be an installed module's, whose answers and storage a Load would then delete.
    case installedListUnreadable
    // The same for dev-modules.json and the ids of the modules loaded from a folder, which stops
    // an install as well.
    case loadedListUnreadable
    // The user answered Don't allow: notAllowed to a Load, and moreNotAllowed to a Reload that
    // asked for more, which then shows on the module's row.
    case notAllowed, moreNotAllowed
    // Bifrost took the Load or Reload away before it finished, as Developer mode going off does.
    // The user didn't refuse anything, so Settings shows nothing for it and the text is never
    // read.
    case cancelled
    // One of the two files is a link, which Bifrost never follows, so a module can't point
    // either at something outside its folder.
    case linked
    // module.js doesn't hash to the codeSha256 its manifest gives.
    case codeHashMismatch
    // An installed version's files aren't the ones its record pins any more, or one of them or
    // its folder has gone, so Bifrost won't run them, and only installing it again puts that
    // right. Its panels show the same text.
    case filesChanged
    // A dev module in sample mode whose sample-data.json couldn't be read, so it didn't start.
    // Its row shows why.
    case sampleData(SampleRefusal)
    // The manifest requires capability revisions this build doesn't have, so nothing of the module
    // runs: an install or a Load is refused before anything's asked or written, and a start
    // before any host spawns.
    case needsNewerBifrost(Incompatibility)
    // The files are whole, but the manifest has something only a later SDK would write, and the
    // read was given no inventory to say whether that makes it incompatible. An install, an update
    // and a Go back finish their own checks and then ask theirs (HostInventory.refusal), so it's
    // never what they answer with.
    case later(LaterFiles)
    // A Load, a Reload or a start found a dev module's folder part way through a publication, or
    // with a publication record this Bifrost can't use, so there's no whole build to take from it.
    // The watch after a change never shows a publication part way, as the build that's still
    // writing it puts it right, but it does show a record Bifrost can't use, as nothing will.
    case publication(PublicationState)

    // The texts the user approved with the mockups on 2026-11-30, 2026-12-01 and 2026-12-07, and
    // needsNewerBifrost's with the host inventory decisions on 2026-12-17.
    package var text: String {
        switch self {
        case .noManifest: "That folder has no bifrost-module.json."
        case .noCode: "That folder has no module.js."
        case .manifest(let refusal): refusal.text
        case .codeTooLarge: "module.js is bigger than 4 MB."
        case .codeNotText: "module.js isn't UTF-8 text."
        case .codeEmpty: "module.js is empty."
        case .duplicate(let id): "A module with the id \(id) is already loaded."
        case .unreadable: "Bifrost couldn't read that folder."
        case .folderGone: "Bifrost couldn't find this module's folder."
        case .installedListUnreadable:
            "Bifrost can't read its list of installed modules, so it can't load a new one."
        case .loadedListUnreadable:
            "Bifrost can't read its list of loaded modules, so it can't add a new one."
        case .notAllowed: "This module didn't load, as its permissions were denied."
        case .moreNotAllowed:
            "This version asked for permissions you denied, so the module wasn't reloaded."
        case .linked:
            "bifrost-module.json and module.js have to be plain files in the folder, not links."
        case .codeHashMismatch: "module.js doesn't match the codeSha256 in bifrost-module.json."
        case .filesChanged:
            "This module's files changed on disk after you installed it, so Bifrost won't run "
                + "them. Remove it and install it again."
        case .sampleData(let refusal): refusal.text
        case .needsNewerBifrost(let incompatibility): incompatibility.text
        case .later(let files): files.manifest.first.text
        case .publication(.unsupported): "This build needs a newer Bifrost."
        case .publication(.malformed):
            "Bifrost can't read this build's record. Build the module again."
        // One part way says what an unreadable folder does, which it is as far as a whole build
        // goes.
        case .publication: LoadRefusal.unreadable.text
        case .cancelled: ""
        }
    }

    // The text on the module's row, which for a build only a newer Bifrost can read also says
    // what's running in its place, while something is.
    func rowText(running: Bool) -> String {
        guard case .publication(.unsupported) = self, running else { return text }
        return "This build needs a newer Bifrost, so the last one is still running."
    }
}
