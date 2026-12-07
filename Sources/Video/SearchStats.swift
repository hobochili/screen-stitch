import Foundation

// Counts and timings from a worker, for measuring the search. Off unless SCREEN_STITCH_STATS names a file, which each
// worker appends one line of JSON to as it exits.
enum SearchStats {
    static let file = ProcessInfo.processInfo.environment["SCREEN_STITCH_STATS"]
    static let isOn = file != nil

    nonisolated(unsafe) static var counts: [String: Int] = [:]
    nonisolated(unsafe) static var seconds: [String: Double] = [:]
    nonisolated(unsafe) static var notes: [String: String] = [:]
    static let started = Date().timeIntervalSince1970

    static func count(_ name: String, _ amount: Int = 1) {
        guard isOn else { return }
        counts[name, default: 0] += amount
    }

    static func time<T>(_ name: String, _ work: () throws -> T) rethrows -> T {
        guard isOn else { return try work() }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { seconds[name, default: 0] += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9 }
        return try work()
    }

    // Marks the first time something happened, in seconds since the worker started.
    static func first(_ name: String) {
        guard isOn, seconds["first " + name] == nil else { return }
        seconds["first " + name] = Date().timeIntervalSince1970 - started
    }

    static func write() {
        guard let file else { return }
        let line: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier, "started": started, "ended": Date().timeIntervalSince1970,
            "counts": counts, "seconds": seconds, "notes": notes,
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(0x0A)
        let handle = open(file, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard handle >= 0 else { return }
        _ = data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
        close(handle)
    }
}
