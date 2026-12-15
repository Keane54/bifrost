// Why Bifrost couldn't get a module from a GitHub release: the repo typed, what GitHub answered,
// or the release itself. The install dialog shows the text, and a failed update check logs it.
package enum ReleaseRefusal: Error, Sendable, Equatable {
    case notARepo
    // The repo is private or missing. With no gh login Bifrost says how to sign in, and when gh
    // can't see it either it says so.
    case notFoundSignIn, notFoundWithGh
    case noRelease, missingFiles, noChecksums, checksumMismatch
    // The latest release's tag, already made printable and cut to 40 scalars, as the author
    // chose it.
    case tagNotAVersion(String)
    case tooLarge, rateLimited, offline, badAnswer
    // GitHub now gives the repo another numeric id than the one the module was installed from, so
    // it's another repo under the same name, such as one made after the first was deleted,
    // renamed or moved away. Only an update or its check meets it.
    case repoChanged

    // The texts the user approved with the mockup on 2026-12-07, and repoChanged's with 1D's
    // plan on 2026-12-09.
    package var text: String {
        switch self {
        case .notARepo:
            "That isn't a GitHub repository. Use owner/name or a github.com link."
        case .notFoundSignIn:
            "Bifrost couldn't find that repository. If it's private, sign in to gh in Terminal "
                + "and try again."
        case .notFoundWithGh:
            "Bifrost couldn't find that repository, and your gh login can't see it either."
        case .noRelease:
            "That repository has no releases yet."
        case .missingFiles:
            "The latest release needs both bifrost-module.json and module.js attached."
        case .noChecksums:
            "GitHub has no checksums for the latest release's files, so Bifrost can't check "
                + "them. Upload them to the release again."
        case .checksumMismatch:
            "A downloaded file doesn't match its checksum, so Bifrost didn't use it."
        case .tagNotAVersion(let tag):
            "The latest release's tag, \(tag), isn't a version like v1.2.0."
        case .tooLarge:
            "A file in the latest release is bigger than Bifrost allows."
        case .rateLimited:
            "GitHub is limiting requests from this Mac, so try again later."
        case .offline:
            "Bifrost couldn't reach GitHub. Check your connection and try again."
        case .badAnswer:
            "GitHub sent an answer Bifrost couldn't read, so try again later."
        case .repoChanged:
            "This repo isn't the one you installed from, as GitHub now gives it a different id, "
                + "so Bifrost won't update from it."
        }
    }
}
