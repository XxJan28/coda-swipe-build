import Foundation

/// Metadata belongs to the recording found in that provider's catalog. Missing
/// fields remain missing: the current track's album must never fill a search hit.
struct LyricsCandidate {
    let source: LyricsSource
    let id: String
    let title: String
    let artists: [String]
    let album: String?
    let duration: TimeInterval?
    let response: LyricResponse
    /// Found by the track's own id in that catalog (Netease id, QQ mid, Qishui
    /// track id, Kugou hash), so its recording identity is certain.
    var matchedByID = false
}

struct LyricsSelection {
    let source: LyricsSource
    let response: LyricResponse
}

/// Picks the lyrics for a track: which provider's hit is the same recording
/// (`RecordingMatcher` with the `.lyrics` policy) and whose lyrics are best.
enum LyricsMatching {
    /// Whether a catalog title names the track's song and recording.
    static func titleMatch(_ title: String, track: Track) -> RecordingMatcher.TitleMatch? {
        RecordingMatcher.titleMatch(title, target: RecordingTarget(track: track))
    }

    /// Whether the track's main artist is credited, by name or catalog alias.
    static func artistMatches(_ artists: [String], track: Track) -> Bool {
        RecordingMatcher.creditsMainArtist(artists, target: RecordingTarget(track: track))
    }

    /// How closely a hit's metadata names the track's recording; nil when it
    /// does not. `instrumental` is nil while a provider pre-filters hits whose
    /// lyrics are not yet known.
    static func metadataScore(title: String, artists: [String], album: String?,
                              duration: TimeInterval?, track: Track, instrumental: Bool? = nil) -> Double? {
        RecordingMatcher.score(title: title, artists: artists, album: album, duration: duration,
                               target: RecordingTarget(track: track), policy: .lyrics, instrumental: instrumental)
    }

    /// Score real word coverage rather than trusting a provider's format label.
    static func qualityScore(_ response: LyricResponse, duration: TimeInterval, track: Track? = nil) -> Double? {
        let parsed = LyricsParser.parse(response, track: track)
        if parsed.isInstrumental { return 0 }
        // Credit lines are already removed by the parser.
        let lines = parsed.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !lines.isEmpty else { return nil }
        var previous: TimeInterval = -1
        for line in lines {
            guard line.time.isFinite, line.time >= 0, line.time >= previous,
                  duration <= 0 || line.time <= duration + 10 else { return nil }
            previous = line.time
        }
        let timed = lines.filter { line in
            guard let words = line.words, words.count > 1 else { return false }
            var end = line.time
            for word in words {
                guard word.start.isFinite, word.duration.isFinite, word.duration > 0,
                      word.start >= end - 0.05, duration <= 0 || word.end <= duration + 10 else { return false }
                end = word.end
            }
            return RecordingMatcher.normalized(words.map(\.text).joined()) == RecordingMatcher.normalized(line.text)
        }.count
        let wordBonus = 24 * Double(timed) / Double(lines.count)
        let translated = lines.filter { $0.translation?.isEmpty == false }.count
        let coverage = Double(translated) / Double(lines.count)
        // Non-Chinese songs: the translated version wins (NetEase's
        // yrc + tlyric pairing). Full translation coverage (48) outweighs
        // word timing alone (24), so a translated line-synced version beats
        // an untranslated word-synced one, and word timing + translation
        // beats both. Chinese songs keep the original small bonus exactly.
        if isNonChinese(lines: lines.map(\.text), track: track) {
            return wordBonus + 48 * coverage
        }
        return wordBonus + 2 * coverage
    }

    /// Whether the lyric text is not Chinese, judged by script: kana or
    /// hangul in quantity (Japanese lyrics mix kanji with kana, so kana
    /// decides), Latin or another foreign script dominating the han
    /// characters. Track title/artists only break the tie when the lyrics
    /// themselves carry too little text to judge; clearly Chinese lyrics
    /// are never overridden by an English title.
    static func isNonChinese(lines: [String], track: Track? = nil) -> Bool {
        func counts(of text: String) -> (han: Int, kana: Int, hangul: Int, latin: Int, other: Int) {
            var result = (han: 0, kana: 0, hangul: 0, latin: 0, other: 0)
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                    result.han += 1
                case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9D:
                    result.kana += 1
                case 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                    result.hangul += 1
                case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F:
                    result.latin += 1
                default:
                    if CharacterSet.letters.contains(scalar) { result.other += 1 }
                }
            }
            return result
        }
        let lyric = counts(of: lines.joined())
        if lyric.kana + lyric.hangul >= 10 { return true }
        if lyric.latin >= 20, lyric.latin > lyric.han * 2 { return true }
        if lyric.other >= 10, lyric.other > lyric.han { return true }
        // Clearly Chinese: han dominates whatever foreign fragments appear
        // (English hooks in a Chinese song stay Chinese).
        if lyric.han >= 10, lyric.han >= lyric.latin, lyric.han >= lyric.other { return false }
        guard let track else { return false }
        let meta = counts(of: ([track.name] + track.artists.map(\.name)).joined(separator: " "))
        if meta.kana + meta.hangul >= 2 { return true }
        return meta.han == 0 && meta.latin + meta.other >= 4
    }

    static func isInstrumental(_ candidate: LyricsCandidate) -> Bool {
        candidate.response.pureMusic == true || LyricsParser.parse(candidate.response).isInstrumental
    }

    static func score(_ candidate: LyricsCandidate, for track: Track) -> Double? {
        score(candidate, for: track, instrumental: { isInstrumental(candidate) })
    }

    /// `instrumental` is asked at most once; parsing a candidate is the
    /// expensive part of matching.
    private static func score(_ candidate: LyricsCandidate, for track: Track,
                              instrumental: () -> Bool) -> Double? {
        guard candidate.source != .automatic,
              let quality = qualityScore(candidate.response, duration: track.duration, track: track) else { return nil }
        // AMLL TTML is reviewed by hand and carries vocalists and background
        // vocals no other source has; it wins over equally matched platforms.
        let curated: Double = candidate.response.ttml != nil ? 4 : 0
        if candidate.matchedByID { return 100 + quality + curated }
        guard let metadata = metadataScore(title: candidate.title, artists: candidate.artists, album: candidate.album,
                                           duration: candidate.duration, track: track,
                                           instrumental: instrumental()) else { return nil }
        return metadata + quality + curated
    }

    /// Each platform reports instrumentals its own way; providers translate
    /// that into `pureMusic`. A catalog that knows the track by id has the
    /// final word. Otherwise matched candidates vote: instrumental only when
    /// none of them has real lyrics, since an instrumental flag on a
    /// mismatched recording (an accompaniment upload) is the likelier error.
    static func best(_ candidates: [LyricsCandidate], for track: Track) -> LyricsSelection? {
        let scored = candidates.compactMap { candidate -> (candidate: LyricsCandidate, score: Double, instrumental: Bool)? in
            // Parsed once for both the score and the vote below.
            var known: Bool?
            let instrumental = {
                if let known { return known }
                let value = isInstrumental(candidate)
                known = value
                return value
            }
            guard let score = score(candidate, for: track, instrumental: instrumental) else { return nil }
            return (candidate, score, instrumental())
        }
        if let native = scored.first(where: { $0.candidate.matchedByID && $0.instrumental }) {
            return LyricsSelection(source: native.candidate.source, response: native.candidate.response)
        }
        let ranked = scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let order = LyricsSource.providers
            let left = order.firstIndex(of: lhs.candidate.source) ?? order.count
            let right = order.firstIndex(of: rhs.candidate.source) ?? order.count
            if left != right { return left < right }
            return lhs.candidate.id < rhs.candidate.id
        }
        let chosen = ranked.first { !$0.instrumental } ?? ranked.first
        return chosen.map { LyricsSelection(source: $0.candidate.source, response: $0.candidate.response) }
    }
}

/// Only successful automatic matches are cached, by full track metadata. Manual
/// selection always makes a fresh request; errors never poison later retries.
actor LyricsSelectionCache {
    static let shared = LyricsSelectionCache()
    typealias Entry = (selection: LyricsSelection, checks: [LyricsSource: Bool])
    private var entries: [Track: (date: Date, entry: Entry)] = [:]

    func value(for track: Track) -> Entry? {
        guard let cached = entries[track], Date().timeIntervalSince(cached.date) < 900 else {
            entries[track] = nil
            return nil
        }
        return cached.entry
    }

    func store(_ selection: LyricsSelection, checks: [LyricsSource: Bool] = [:], for track: Track) {
        if entries.count >= 40, let oldest = entries.min(by: { $0.value.date < $1.value.date })?.key {
            entries[oldest] = nil
        }
        entries[track] = (Date(), (selection, checks))
    }

    func clear() {
        entries.removeAll()
    }
}

/// Which providers an automatic search found lyrics in, kept with the cached
/// selection so a cache hit can grey out the same menu items.
actor LyricsSourceChecks {
    private(set) var values: [LyricsSource: Bool] = [:]
    func record(_ source: LyricsSource, _ hasLyrics: Bool) { values[source] = hasLyrics }
}
