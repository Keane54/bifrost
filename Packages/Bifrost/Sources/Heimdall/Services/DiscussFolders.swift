import Foundation

// The folders Discuss won't start a session in: the roots that hold module data (Modules/ and
// the module job folders), each module's own folder, and anything inside them. A module can write
// module data, and its author wrote its folder, so a CLAUDE.md, settings or a hook there would
// steer the session. The check goes by file identity, the device and inode, rather than by path
// text, so a link, a path through ".." or another spelling of the same folder can't get a folder
// past it.
package enum DiscussFolders {
    // True when the folder, once its links are resolved, is a root or has one among its
    // ancestors. A folder that can't be resolved or read is refused too, as nothing can vouch for
    // it, while a root that isn't there yet can't hold anything, so it's skipped.
    package static func isRefused(_ folder: URL, roots: [URL]) -> Bool {
        let rootIDs = Set(roots.compactMap { identity(of: $0.path(percentEncoded: false)) })
        guard var path = realPath(folder.path(percentEncoded: false)) else { return true }
        while true {
            guard let id = identity(of: path) else { return true }
            if rootIDs.contains(id) { return true }
            if path == "/" { return false }
            path = parent(of: path)
        }
    }

    // isRefused off the main actor, as it reads the disk.
    @concurrent package static func refuses(_ folder: URL, roots: [URL]) async -> Bool {
        isRefused(folder, roots: roots)
    }

    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    // stat follows links, so a root that's a link gives the folder it points at.
    private static func identity(of path: String) -> FileID? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // A real path has no link, ".", ".." or doubled "/" in it, so its parent is everything
    // before its last "/".
    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }
}
