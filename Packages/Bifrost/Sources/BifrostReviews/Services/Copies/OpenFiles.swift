// Whether a program of this user works in a folder: it stands in there, or has a file or a folder
// of it open. macOS gives the path where each one is now, so a program that was in a copy before it
// moved shows up at its new path. It can't see a program of another user, or a file that's only
// mapped into memory.
import BifrostFoundation
import Darwin
import Foundation

struct OpenFiles: Sendable {
    enum Answer: Sendable {
        case path(String)
        // macOS gives no path, with its error number.
        case failed(Int32)
    }

    // Where a program stands, and the path of one of its open files. The sandbox of the tests hides
    // some folders of this Mac from them, so the tests put their own reads here.
    var folder: @Sendable (pid_t) -> Answer = OpenFiles.readFolder
    var file: @Sendable (pid_t, Int32) -> Answer = OpenFiles.readFile

    func any(in folder: String) -> Bool {
        // With no real path there's nothing to compare with, so it counts as open.
        guard let folder = RealPath.of(folder) else { return true }
        func isInside(_ path: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }
        guard let pids = Self.processes() else { return true }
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

    // Anything about a program of this user that can't be read counts as one that uses the folder,
    // unless the program has just ended (ESRCH) or closed the file (EBADF), or what it had open
    // isn't there any more (ENOENT). That last one is a terminal that was closed: macOS takes it
    // away from every program that goes on, such as a server you forgot. A file in a copy that's
    // here can't be that.
    private func uses(_ pid: pid_t, _ isInside: (String) -> Bool) -> Bool {
        var who = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &who, size) == size else {
            return errno != ESRCH
        }
        guard who.pbsi_uid == getuid() else { return false }
        switch folder(pid) {
        case .path(let path): if isInside(path) { return true }
        case .failed(let code): return code != ESRCH
        }
        guard let files = Self.openFiles(pid) else { return errno != ESRCH }
        return files.contains { number in
            switch file(pid, number) {
            case .path(let path): isInside(path)
            case .failed(ESRCH), .failed(EBADF), .failed(ENOENT): false
            case .failed(EPERM): !Self.isSystemService(pid)
            case .failed: true
            }
        }
    }

    // A few services of macOS always have files open that it shows nobody, such as the ones for
    // Screen Time and for the places you've been. Holding on to those would keep every copy for
    // good. Only the services count, by where macOS keeps them, and nobody can put a program there.
    // Terminal, TextEdit and the other apps of macOS are somewhere else.
    static func isSystemService(_ pid: pid_t) -> Bool {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        guard length > 0 else { return false }
        let program = String(decoding: path.prefix(Int(length)), as: UTF8.self)
        return program.hasPrefix("/System/Library/") || program.hasPrefix("/usr/libexec/")
    }

    // The numbers of the files and folders that the program has open. nil when macOS doesn't list
    // them.
    private static func openFiles(_ pid: pid_t) -> [Int32]? {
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
        return files.prefix(Int(filled) / stride)
            .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) }.map(\.proc_fd)
    }

    static func readFolder(_ pid: pid_t) -> Answer {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else {
            return .failed(errno)
        }
        return .path(text(&info.pvi_cdir.vip_path))
    }

    static func readFile(_ pid: pid_t, _ number: Int32) -> Answer {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, number, PROC_PIDFDVNODEPATHINFO, &info, size) == size else {
            return .failed(errno)
        }
        return .path(text(&info.pvip.vip_path))
    }

    // A path that macOS gives as a fixed row of bytes with a zero at its end.
    private static func text<Bytes>(_ bytes: inout Bytes) -> String {
        withUnsafeBytes(of: &bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
