// Why Bifrost won't load a module from a folder. Settings shows the text under Load from folder…,
// and a module whose folder has gone shows folderGone on its row and in its panels.
package enum LoadRefusal: Error, Sendable, Equatable {
    case noManifest, noCode, manifest(ManifestRefusal), codeTooLarge, codeNotText, codeEmpty
    // Another loaded module already has this id.
    case duplicate(String)
    case unreadable, folderGone

    // The texts the user approved with the mockup on 2026-11-30.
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
        }
    }
}
