import Darwin

enum MainThreadSampling {
    /// User plus system CPU time a thread has used, or nil if the kernel does not answer.
    static func cpuMicroseconds(_ thread: thread_act_t) -> Int64? {
        guard thread != 0 else { return nil }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int64(info.user_time.seconds + info.system_time.seconds) * 1_000_000
            + Int64(info.user_time.microseconds + info.system_time.microseconds)
    }

    static func oneMinuteLoadAverage() -> Double? {
        var load = [Double](repeating: 0, count: 1)
        return getloadavg(&load, 1) == 1 ? load[0] : nil
    }
}
