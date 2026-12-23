import Foundation

// A module's two files as Bifrost read them, with the SHA-256 of each one's exact bytes in
// lower-case hex. An install keeps both hashes, and every start checks the files against them.
package struct ModuleFiles: Sendable, Equatable {
    package let manifest: ModuleManifest
    package let manifestBytes: Data
    package let manifestSha256: String
    package let code: Data
    package let codeSha256: String
}

// Reads a module's bifrost-module.json and module.js from a folder on this Mac, and checks a pair
// of them however they arrived. The folder is untrusted, so each file is read with a cap, neither
// can be a link, and nothing in it ever runs here: module.js only ever goes to the sandboxed host.
// Every read of either file, and of a dev module's sample-data.json, goes through here, so none
// of them can forget the link rule.
package enum ModuleFolder {
    package static let manifestName = "bifrost-module.json"
    package static let codeName = "module.js"
    // A manifest is a few hundred bytes, so this only stops a huge file being read into memory.
    package static let manifestBytes = 1_048_576

    // Reads both files of the folder and checks them, against the inventory when there's one
    // (check). The folder itself can sit behind a link, as a user's ~/dev often does, but the two
    // files in it can't.
    @concurrent package static func read(
        _ folder: URL, limits: ModuleLimits, inventory: HostInventory?
    ) async -> Result<ModuleFiles, LoadRefusal> {
        do throws(LoadRefusal) {
            let descriptor = try openFolder(path(of: folder))
            defer { close(descriptor) }
            return read(in: descriptor, limits: limits, inventory: inventory)
        } catch {
            return .failure(error)
        }
    }

    // Reads and checks both files of a folder that's already open, which is how an install reads
    // back the copy it has just written. A start's read of an installed copy is stored, as its
    // manifest is the one Bifrost already keeps (ModuleManifest.parse).
    static func read(
        in folder: Int32, limits: ModuleLimits, inventory: HostInventory?, stored: Bool = false
    ) -> Result<ModuleFiles, LoadRefusal> {
        do throws(LoadRefusal) {
            // Over the cap, the manifest counts as not JSON, as no manifest is ever that big.
            let manifest = try readFile(
                manifestName, in: folder, limit: manifestBytes, missing: .noManifest,
                tooLarge: .manifest(.notJSON))
            let code = try readFile(
                codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
                tooLarge: .codeTooLarge)
            return check(
                manifest: manifest, code: code, limits: limits, inventory: inventory,
                stored: stored)
        } catch {
            return .failure(error)
        }
    }

    // The one place a manifest and its code get checked, whether they came from a folder or a
    // download, so the two can't come to different answers. When the manifest gives codeSha256,
    // module.js has to hash to it. A pair that passes is then held to the inventory, so a Load or
    // a Reload of a module this build can't run is refused before anything's asked or written, and
    // files that aren't the ones the manifest names are never called incompatible. The inventory
    // has no default, so no caller can forget it: a Load passes the host's, while an install, an
    // update and a Go back pass nil and hold the files to it themselves once their own checks have
    // passed, and a read of files the hub has already checked, or that an install has just
    // written, passes nil.
    package static func check(
        manifest: Data, code: Data, limits: ModuleLimits, inventory: HostInventory?,
        stored: Bool = false
    ) -> Result<ModuleFiles, LoadRefusal> {
        if manifest.count > manifestBytes { return .failure(.manifest(.notJSON)) }
        let reading: ManifestReading
        switch ModuleManifest.read(manifest, stored: stored) {
        case .success(let value): reading = value
        case .failure(let refusal): return .failure(.manifest(refusal))
        }
        if code.count > limits.codeBytes { return .failure(.codeTooLarge) }
        if code.isEmpty { return .failure(.codeEmpty) }
        if String(validating: code, as: UTF8.self) == nil { return .failure(.codeNotText) }
        let codeSha256 = ModuleCode.sha256(of: code)
        if let expected = reading.codeSha256, expected != codeSha256 {
            return .failure(.codeHashMismatch)
        }
        if let refusal = inventory.flatMap({ loadRefusal(of: reading, on: $0) }) {
            return .failure(refusal)
        }
        let manifestSha256 = ModuleCode.sha256(of: manifest)
        switch reading {
        case .later(let later):
            return .failure(
                .later(
                    LaterFiles(
                        manifest: later, manifestSha256: manifestSha256, codeSha256: codeSha256)))
        case .manifest(let parsed):
            return .success(
                ModuleFiles(
                    manifest: parsed, manifestBytes: manifest, manifestSha256: manifestSha256,
                    code: code, codeSha256: codeSha256))
        }
    }

    // Why a Load won't take what the manifest reads as, or nil when it will. With every
    // requirement met, a permission this build doesn't know is most likely a typo in a module
    // that's being written, so it's named rather than called incompatible.
    static func loadRefusal(of reading: ManifestReading, on inventory: HostInventory)
        -> LoadRefusal?
    {
        switch reading {
        case .later(let later):
            let met = inventory.unmet(later.requires ?? [:]).isEmpty
            return met ? .manifest(later.first) : inventory.refusal(of: later)
        case .manifest(let manifest):
            guard let found = inventory.incompatibility(of: manifest) else { return nil }
            if found.unmet.isEmpty, let id = found.permissions.first {
                return .manifest(.unknownPermission(id))
            }
            return .needsNewerBifrost(found)
        }
    }

    // Reads a module's files again for a start, against the hashes its entry pins rather than new
    // ones. A dev module's module.js is read alone and keeps the hash Load or Reload recorded, so
    // the runtime refuses a file that's been rebuilt since. An installed module's two files are a
    // copy that should never change, so both are read and each has to hash to what its record
    // keeps. One that doesn't, or has gone with its folder, is filesChanged, as no Reload can put
    // that right, while a folder Bifrost couldn't read stays unreadable, as it may be the Mac
    // rather than the files. The hub has checked the entry's requires before this, so it reads
    // with no inventory.
    @concurrent package static func code(
        of entry: ModuleEntry, limits: ModuleLimits
    ) async -> Result<ModuleCode, LoadRefusal> {
        guard case .installed = entry.origin else {
            return readCode(inFolder: entry.folder, limits: limits).map {
                ModuleCode(bytes: $0, sha256: entry.codeSha256)
            }
        }
        let files: Result<ModuleFiles, LoadRefusal>
        do throws(LoadRefusal) {
            let folder = try openFolder(entry.folder)
            defer { close(folder) }
            files = read(in: folder, limits: limits, inventory: nil, stored: true)
        } catch {
            files = .failure(error)
        }
        switch files {
        case .success(let read)
        where read.manifestSha256 == entry.manifestSha256 && read.codeSha256 == entry.codeSha256:
            return .success(ModuleCode(bytes: read.code, sha256: entry.codeSha256))
        case .failure(.unreadable):
            return .failure(.unreadable)
        case .success, .failure:
            return .failure(.filesChanged)
        }
    }

    // Reads module.js alone for a start, with the same open as a full read, so a file that's been
    // swapped for a link since Load is refused there too.
    static func readCode(inFolder path: String, limits: ModuleLimits) -> Result<Data, LoadRefusal> {
        do throws(LoadRefusal) {
            let folder = try openFolder(path)
            defer { close(folder) }
            return .success(
                try readFile(
                    codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
                    tooLarge: .codeTooLarge))
        } catch {
            return .failure(error)
        }
    }

    // The folder's path as the store keeps it and Settings shows it, with no trailing slash.
    static func path(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    // Opens the folder, following a link to it, so both files come from the same folder even if
    // it's moved meanwhile.
    static func openFolder(_ path: String) throws(LoadRefusal) -> Int32 {
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else {
            let code = errno
            throw code == ENOENT || code == ENOTDIR ? LoadRefusal.folderGone : .unreadable
        }
        return folder
    }

    // Reads one file of the folder, never more than limit + 1 bytes, so a huge file is refused
    // without being read in. The open never follows a link, so a module can't point a file at
    // something outside its folder, and it doesn't wait, so a FIFO named module.js can't hold a
    // load. Anything that isn't a plain file is refused as unreadable.
    static func readFile(
        _ name: String, in folder: Int32, limit: Int, missing: LoadRefusal,
        tooLarge: LoadRefusal
    ) throws(LoadRefusal) -> Data {
        let file = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY | O_NOFOLLOW)
        guard file >= 0 else {
            switch errno {
            case ENOENT: throw missing
            case ELOOP: throw .linked
            default: throw .unreadable
            }
        }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw .unreadable
        }
        if info.st_size > off_t(limit) { throw tooLarge }
        var data = Data()
        data.reserveCapacity(Int(info.st_size) + 1)
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while data.count <= limit {
            let wanted = min(chunk.count, limit + 1 - data.count)
            let count = chunk.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, wanted) }
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw .unreadable
            }
            data.append(contentsOf: chunk[..<count])
        }
        throw tooLarge
    }
}
