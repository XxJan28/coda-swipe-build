import Foundation
import os
import Testing
@testable import CodaCore

@Suite("Download progress throttle concurrency")
struct DownloadThrottleTests {
    @Test func throttlesWithinWindowAndAlwaysReportsComplete() {
        var throttle = ProgressThrottle()
        let t0 = Date(timeIntervalSince1970: 1000)
        let first = throttle.shouldReport(token: "a", now: t0, complete: false)
        #expect(first)
        let throttled = throttle.shouldReport(token: "a", now: t0.addingTimeInterval(0.1), complete: false)
        #expect(!throttled)
        let complete = throttle.shouldReport(token: "a", now: t0.addingTimeInterval(0.1), complete: true)
        #expect(complete)
        throttle.clear(token: "a")
        let afterClear = throttle.shouldReport(token: "a", now: t0.addingTimeInterval(0.1), complete: false)
        #expect(afterClear)
    }

    /// Hammers the locked throttle from many queues like the two session
    /// delegate queues do; meaningful under Thread Sanitizer.
    @Test func concurrentAccessUnderLock() async {
        let lock = OSAllocatedUnfairLock(initialState: ProgressThrottle())
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    for i in 0..<500 {
                        lock.withLock {
                            _ = $0.shouldReport(token: "t\(worker % 4)", now: Date(),
                                                complete: i % 97 == 0)
                        }
                        if i % 131 == 0 { lock.withLock { $0.clear(token: "t\(worker % 4)") } }
                    }
                }
            }
        }
    }
}
