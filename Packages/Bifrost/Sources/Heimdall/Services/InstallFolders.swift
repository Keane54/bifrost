import BifrostFoundation
import Foundation

// Where installed modules keep their files: Modules/installed/<id>/<name>/, one folder for each
// version, named by the first 16 hex characters of the manifest's SHA-256. The manifest holds
// codeSha256, so the name stands for the pair, and a version folder never changes once it's in
// place. New files go into a .staging-<UUID> folder beside the versions first, and only move into
// place once they've been synced and read back. Saving installed.json is what moves a module onto
// a new version, so a crash at any point leaves the record naming complete folders, and tidy
// clears everything else at the next open.
//
// Every path is built from an id ModuleManifest.isValidID takes and a 16 hex name, the folders
// are made and opened without following a link, and every remove goes through the open folder
// that holds the item, never a path, so a link goes as a link and nothing outside
// Modules/installed is ever written or deleted. Folders are 0700 and files 0600.
package enum InstallFolders {
    private static let stagingPrefix = ".staging-"
    private static let nameLength = 16
    private static let hashLength = 64

    package static func root(in support: URL) -> URL {
        support.appending(path: "Modules", directoryHint: .isDirectory)
            .appending(path: "installed", directoryHint: .isDirectory)
    }

    package static func folderName(manifestSha256: String) -> String {
        String(manifestSha256.prefix(nameLength))
    }

    // The path a start reads a version's files from, with no trailing slash.
    static func path(id: String, folder: String, in support: URL) -> String {
        "\(rootPath(in: support))/\(id)/\(folder)"
    }

    // True for a name folderName gives a real SHA-256: 16 lower-case hex characters.
    static func isFolderName(_ name: String) -> Bool {
        isLowerHex(name, count: nameLength)
    }

    // True for a SHA-256 in the form ModuleCode.sha256 writes.
    static func isHash(_ text: String) -> Bool {
        isLowerHex(text, count: hashLength)
    }

    static func isLowerHex(_ text: String, count: Int) -> Bool {
        text.utf8.count == count
            && text.utf8.allSatisfy {
                (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                    || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
            }
    }

    // Writes both files into a new staging folder, syncs each file and the folder, reads them
    // back through ModuleFolder and checks both hashes, then moves the folder into place and
    // syncs the folder that now holds it. A version folder that's already there with the same
    // hashes is kept, as a second try after the record's save failed would find one, and one
    // whose files have changed is swapped out in a single step. Gives the version folder's
    // name, or couldntSave with the staging folder taken away again.
    @concurrent package static func stage(
        _ files: ModuleFiles, id: String, in support: URL
    ) async -> Result<String, InstallRefusal> {
        let name = folderName(manifestSha256: files.manifestSha256)
        guard ModuleManifest.isValidID(id), isFolderName(name),
            let folder = openModuleFolder(id, in: support)
        else { return .failure(.couldntSave) }
        defer { close(folder) }
        let staging = stagingPrefix + UUID().uuidString
        let placed =
            write(files, into: staging, in: folder)
            && place(staging, as: name, in: folder, files: files)
        // After a plain rename nothing's left at the staging name, and after a swap the folder
        // that used to have the version's name is, so it goes here either way.
        removeEntry(staging, in: folder)
        return placed ? .success(name) : .failure(.couldntSave)
    }

    // Takes a module's folder away with every version in it, as Remove does.
    @concurrent package static func remove(id: String, in support: URL) async {
        guard ModuleManifest.isValidID(id), let modules = openModules(in: support) else { return }
        defer { close(modules) }
        guard let installed = openFolder("installed", in: modules) else { return }
        defer { close(installed) }
        removeEntry(id, in: installed)
    }

    // Takes one version folder of a module away, as an update does with the version the record
    // no longer names once it's saved, and as an update that was called off does with the
    // folder it had just put in.
    @concurrent package static func remove(version name: String, id: String, in support: URL)
        async
    {
        guard ModuleManifest.isValidID(id), isFolderName(name),
            let modules = openModules(in: support)
        else { return }
        defer { close(modules) }
        guard let installed = openFolder("installed", in: modules) else { return }
        defer { close(installed) }
        guard let folder = openFolder(id, in: installed) else { return }
        defer { close(folder) }
        removeEntry(name, in: folder)
    }

    // Keeps only the version folders the record names, for each id, and takes everything else
    // under Modules/installed away: a staging folder or a finished version a crash left before
    // the record named it, a version two updates old, a module with no record, and a link
    // anywhere in place of a folder. An id in leaving keeps its whole folder whatever keeping
    // says, as the record holds an entry for it that this build couldn't read.
    @concurrent package static func tidy(
        keeping: [String: Set<String>], leaving: Set<String> = [], in support: URL
    ) async {
        guard let modules = openModules(in: support) else { return }
        defer { close(modules) }
        guard let installed = openFolder("installed", in: modules) else {
            // A link or a file in place of the folder holds nothing of Bifrost's, so it goes.
            if let found = kind(of: "installed", in: modules), found != S_IFDIR {
                unlinkat(modules, "installed", 0)
            }
            return
        }
        defer { close(installed) }
        for id in names(in: installed) {
            let named = ModuleManifest.isValidID(id) && (leaving.contains(id) || keeping[id] != nil)
            guard named else {
                removeEntry(id, in: installed)
                continue
            }
            switch kind(of: id, in: installed) {
            case .some(S_IFDIR):
                // The record still names this folder, so one that won't open just now (with no
                // descriptors left, say) waits for the next open rather than going.
                guard let kept = keeping[id], !leaving.contains(id),
                    let folder = openFolder(id, in: installed)
                else { continue }
                defer { close(folder) }
                tidyVersions(folder, keeping: kept)
            case nil:
                // Couldn't look at it, so it stays until an open that can.
                continue
            default:
                // A link or a file in place of the module's folder holds nothing of Bifrost's.
                removeEntry(id, in: installed)
            }
        }
    }

    // Takes everything out of one module's open folder apart from the version folders kept.
    private static func tidyVersions(_ folder: Int32, keeping kept: Set<String>) {
        for name in names(in: folder) {
            if isFolderName(name), kept.contains(name) {
                // A kept version stays as a folder, and one Bifrost couldn't look at stays too.
                let found = kind(of: name, in: folder)
                if found == nil || found == S_IFDIR { continue }
            }
            removeEntry(name, in: folder)
        }
    }

    // Modules/installed as a path.
    private static func rootPath(in support: URL) -> String {
        plainPath(root(in: support))
    }

    // The folder's path with no trailing slash, the form a start's entry gives and the open of
    // the Modules folder takes.
    private static func plainPath(_ folder: URL) -> String {
        let path = folder.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    // Opens Modules/installed/<id>, making each level that isn't there yet. The Modules folder
    // follows the rules every store under it keeps, while installed and the id's folder are
    // opened without following a link, so a link in place of either never sends a write outside.
    private static func openModuleFolder(_ id: String, in support: URL) -> Int32? {
        do throws(FileError) {
            try ModuleStoreFiles.makePrivate(root(in: support).deletingLastPathComponent())
        } catch {
            return nil
        }
        guard let modules = openModules(in: support) else { return nil }
        defer { close(modules) }
        guard let installed = openPrivateFolder("installed", in: modules) else { return nil }
        defer { close(installed) }
        return openPrivateFolder(id, in: installed)
    }

    // Opens the Modules folder that holds installed, as the stores under it reach it, or gives
    // nil when it isn't there.
    private static func openModules(in support: URL) -> Int32? {
        let modules = open(
            plainPath(root(in: support).deletingLastPathComponent()),
            O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        return modules >= 0 ? modules : nil
    }

    // Opens the folder with this name, making it with mode 0700 when it isn't there and setting
    // one from before back to it. A link or a file in its place is refused rather than followed.
    // A folder it makes is synced into its parent, as the version folder is after its rename, so
    // installed and a new id's folder are on disk before the record can name anything in them.
    private static func openPrivateFolder(_ name: String, in parent: Int32) -> Int32? {
        if mkdirat(parent, name, 0o700) == 0 {
            guard fsync(parent) == 0 else { return nil }
        } else if errno != EEXIST {
            return nil
        }
        guard let folder = openFolder(name, in: parent) else { return nil }
        guard fchmod(folder, 0o700) == 0 else {
            close(folder)
            return nil
        }
        return folder
    }

    // Opens the folder with this name in the open folder, or gives nil for a link, a file or
    // nothing there.
    private static func openFolder(_ name: String, in parent: Int32) -> Int32? {
        let folder = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        return folder >= 0 ? folder : nil
    }

    // Makes the staging folder and writes both files into it, synced, then reads them back and
    // checks they hash to what the install read.
    private static func write(
        _ files: ModuleFiles, into staging: String, in folder: Int32
    ) -> Bool {
        guard let target = makeFolder(staging, in: folder) else { return false }
        defer { close(target) }
        return write(files.manifestBytes, named: ModuleFolder.manifestName, in: target)
            && write(files.code, named: ModuleFolder.codeName, in: target)
            && fsync(target) == 0 && holds(files, folder: target)
    }

    // A new folder with mode 0700, opened without following a link.
    private static func makeFolder(_ name: String, in parent: Int32) -> Int32? {
        guard mkdirat(parent, name, 0o700) == 0 else { return nil }
        return openPrivateFolder(name, in: parent)
    }

    // A new file with mode 0600, synced the way the stores sync theirs. The open never takes a
    // file or a link that's already there.
    private static func write(_ data: Data, named name: String, in folder: Int32) -> Bool {
        let file = openat(
            folder, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        defer { close(file) }
        guard fchmod(file, 0o600) == 0 else { return false }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        do {
            try handle.write(contentsOf: data)
            try WriteSteps.system.sync(handle)
            return true
        } catch {
            return false
        }
    }

    // True when the open folder's two files read back as the bytes the install read, which are
    // ones it has already held to the inventory.
    private static func holds(_ files: ModuleFiles, folder: Int32) -> Bool {
        let read = ModuleFolder.read(in: folder, limits: .standard, inventory: nil)
        guard case .success(let read) = read else { return false }
        return read.manifestSha256 == files.manifestSha256 && read.codeSha256 == files.codeSha256
    }

    // Puts the staging folder in place under the version's name, in the id's open folder. A
    // version folder already there with the same files stays as it is. One that fails the check
    // is swapped with the staging folder in one step, so the name holds a complete folder at
    // every moment, even when the check failed on a good one for a passing reason, and the old
    // copy ends up at the staging name. A link or a file at the name holds nothing worth keeping,
    // so it goes first. Either way the caller removes whatever is left at the staging name, and
    // the plain rename never replaces anything, so a folder that turns up meanwhile isn't lost.
    private static func place(
        _ staging: String, as name: String, in folder: Int32, files: ModuleFiles
    ) -> Bool {
        let flags: Int32
        switch kind(of: name, in: folder) {
        case nil:
            flags = RENAME_EXCL
        case S_IFDIR?:
            if let existing = openFolder(name, in: folder) {
                defer { close(existing) }
                if holds(files, folder: existing) { return true }
            }
            flags = RENAME_SWAP
        default:
            removeEntry(name, in: folder)
            flags = RENAME_EXCL
        }
        return renameatx_np(folder, staging, folder, name, UInt32(flags)) == 0
            && fsync(folder) == 0
    }

    // The type bits of the named item in the open folder (S_IFDIR, S_IFLNK and so on) with no
    // link followed, or nil when nothing's there or the look fails.
    private static func kind(of name: String, in folder: Int32) -> mode_t? {
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return info.st_mode & S_IFMT
    }

    // Takes the named item in the open folder away without following a link. A file or a link
    // is unlinked, and a folder is emptied through its own descriptor and then removed, so a link
    // swapped in at any level goes as a link and what it points at stays. Anything that fails
    // is left for the tidy at the next open.
    private static func removeEntry(_ name: String, in parent: Int32) {
        guard let found = kind(of: name, in: parent) else { return }
        guard found == S_IFDIR else {
            unlinkat(parent, name, 0)
            return
        }
        guard let folder = openFolder(name, in: parent) else { return }
        for child in names(in: folder) { removeEntry(child, in: folder) }
        close(folder)
        unlinkat(parent, name, AT_REMOVEDIR)
    }

    // The names in the open folder, with no "." and "..". A read that fails part way gives the
    // names read so far, which only leaves the rest for the tidy at the next open.
    private static func names(in folder: Int32) -> [String] {
        let copy = dup(folder)
        guard copy >= 0 else { return [] }
        guard let stream = fdopendir(copy) else {
            close(copy)
            return []
        }
        defer { closedir(stream) }
        // The copy shares the descriptor's read position, so the list starts from the start.
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { buffer in
                String(decoding: buffer.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }
}
