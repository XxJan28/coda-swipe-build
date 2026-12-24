import Foundation
import Testing
@testable import CodaCore

@Suite struct LyricsTranslationSelectionTests {
    private let japaneseLRC = """
    [00:10.00]夢ならばどれほどよかったでしょう
    [00:14.00]未だにあなたのことを夢にみる
    """
    private let japaneseYRC = """
    [10000,3000](10000,1500,0)夢ならば(11500,1500,0)どれほどよかったでしょう
    [14000,3000](14000,1500,0)未だにあなたのことを(15500,1500,0)夢にみる
    """
    private let translation = """
    [00:10.00]如果只是一场梦那该有多好
    [00:14.00]至今仍会梦见你
    """

    @Test func detectsNonChineseByScript() {
        #expect(LyricsMatching.isNonChinese(lines: ["夢ならばどれほどよかったでしょう"]))
        #expect(LyricsMatching.isNonChinese(lines: ["사랑해요 그대만을 영원히"]))
        #expect(LyricsMatching.isNonChinese(lines: ["Hello darkness my old friend"]))
        #expect(!LyricsMatching.isNonChinese(lines: ["天青色等烟雨而我在等你", "炊烟袅袅升起隔江千万里"]))
        // English hooks do not make a Chinese song non-Chinese.
        #expect(!LyricsMatching.isNonChinese(lines: ["我爱你 baby 我的心只属于你一个人", "永远陪着你走过春夏秋冬每一天"]))
    }

    @Test func translatedLineVersionBeatsUntranslatedWordVersionForForeignSongs() throws {
        let lineTranslated = try AlternativeLyricsAPI.response(lrc: japaneseLRC, translation: translation)
        let wordOnly = try AlternativeLyricsAPI.response(lrc: japaneseLRC, yrc: japaneseYRC)
        let wordTranslated = try AlternativeLyricsAPI.response(lrc: japaneseLRC, translation: translation, yrc: japaneseYRC)
        let line = try #require(LyricsMatching.qualityScore(lineTranslated, duration: 200))
        let word = try #require(LyricsMatching.qualityScore(wordOnly, duration: 200))
        let both = try #require(LyricsMatching.qualityScore(wordTranslated, duration: 200))
        #expect(line > word)
        #expect(both > line)
    }

    @Test func chineseSongsKeepOriginalScoring() throws {
        let lrc = "[00:10.00]天青色等烟雨而我在等你\n[00:14.00]炊烟袅袅升起隔江千万里"
        let yrc = "[10000,3000](10000,1500,0)天青色等烟雨(11500,1500,0)而我在等你\n[14000,3000](14000,1500,0)炊烟袅袅升起(15500,1500,0)隔江千万里"
        let trans = "[00:10.00]青花瓷的等待\n[00:14.00]江水悠悠"
        let lineTranslated = try AlternativeLyricsAPI.response(lrc: lrc, translation: trans)
        let wordOnly = try AlternativeLyricsAPI.response(lrc: lrc, yrc: yrc)
        let line = try #require(LyricsMatching.qualityScore(lineTranslated, duration: 200))
        let word = try #require(LyricsMatching.qualityScore(wordOnly, duration: 200))
        #expect(word > line)
    }

    @Test func bestPicksTranslatedVersionForForeignTrack() throws {
        let data = Data(#"{"id":9,"name":"Lemon","ar":[{"id":3,"name":"米津玄師"}],"al":{"name":"Lemon"},"dt":200000}"#.utf8)
        let track = try JSONDecoder().decode(Track.self, from: data)
        let wordOnly = LyricsCandidate(source: .amll, id: "a", title: "Lemon", artists: ["米津玄師"],
                                       album: "Lemon", duration: 200,
                                       response: try AlternativeLyricsAPI.response(lrc: japaneseLRC, yrc: japaneseYRC))
        let translated = LyricsCandidate(source: .netease, id: "b", title: "Lemon", artists: ["米津玄師"],
                                         album: "Lemon", duration: 200,
                                         response: try AlternativeLyricsAPI.response(lrc: japaneseLRC, translation: translation))
        #expect(LyricsMatching.best([wordOnly, translated], for: track)?.source == .netease)
    }
}
