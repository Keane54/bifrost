// Whether a program of this user works in a folder: it stands in there, or has a file or a folder
// of it open. macOS gives the path where each one is now, so a program that was in a copy before it
// moved shows up at its new path. It can't see a program of another user, or a file that's only
// mapped into memory.
import Darwin

enum OpenFiles {
    static func any(in folder: String) -> Bool {
        guard let folder = RealPath.of(folder) else { return false }
        func isInside(_ path: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
        return processes().contains { pid in
            workingFolder(pid).map(isInside) == true || openPaths(pid).contains(where: isInside)
        }
    }

    private static func processes() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 256)
        let count = pids.withUnsafeMutableBytes {
            proc_listallpids($0.baseAddress, Int32($0.count))
        }
        return Array(pids.prefix(Int(max(count, 0))))
    }

    private static func workingFolder(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return text(&info.pvi_cdir.vip_path)
    }

    private static func openPaths(_ pid: pid_t) -> [String] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        // Some room for files that it opens in the meantime.
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        let filled = files.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        return files.prefix(Int(max(filled, 0)) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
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
