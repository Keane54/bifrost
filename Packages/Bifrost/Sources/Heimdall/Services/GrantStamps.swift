import BifrostFoundation
import Foundation

// The stamps that vouch for what heimdall.json says a module may do: an empty file,
// <support>/module-grants/<id>, for each module with anything allowed, or with settings kept for
// when it's allowed again (ModuleRecord.needsStamp). A record with no stamp allows nothing and
// keeps none of those, so taking something away only has to delete a file, which still works on a
// disk too full to save the record (docs/behaviour/stores.md). Each call but sync is one small file
// system call on the current thread, so a stamp goes in the same turn as the change that takes it.
struct GrantStamps: Sendable {
    let folder: URL
    private let syncFolder: @Sendable (String) throws -> Void

    init(
        support: URL,
        syncFolder: @escaping @Sendable (String) throws -> Void = WriteSteps.system.syncFolder
    ) {
        folder = support.appending(path: "module-grants", directoryHint: .isDirectory)
        self.syncFolder = syncFolder
    }

    // The ids that have a stamp. Anything that isn't a plain file there is no stamp, and a folder
    // that can't be read throws, which leaves every module with nothing allowed.
    func read() throws(FileError) -> Set<String> {
        let path = folder.path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else {
            if errno == ENOENT { return [] }
            throw .system(.check, path: path, code: errno)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw .system(.check, path: path, code: ENOTDIR)
        }
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            throw FileError(error, call: .read, path: path)
        }
        return Set(names.filter { ModuleManifest.isValidID($0) && isStamp($0) })
    }

    // Makes the module's stamp, or leaves the one it has.
    func make(_ id: String) throws(FileError) {
        guard ModuleManifest.isValidID(id) else { return }
        try ModuleStoreFiles.makePrivate(folder)
        let path = path(id)
        let file = open(path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw .system(.save, path: path, code: errno) }
        close(file)
    }

    // Deletes the module's stamp and says whether there was one, as one that isn't there, or that
    // has no folder to be in, is as good as deleted.
    @discardableResult
    func delete(_ id: String) throws(FileError) -> Bool {
        guard ModuleManifest.isValidID(id) else { return false }
        let path = path(id)
        if unlink(path) == 0 { return true }
        if errno == ENOENT || errno == ENOTDIR { return false }
        throw .system(.remove, path: path, code: errno)
    }

    // Asks the disk to keep every delete so far, and waits for its answer, as until then a power
    // cut can bring the stamp back. It takes a few milliseconds, so it's never called on the main
    // actor.
    func sync() throws {
        try syncFolder(folder.path(percentEncoded: false))
    }

    private func isStamp(_ id: String) -> Bool {
        var info = stat()
        return lstat(path(id), &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func path(_ id: String) -> String {
        folder.appending(path: id, directoryHint: .notDirectory).path(percentEncoded: false)
    }
}
