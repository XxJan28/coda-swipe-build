import Foundation
import Testing
@testable import CodaCore

@Suite("Chunked registration (P1-7 silent-drop regression)")
struct ChunkedRegistrationTests {
    private struct Boom: Error {}

    @Test func failedSliceKeepsSongsAndRetrySucceeds() throws {
        var state = ChunkedRegistration<Int, Int>(songs: Array(0..<250))
        var attempts = 0
        try state.registerAll(chunkSize: 100) { slice in
            attempts += 1
            if attempts == 2 { throw Boom() } // second slice fails once
            return slice
        }
        #expect(state.isComplete)
        #expect(state.registered == Array(0..<250)) // total + order intact
    }

    @Test func persistentFailureKeepsPendingForFallback() throws {
        var state = ChunkedRegistration<Int, Int>(songs: Array(0..<250))
        #expect(throws: Boom.self) {
            try state.registerAll(chunkSize: 100) { slice in
                if slice.first == 100 { throw Boom() }
                return slice
            }
        }
        // Nothing silently dropped: prefix + pending still cover the total.
        #expect(state.loadedCount == 100)
        #expect(state.pending == Array(100..<250))
        #expect(!state.isComplete)
        // Whole-batch fallback restores the complete list in order.
        try state.registerWholeBatch(allSongs: Array(0..<250)) { $0 }
        #expect(state.isComplete)
        #expect(state.registered == Array(0..<250))
    }

    @Test func wholeBatchFailureLeavesStateUntouched() throws {
        var state = ChunkedRegistration<Int, Int>(songs: Array(0..<10))
        try state.registerNext(chunkSize: 4) { $0 }
        #expect(throws: Boom.self) {
            try state.registerWholeBatch(allSongs: Array(0..<10)) { _ in throw Boom() }
        }
        #expect(state.registered == [0, 1, 2, 3])
        #expect(state.pending == Array(4..<10))
    }
}
