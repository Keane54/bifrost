// What a child process has used so far, from one proc_pid_rusage read: its physical footprint in
// bytes and its user and system CPU time added together.
package struct HostUsage: Sendable, Equatable {
    package let footprint: UInt64
    package let cpuTime: Duration

    package init(footprint: UInt64, cpuTime: Duration) {
        self.footprint = footprint
        self.cpuTime = cpuTime
    }
}
