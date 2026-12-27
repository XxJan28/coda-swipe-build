import Foundation

/// Pure chunked-registration state machine (P1-7 fix).
///
/// Invariants:
/// - A slice leaves `pending` only after it registers successfully, so a
///   throwing registration can never silently drop songs.
/// - `registered` is always a prefix of the full list, in original order.
/// - `totalCount` never changes; `isComplete` is registered == total.
struct ChunkedRegistration<Song, Track> {
    private(set) var pending: [Song]
    private(set) var registered: [Track] = []
    let totalCount: Int

    init(songs: [Song]) {
        pending = songs
        totalCount = songs.count
    }

    var isComplete: Bool { pending.isEmpty && registered.count == totalCount }
    var loadedCount: Int { registered.count }

    /// Registers the next slice. On throw, `pending`/`registered` are
    /// untouched, so the caller may retry the same slice.
    mutating func registerNext(chunkSize: Int = 100,
                               register: ([Song]) throws -> [Track]) throws {
        guard !pending.isEmpty else { return }
        let slice = Array(pending.prefix(max(1, chunkSize)))
        let tracks = try register(slice)
        pending.removeFirst(slice.count)
        registered += tracks
    }

    /// Registers everything remaining, retrying a failed slice once.
    /// Throws only if the retry also fails; state then still holds every
    /// unregistered song in `pending`.
    mutating func registerAll(chunkSize: Int = 100,
                              register: ([Song]) throws -> [Track]) throws {
        while !pending.isEmpty {
            do {
                try registerNext(chunkSize: chunkSize, register: register)
            } catch {
                try registerNext(chunkSize: chunkSize, register: register)
            }
        }
    }

    /// Whole-batch fallback: registers the entire original list at once.
    /// `allSongs` must be the full list in original order. On success the
    /// registered prefix is discarded and replaced, preserving order/total.
    mutating func registerWholeBatch(allSongs: [Song],
                                     register: ([Song]) throws -> [Track]) throws {
        let tracks = try register(allSongs)
        registered = tracks
        pending = []
    }
}
