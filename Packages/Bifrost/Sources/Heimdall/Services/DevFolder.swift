import Foundation

// A module loaded in Developer mode: its manifest, the folder it came from and the SHA-256 of
// the module.js that Load or Reload read, which every start checks the file against again.
package struct DevModule: Codable, Sendable, Equatable {
    package var manifest: ModuleManifest
    package var folder: String
    package var sha256: String

    package init(manifest: ModuleManifest, folder: String, sha256: String) {
        self.manifest = manifest
        self.folder = folder
        self.sha256 = sha256
    }
}

// Reads a module from a folder on this Mac. The folder is untrusted, so both files are read with
// a cap and nothing in it ever runs here: module.js only ever goes to the sandboxed host.
package enum DevFolder {
    package static let manifestName = "bifrost-module.json"
    package static let codeName = "module.js"
    // A manifest is a few hundred bytes, so this only stops a huge file being read into memory.
    static let manifestBytes = 1_048_576

    // Reads and checks the folder's manifest and module.js, and records the code's hash.
    @concurrent package static func load(
        _ folder: URL, limits: ModuleLimits
    ) async -> Result<DevModule, LoadRefusal> {
        do throws(LoadRefusal) {
            return .success(try loadNow(path(of: folder), limits: limits))
        } catch {
            return .failure(error)
        }
    }

    // Reads module.js again for a start, with the hash Load recorded rather than a new one, so
    // the runtime refuses a file that's been rebuilt since.
    @concurrent package static func code(
        of module: DevModule, limits: ModuleLimits
    ) async -> Result<ModuleCode, LoadRefusal> {
        do throws(LoadRefusal) {
            let folder = try openFolder(module.folder)
            defer { close(folder) }
            let bytes = try read(
                codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
                tooLarge: .codeTooLarge)
            return .success(ModuleCode(bytes: bytes, sha256: module.sha256))
        } catch {
            return .failure(error)
        }
    }

    // The folders of these that have gone, as a start would find them. A folder that's there but
    // can't be read doesn't count, as a start says something else about that.
    @concurrent package static func gone(_ folders: [String]) async -> Set<String> {
        var gone: Set<String> = []
        for path in folders {
            do throws(LoadRefusal) {
                close(try openFolder(path))
            } catch {
                if error == .folderGone { gone.insert(path) }
            }
        }
        return gone
    }

    private static func loadNow(_ path: String, limits: ModuleLimits) throws(LoadRefusal)
        -> DevModule
    {
        let folder = try openFolder(path)
        defer { close(folder) }
        // Over the cap, the manifest counts as not JSON, as no manifest is ever that big.
        let text = try read(
            manifestName, in: folder, limit: manifestBytes, missing: .noManifest,
            tooLarge: .manifest(.notJSON))
        let manifest: ModuleManifest
        switch ModuleManifest.parse(text) {
        case .success(let parsed): manifest = parsed
        case .failure(let refusal): throw .manifest(refusal)
        }
        let code = try read(
            codeName, in: folder, limit: limits.codeBytes, missing: .noCode,
            tooLarge: .codeTooLarge)
        if code.isEmpty { throw .codeEmpty }
        if String(validating: code, as: UTF8.self) == nil { throw .codeNotText }
        return DevModule(manifest: manifest, folder: path, sha256: ModuleCode.sha256(of: code))
    }

    // The folder's path as the store keeps it and Settings shows it, with no trailing slash.
    private static func path(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    // Opens the folder, so both files come from the same one even if it's moved meanwhile.
    private static func openFolder(_ path: String) throws(LoadRefusal) -> Int32 {
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else {
            let code = errno
            throw code == ENOENT || code == ENOTDIR ? LoadRefusal.folderGone : .unreadable
        }
        return folder
    }

    // Reads one file of the folder, never more than limit + 1 bytes, so a huge file is refused
    // without being read in. The open doesn't wait, so a FIFO named module.js can't hold a load,
    // and anything that isn't a plain file is refused as unreadable.
    private static func read(
        _ name: String, in folder: Int32, limit: Int, missing: LoadRefusal,
        tooLarge: LoadRefusal
    ) throws(LoadRefusal) -> Data {
        let file = openat(folder, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
        guard file >= 0 else { throw errno == ENOENT ? missing : .unreadable }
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
