import BifrostFoundation
import Foundation

// The stamps that vouch for what heimdall.json says a module may do: an empty file,
// <support>/module-grants/<id>, for each module with anything allowed. A record with no stamp
// allows nothing, so taking something away only has to delete a file, which still works on a disk
// too full to save the record (docs/behaviour/stores.md). Each call is one small file system call
// on the current thread, so a stamp goes in the same turn as the change that takes it.
struct GrantStamps: Sendable {
    let folder: URL

    init(support: URL) {
        folder = support.appending(path: "module-grants", directoryHint: .isDirectory)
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

    // Deletes the module's stamp. One that isn't there is as good as deleted.
    func delete(_ id: String) throws(FileError) {
        guard ModuleManifest.isValidID(id) else { return }
        let path = path(id)
        guard unlink(path) != 0, errno != ENOENT else { return }
        throw .system(.remove, path: path, code: errno)
    }

    private func isStamp(_ id: String) -> Bool {
        var info = stat()
        return lstat(path(id), &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func path(_ id: String) -> String {
        folder.appending(path: id, directoryHint: .notDirectory).path(percentEncoded: false)
    }
}
