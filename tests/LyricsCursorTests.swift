import Foundation
import Testing
@testable import CodaCore

@MainActor
struct LyricsCursorTests {
    /// Two lines with identical time and text share a fallback id.
    /// Building the id map must not crash on the duplicate key, and
    /// both lines stay present and highlight together.
    @Test func duplicateTimeAndTextLinesBothHighlight() {
        let duplicate = TimedLyricLine(time: 5, text: "合唱")
        let lyrics = ParsedLyrics(timeline: [
            duplicate,
            TimedLyricLine(time: 5, text: "合唱"),
            TimedLyricLine(time: 20, text: "下一行"),
        ])
        #expect(lyrics.synchronizedLines.count == 3)
        #expect(lyrics.synchronizedLines[0].id == lyrics.synchronizedLines[1].id)

        let cursor = LyricsCursor()
        cursor.synchronize(lyrics: lyrics, at: 10, playing: false)
        #expect(cursor.activeIndices == [0, 1])
        #expect(cursor.activeIndex == 0)
    }
}
