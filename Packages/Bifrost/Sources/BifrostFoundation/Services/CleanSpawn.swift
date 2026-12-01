import Darwin

// A child that CleanSpawn started, with the parent's ends of its three pipes. The ends don't
// block and close on exec, and a write to stdin fails with EPIPE rather than raising SIGPIPE.
package struct SpawnedChild: Sendable {
    package let pid: pid_t
    package let stdin: Int32
    package let stdout: Int32
    package let stderr: Int32
}

// Why a spawn failed: the error number and the call that gave it.
package struct SpawnError: Error, Equatable, Sendable {
    package let code: Int32
    package let step: String

    package init(code: Int32, step: String) {
        self.code = code
        self.step = step
    }
}

// Owns a posix_spawnattr_t and destroys it when it goes.
package final class SpawnAttributes {
    private var raw: posix_spawnattr_t?

    init() throws(SpawnError) {
        var raw: posix_spawnattr_t?
        let code = posix_spawnattr_init(&raw)
        guard code == 0 else { throw SpawnError(code: code, step: "posix_spawnattr_init") }
        self.raw = raw
    }

    deinit { posix_spawnattr_destroy(&raw) }

    // Hands the attributes to a call that reads or changes them.
    func withPointer<Value>(_ body: (UnsafeMutablePointer<posix_spawnattr_t?>) -> Value) -> Value {
        withUnsafeMutablePointer(to: &raw, body)
    }

    fileprivate func set(
        _ step: String, _ call: (UnsafeMutablePointer<posix_spawnattr_t?>) -> Int32
    ) throws(SpawnError) {
        let code = withPointer(call)
        if code != 0 { throw SpawnError(code: code, step: step) }
    }
}

// A posix_spawn start for a child that should get nothing from Bifrost but its three pipes.
// Foundation's Process can't reset the signal handlers or the mask, so a child would start with
// whatever Bifrost ignores or blocks. This start resets both, closes every other descriptor, runs
// the child at the QoS it's given (utility unless the caller says otherwise) with an empty
// environment, in the folder /. It's the flag set of the PTY start without POSIX_SPAWN_SETEXEC.
package enum CleanSpawn {
    package static func attributes(qos: qos_class_t) throws(SpawnError) -> SpawnAttributes {
        let attributes = try SpawnAttributes()
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        try attributes.set("posix_spawnattr_setflags") {
            posix_spawnattr_setflags($0, Int16(flags))
        }
        var all = sigset_t()
        sigfillset(&all)
        try attributes.set("posix_spawnattr_setsigdefault") {
            posix_spawnattr_setsigdefault($0, &all)
        }
        var none = sigset_t()
        sigemptyset(&none)
        try attributes.set("posix_spawnattr_setsigmask") { posix_spawnattr_setsigmask($0, &none) }
        try attributes.set("posix_spawnattr_set_qos_class_np") {
            posix_spawnattr_set_qos_class_np($0, qos)
        }
        return attributes
    }

    // Starts the program at an absolute path. The parent's pipe ends are set up before the spawn,
    // so a failed start leaves nothing open and a running child never shares them.
    package static func start(
        _ executable: String, arguments: [String] = [], qos: qos_class_t = QOS_CLASS_UTILITY
    ) throws(SpawnError) -> SpawnedChild {
        // The child starts in /, so a relative path would mean something else to it.
        guard executable.hasPrefix("/") else { throw SpawnError(code: ENOENT, step: "path") }
        let attributes = try attributes(qos: qos)
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions), "posix_spawn_file_actions_init")
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(
            posix_spawn_file_actions_addchdir(&actions, "/"), "posix_spawn_file_actions_addchdir")

        // In pairs: stdin's read and write ends, then stdout's, then stderr's. Whatever is still
        // in the list when the start returns gets closed.
        var ends: [Int32] = []
        defer { for end in ends { Darwin.close(end) } }
        for _ in 0..<3 {
            var pair: [Int32] = [-1, -1]
            guard pipe(&pair) == 0 else { throw SpawnError(code: errno, step: "pipe") }
            ends += pair
            // Another thread can spawn at any moment, and a child of that one mustn't keep these.
            for end in pair { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        }
        let (input, output, errors) = (ends[1], ends[2], ends[4])
        for end in [input, output, errors] {
            guard fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK) == 0 else {
                throw SpawnError(code: errno, step: "fcntl")
            }
        }
        guard fcntl(input, F_SETNOSIGPIPE, 1) == 0 else {
            throw SpawnError(code: errno, step: "fcntl")
        }
        for (end, target) in [(ends[0], Int32(0)), (ends[3], 1), (ends[5], 2)] {
            try check(
                posix_spawn_file_actions_adddup2(&actions, end, target),
                "posix_spawn_file_actions_adddup2")
        }

        let argv: [UnsafeMutablePointer<CChar>?] =
            ([executable] + arguments).map { strdup($0) } + [nil]
        defer { for argument in argv { free(argument) } }
        let environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let code = attributes.withPointer { pointer in
            posix_spawn(&pid, executable, &actions, pointer, argv, environment)
        }
        try check(code, "posix_spawn")
        // The child has its own copies now, so only the parent's ends stay open.
        ends = [ends[0], ends[3], ends[5]]
        return SpawnedChild(pid: pid, stdin: input, stdout: output, stderr: errors)
    }

    private static func check(_ code: Int32, _ step: String) throws(SpawnError) {
        if code != 0 { throw SpawnError(code: code, step: step) }
    }
}
