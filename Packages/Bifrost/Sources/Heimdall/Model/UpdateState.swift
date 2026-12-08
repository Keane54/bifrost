// Where an installed module stands with its updates, which its row in Settings shows. Nothing of
// it is saved, so a module has no state at all until the first check after Bifrost starts.
package enum UpdateState: Sendable, Equatable {
    // A check is reading the source. offer is what was on offer when it started, which keeps
    // Update in the title bar until the check says otherwise.
    indirect case checking(offer: UpdateState?)
    case upToDate
    // A newer version is on offer, found without downloading anything.
    case available(version: String)
    // The user answered Not now to an update that asks for count permissions they haven't
    // allowed, so the installed version stays until they review it.
    case needsAllow(version: String, count: Int)
    // The source offers a release Bifrost won't use, such as one whose tag moved.
    case refused(InstallRefusal)
    // A check couldn't read the source, and the Event log says why, or an update couldn't read
    // it or put the new version in. Nothing stays on offer, as either nothing was or the reason
    // says the release or folder itself is wrong (InstallRefusal.isPassing), so Update would only
    // meet it again. The row says why until the next check, and it's the only place that shows
    // why an Update pressed in the title bar didn't go ahead.
    case failed(InstallRefusal)
    // A check or an update of the version on offer failed for a passing reason, such as GitHub
    // being out of reach or a save that didn't work, which says nothing against the release, so
    // the offer, available or needsAllow, stays to try again and the row says why as well.
    indirect case retry(InstallRefusal, offer: UpdateState)

    // The version on offer, available or waiting for the user's Allow, that this state holds:
    // its own, or the one it keeps through a check or a failed update. nil when there's none.
    package var offer: UpdateState? {
        switch self {
        case .available, .needsAllow: self
        case .checking(let offer): offer?.offer
        case .retry(_, let offer): offer.offer
        case .upToDate, .refused, .failed: nil
        }
    }

    // The version of that offer, which puts Update in the module's title bar.
    package var offeredVersion: String? {
        switch offer {
        case .available(let version)?, .needsAllow(let version, _)?: version
        default: nil
        }
    }
}
