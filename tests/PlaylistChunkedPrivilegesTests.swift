import Foundation
import Testing
@testable import CodaCore

@Suite("Chunked playlist privileges (injected loader)")
@MainActor
struct PlaylistChunkedPrivilegesTests {
    private struct Boom: Error {}

    private func makeTracks(_ ids: [Int]) throws -> [Track] {
        try JSONDecoder().decode([Track].self, from: JSONSerialization.data(withJSONObject:
            ids.map { ["id": $0, "name": "Track \($0)"] }))
    }

    private func makeDetail(ids: [Int], tracks: [Track]) throws -> PlaylistDetail {
        var detail = try JSONDecoder().decode(PlaylistDetail.self, from: JSONSerialization.data(withJSONObject: [
            "id": 1, "name": "Chunked", "trackCount": ids.count,
            "trackIds": ids.map { ["id": $0] },
        ]))
        detail.tracks = tracks
        return detail
    }

    private func privileges(_ ids: [Int]) -> [TrackPrivilege] {
        ids.map { TrackPrivilege(id: $0, fee: 0, pl: 320_000, st: 0, cs: nil, maxbr: nil) }
    }

    @Test func injectedLoaderPrivilegesApplyToEveryChunkOrderAndTotalIntact() async throws {
        let ids = Array(1...250)
        let detail = try makeDetail(ids: ids, tracks: try makeTracks(ids))
        let model = PlaylistContent(playlistID: 1, snapshots: nil, accountScope: { nil },
            detailLoader: { _ in .init(playlist: detail, privileges: privileges(ids)) })
        await model.load()
        #expect(!model.tracks.isEmpty)
        #expect(model.tracks.first?.id == 1)
        #expect(model.tracks.map(\.id) == ids) // total + order unchanged
        #expect(!model.chunkIncomplete)
        // Every chunk (1...100, 101...200, 201...250) has its privileges.
        for chunk in [Array(1...100), Array(101...200), Array(201...250)] {
            #expect(chunk.allSatisfy { model.privileges[$0]?.pl == 320_000 })
        }
        #expect(model.privileges.count == 250)
    }

    @Test func emptyInjectedDataFailsSoftlyWithoutCrash() async throws {
        let detail = try makeDetail(ids: [], tracks: [])
        let model = PlaylistContent(playlistID: 1, snapshots: nil, accountScope: { nil },
            detailLoader: { _ in .init(playlist: detail, privileges: []) })
        await model.load()
        // Assert emptiness instead of indexing [0]: empty is a reported
        // state, never a trap.
        #expect(model.tracks.isEmpty)
        #expect(model.privileges.isEmpty)
        #expect(!model.chunkIncomplete)
    }

    @Test func midChunkFailureKeepsSongsAndPrivilegesForRetry() throws {
        // Pure-logic mirror of the chunk loop: a throwing slice keeps its
        // songs pending (privileges for them are not yet applied), retry
        // then whole-batch fallback restore total and order.
        var state = ChunkedRegistration<Int, Int>(songs: Array(1...250))
        var appliedPrivileges: [Int] = []
        var attempts = 0
        #expect(throws: Boom.self) {
            while !state.isComplete {
                let before = state.loadedCount
                try state.registerNext { slice in
                    attempts += 1
                    if attempts == 2 { throw Boom() }
                    return slice
                }
                appliedPrivileges += Array(state.registered.dropFirst(before))
            }
        }
        #expect(state.registered == Array(1...100))
        #expect(state.pending == Array(101...250)) // nothing dropped
        #expect(appliedPrivileges == Array(1...100))
        try state.registerAll { $0 } // retry path
        #expect(state.isComplete)
        #expect(state.registered == Array(1...250))
    }
}
