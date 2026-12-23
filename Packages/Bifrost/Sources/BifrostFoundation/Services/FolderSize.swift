import Foundation

package enum FolderSize {
    // The space on the disk of all files below the folder, as du gives it. The walk doesn't follow
    // a link. nil when the folder isn't there. A walk of many files takes time, so it runs on the
    // blocking executor.
    package static func of(_ folder: URL) -> UInt64? {
        var isFolder: ObjCBool = false
        guard
            FileManager.default.fileExists(
                atPath: folder.path(percentEncoded: false), isDirectory: &isFolder),
            isFolder.boolValue
        else { return nil }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard
            let walk = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: Array(keys), options: [],
                errorHandler: { _, _ in true })
        else { return nil }
        var total: UInt64 = 0
        for case let file as URL in walk {
            guard let values = try? file.resourceValues(forKeys: keys),
                values.isRegularFile == true, let size = values.totalFileAllocatedSize
            else { continue }
            total += UInt64(max(size, 0))
        }
        return total
    }
}
