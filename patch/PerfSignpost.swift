import Foundation
import os

/// Performance timing: os_signpost intervals for Instruments plus a
/// RunLog line per measurement so timings are visible on device.
/// Only durations and counts are logged, never search terms or accounts.
enum PerfSignpost {
    private static let signposter = OSSignposter(subsystem: "wow.caicai.coda", category: "performance")
    static let launchStart = ContinuousClock.now

    static func mark(_ scene: String, _ stage: String, since start: ContinuousClock.Instant = launchStart) {
        let ms = durationMs(since: start)
        signposter.emitEvent("perf", "\(scene) \(stage) \(ms)ms")
        log(scene, stage, ms)
    }

    // Begin/end pairs for user-triggered work: duration is measured from
    // the trigger, not from launch. Ending removes the pending entry, so
    // repeated completion callbacks for the same opening log only once.
    private static let pendingLock = NSLock()
    private static var pending: [String: ContinuousClock.Instant] = [:]

    static func begin(_ key: String) {
        pendingLock.lock()
        pending[key] = ContinuousClock.now
        pendingLock.unlock()
    }

    static func end(_ scene: String, _ stage: String, key: String) {
        pendingLock.lock()
        let start = pending.removeValue(forKey: key)
        pendingLock.unlock()
        guard let start else { return }
        mark(scene, stage, since: start)
    }

    static func measure<T>(_ scene: String, _ stage: String,
                           _ work: () async throws -> T) async rethrows -> T {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval("perf", id: id, "\(scene) \(stage)")
        let start = ContinuousClock.now
        defer {
            signposter.endInterval("perf", state)
            log(scene, stage, durationMs(since: start))
        }
        return try await work()
    }

    private static func durationMs(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        return Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
    }

    private static func log(_ scene: String, _ stage: String, _ ms: Int) {
        if ms > 50 {
            RunLog.warning(.performance, "[性能] \(scene) \(stage) \(ms)ms")
        } else {
            RunLog.info(.performance, "[性能] \(scene) \(stage) \(ms)ms")
        }
    }
}
