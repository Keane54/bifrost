import BifrostFoundation
import Foundation

// The identity, the size and the change times of the item at a path (lstat), or a missing item.
// A write, a new file or a delete at the path gives another stamp. The safety net of the worktree
// compares them (WorkingCopies.unknownChanges).
package struct PathStamp: Sendable, Equatable {
    // The device is not in the compare: a volume can get another number after a reboot, and the
    // inode and the times tell a changed file.
    package static func == (left: PathStamp, right: PathStamp) -> Bool {
        left.exists == right.exists && left.mode == right.mode && left.inode == right.inode
            && left.size == right.size && left.modified == right.modified
            && left.modifiedNanoseconds == right.modifiedNanoseconds
            && left.changed == right.changed
            && left.changedNanoseconds == right.changedNanoseconds
    }

    let exists: Bool
    let mode: UInt16
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modified: Int
    let modifiedNanoseconds: Int
    let changed: Int
    let changedNanoseconds: Int

    var isFile: Bool { exists && mode & UInt16(S_IFMT) == UInt16(S_IFREG) }

    var isEmptyFile: Bool { isFile && size == 0 }

    // The mode that git gives a file like this one, or nil for anything but a file.
    var gitMode: String? {
        isFile ? mode & UInt16(S_IXUSR) == 0 ? "100644" : "100755" : nil
    }

    // When its content was last written.
    var written: Date {
        Date(timeIntervalSince1970: Double(modified) + Double(modifiedNanoseconds) / 1e9)
    }

    // The stored form: nine whole numbers (a list). nil when the list is not one stamp. A stamp
    // keeps its meaning after a restart of Bifrost: the device, the inode and the times are
    // those of the file system.
    package var stored: JSONValue {
        .array([
            .int(exists ? 1 : 0), .int(Int(mode)), .int(Int(device)),
            .int(Int(bitPattern: UInt(inode))), .int(Int(size)), .int(modified),
            .int(modifiedNanoseconds), .int(changed), .int(changedNanoseconds),
        ])
    }

    package init?(stored value: JSONValue) {
        guard let list = value.array, list.count == 9 else { return nil }
        let numbers = list.compactMap(\.wholeNumber)
        guard numbers.count == 9, let mode = UInt16(exactly: numbers[1]) else { return nil }
        exists = numbers[0] == 1
        self.mode = mode
        device = Int64(numbers[2])
        inode = UInt64(UInt(bitPattern: numbers[3]))
        size = Int64(numbers[4])
        modified = numbers[5]
        modifiedNanoseconds = numbers[6]
        changed = numbers[7]
        changedNanoseconds = numbers[8]
    }
}
