// The read of a PathStamp from the disk, as Model does no I/O.
import Darwin
import Foundation

extension PathStamp {
    // The stamp of what's at the path now.
    package init(_ path: String) {
        var info = stat()
        exists = lstat(path, &info) == 0
        if !exists { info = stat() }
        mode = UInt16(info.st_mode)
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modified = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}
