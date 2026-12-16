import Darwin

// The kernel counts a process's CPU time in Mach time units (proc_pid_rusage's ri_user_time and
// ri_system_time), and the time base turns them into nanoseconds. It's 1/1 on Intel Macs and
// 125/3 on Apple silicon, so the units are never taken as nanoseconds as they are.
package enum MachTime {
    package static func duration(ticks: UInt64) -> Duration {
        guard timebase.denom > 0 else { return .zero }
        let nanoseconds = Double(ticks) * Double(timebase.numer) / Double(timebase.denom)
        // Only a count of centuries would pass Int64's nanoseconds, but the conversion would trap.
        guard nanoseconds < Double(Int64.max) else { return .nanoseconds(Int64.max) }
        return .nanoseconds(Int64(nanoseconds))
    }

    private static let timebase: mach_timebase_info_data_t = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return base
    }()
}
