import Foundation

// A module's two files, checked and ready to install, with where they came from. A GitHub
// install has the release's tag, the commit it pointed at, the repo's numeric id and the
// release's notes, cleaned and cut, and a folder install has no tag, commit or id and empty notes.
package struct PreparedInstall: Sendable, Equatable {
    package let files: ModuleFiles
    package let source: InstallSource
    package let tag: String?
    package let commit: String?
    package let repoID: Int?
    package let notes: String
}

// How far a release install has got, for the install dialog to say: it reads the latest release
// first, then downloads the two files.
package enum ReleaseStep: Sendable, Equatable {
    case lookingForRelease, downloading
}

// Gets a module's two files from a folder on this Mac or from a GitHub repo's latest release and
// checks them the way Load does, plus what every install needs: a manifest that gives
// codeSha256, and for a release a tag that names the manifest's version. Nothing here writes
// anything or asks the user, so a refusal at any step leaves no trace. Once the files have passed
// those checks they're held to the inventory, this build's own in the app and a smaller one in a
// test, so a module whose requires this build can't meet is refused before anyone's asked to
// approve it, and a broken release or folder says what's wrong with it first, as Go back does.
package struct ModuleInstaller: Sendable {
    private let host: any CodeHost
    private let limits: InstallLimits
    private let moduleLimits: ModuleLimits
    package let inventory: HostInventory

    package init(
        host: any CodeHost, limits: InstallLimits, moduleLimits: ModuleLimits,
        inventory: HostInventory = .current
    ) {
        self.host = host
        self.limits = limits
        self.moduleLimits = moduleLimits
        self.inventory = inventory
    }

    // Reads both files from the folder, neither of which can be a link, and keeps the folder's
    // path as the source an update reads again.
    @concurrent package func fromFolder(_ folder: URL) async
        -> Result<PreparedInstall, InstallRefusal>
    {
        let read = await ModuleFolder.read(folder, limits: moduleLimits, inventory: nil)
        return accepted(read).map { files in
            PreparedInstall(
                files: files, source: .folder(path: ModuleFolder.path(of: folder)), tag: nil,
                commit: nil, repoID: nil, notes: "")
        }
    }

    // Reads the repo's latest release and then the repo's numeric id, which the record keeps so
    // another repo that takes the name later is caught, downloads the manifest and then the code,
    // each held to its cap and its digest, checks the pair as Load does, and only then asks
    // GitHub for the commit the tag points at, which the record keeps so a tag that moves later is
    // caught. progress hears each step as it starts.
    @concurrent package func fromRelease(
        _ repo: GitHubRepo, progress: @escaping @Sendable (ReleaseStep) -> Void = { _ in }
    ) async -> Result<PreparedInstall, InstallRefusal> {
        progress(.lookingForRelease)
        let release: ReleaseInfo
        switch await latestRelease(repo) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let latest): release = latest
        }
        switch await repoID(repo) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let id):
            return await prepare(release, from: repo, repoID: id, progress: progress)
        }
    }

    // The repo's latest release, which an update check reads on its own, so finding an update
    // downloads nothing.
    @concurrent package func latestRelease(_ repo: GitHubRepo) async
        -> Result<ReleaseInfo, InstallRefusal>
    {
        await host.latestRelease(repo).mapError(InstallRefusal.release)
    }

    // The repo's numeric id now, which an update check holds to the one the record keeps.
    @concurrent package func repoID(_ repo: GitHubRepo) async -> Result<Int, InstallRefusal> {
        await host.repoID(repo).mapError(InstallRefusal.release)
    }

    // The commit the tag points at now, which an update compares with the one the user approved.
    @concurrent package func commit(of tag: String, in repo: GitHubRepo) async
        -> Result<String, InstallRefusal>
    {
        await host.commit(of: tag, in: repo).mapError(InstallRefusal.release)
    }

    // The rest of a release install once the release and the repo's id have been read: the two
    // downloads, their checks and the tag's commit, as fromRelease does them. The requires comes
    // after the release's own checks, so a release tagged v1.4.0 whose manifest says 1.3.0 is
    // refused for that, rather than as a 1.3.0 this build can't run, which an update's row would
    // never match to the 1.4.0 on offer. It's before the commit, so GitHub hears nothing more.
    @concurrent package func prepare(
        _ release: ReleaseInfo, from repo: GitHubRepo, repoID: Int,
        progress: @escaping @Sendable (ReleaseStep) -> Void = { _ in }
    ) async -> Result<PreparedInstall, InstallRefusal> {
        do throws(InstallRefusal) {
            progress(.downloading)
            let manifest = try await download(
                release.manifest, in: repo, limit: limits.manifestBytes)
            let code = try await download(release.code, in: repo, limit: limits.codeBytes)
            let read = ModuleFolder.check(
                manifest: manifest, code: code, limits: moduleLimits, inventory: nil)
            let files = try accepted(read, release: release).get()
            let commit = try await host.commit(of: release.tag, in: repo)
                .mapError(InstallRefusal.release).get()
            return .success(
                PreparedInstall(
                    files: files, source: .github(repo), tag: release.tag, commit: commit,
                    repoID: repoID, notes: release.notes))
        } catch {
            return .failure(error)
        }
    }

    // The files an install takes, once they've passed Load's checks: the manifest has to give
    // codeSha256 and, from a release, the version its tag names, and only then is it held to the
    // inventory. A manifest only a later Bifrost can read in full meets the same checks in the
    // same order, so a release that's broken in itself never comes out as incompatible.
    private func accepted(
        _ read: Result<ModuleFiles, LoadRefusal>, release: ReleaseInfo? = nil
    ) -> Result<ModuleFiles, InstallRefusal> {
        let version: ModuleVersion
        let codeSha256: String?
        switch read {
        case .success(let files):
            (version, codeSha256) = (files.manifest.version, files.manifest.codeSha256)
        case .failure(.later(let files)):
            (version, codeSha256) = (files.manifest.version, files.manifest.codeSha256)
        case .failure(let refusal):
            return .failure(.load(refusal))
        }
        guard codeSha256 != nil else { return .failure(.needsCodeHash) }
        if let release, version != release.version {
            return .failure(.tagNotVersion(tag: release.tag, version: version.text))
        }
        return read.flatMapError { refusal in
            guard case .later(let files) = refusal else { return .failure(refusal) }
            return .failure(inventory.refusal(of: files.manifest))
        }
        .flatMap { files in
            guard let found = inventory.incompatibility(of: files.manifest) else {
                return .success(files)
            }
            return .failure(.needsNewerBifrost(found))
        }
        .mapError(InstallRefusal.load)
    }

    // One of the release's files. The code host holds a download to its cap and digest too, but
    // these bytes are what gets installed, so they're held to both here as well, whichever host
    // gave them.
    private func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async throws(InstallRefusal) -> Data {
        let data = try await host.download(asset, in: repo, limit: limit)
            .mapError(InstallRefusal.release).get()
        guard data.count <= limit else { throw .release(.tooLarge) }
        guard ModuleCode.sha256(of: data) == asset.sha256 else {
            throw .release(.checksumMismatch)
        }
        return data
    }
}
