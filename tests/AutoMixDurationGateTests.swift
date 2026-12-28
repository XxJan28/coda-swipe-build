import Foundation
import Testing
@testable import CodaCore

@Suite("AutoMix duration gate")
struct AutoMixDurationGateTests {
    @Test func rejectsAbnormalDurations() {
        #expect(!AutoMixDurationGate.accepts(.nan))
        #expect(!AutoMixDurationGate.accepts(.infinity))
        #expect(!AutoMixDurationGate.accepts(-5))
        #expect(!AutoMixDurationGate.accepts(0))
        #expect(!AutoMixDurationGate.accepts(2 * 3600))
        #expect(AutoMixDurationGate.accepts(240))
        #expect(AutoMixDurationGate.accepts(AutoMixDurationGate.maximumDuration))
    }

    @Test func memoryEstimate() {
        // 2 h merged+segments ~23 MB per track, ~46 MB per concurrent pair.
        let twoHours = AutoMixDurationGate.estimatedBytes(duration: 7200)
        #expect(twoHours > 20_000_000 && twoHours < 26_000_000)
    }
}
