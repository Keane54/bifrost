// Whether a program of this user works in a folder: it stands in there, or has a file or a folder
// of it open. macOS gives the path where each one is now, so a program that was in a copy before it
// moved shows up at its new path. It can't see a program of another user, or a file that's only
// mapped into memory.
import BifrostFoundation
import Darwin

enum OpenFiles {
    static func any(in folder: String) -> Bool {
        // With no real path there's nothing to compare with, so it counts as open.
        guard let folder = RealPath.of(folder) else { return true }
        func isInside(_ path: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
        guard let pids = processes() else { return true }
        return pids.contains { uses($0, isInside) }
    }

    // nil when macOS gives no list, which says nothing about what's open.
    private static func processes() -> [pid_t]? {
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 256)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        return count > 0 ? Array(pids.prefix(Int(count))) : nil
    }

    // A program that can't be read counts as one that uses the folder, unless it has just ended or
    // is another user's.
    private static func uses(_ pid: pid_t, _ isInside: (String) -> Bool) -> Bool {
        var who = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &who, size) == size else {
            return errno != ESRCH
        }
        guard who.pbsi_uid == getuid() else { return false }
        var folder = proc_vnodepathinfo()
        let length = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &folder, length) == length {
            if isInside(text(&folder.pvi_cdir.vip_path)) { return true }
        } else if errno != EPERM {
            return errno != ESRCH
        }
        // EPERM: it stands in a folder that Bifrost itself may not read, so not in the copy. The
        // sandbox of the tests does that to a program in ~/.claude.
        guard let paths = openPaths(pid) else { return errno != ESRCH }
        return paths.contains(where: isInside)
    }

    // The files and folders that the program has open. nil when macOS doesn't list them.
    private static func openPaths(_ pid: pid_t) -> [String]? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        // Some room for files that it opens in the meantime.
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        errno = 0
        let filled = files.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        // Nothing and no error: every file is closed, as in some background programs, or in one
        // that's just ending.
        guard filled > 0 || errno == 0 else { return nil }
        return files.prefix(Int(filled) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            // macOS keeps the paths of a few private places to itself, and closed ones fail too.
            // Neither is a file of the copy.
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size
            else { return nil }
            return text(&info.pvip.vip_path)
        }
    }

    // A path that macOS gives as a fixed row of bytes with a zero at its end.
    private static func text<Bytes>(_ bytes: inout Bytes) -> String {
        withUnsafeBytes(of: &bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
