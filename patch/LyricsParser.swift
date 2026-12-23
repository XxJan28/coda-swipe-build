import Foundation

/// One timed word (or short run) inside a verbatim (yrc) lyric line.
struct LyricWord: Hashable {
    let text: String
    let start: TimeInterval
    let duration: TimeInterval
    var end: TimeInterval { start + duration }
}

struct LyricLine: Identifiable, Hashable {
    let id: Int
    let time: TimeInterval
    let text: String
    var translation: String?
    var romaji: String?
    /// Base text split so each reading sits over the kanji it belongs to.
    /// Nil when there is nothing to annotate.
    var furigana: [RubySegment]?
    /// Per-word timings for karaoke highlighting; nil when only line-level
    /// (lrc) timing is available.
    var words: [LyricWord]?
    /// Background vocals sung alongside this line (TTML `x-bg`), shown
    /// smaller under the main text.
    var background: LyricBackground?
}

struct LyricBackground: Hashable {
    let text: String
    let words: [LyricWord]?
    let translation: String?

    /// The background part as a line of its own, for the shared renderer.
    func line(id: Int, time: TimeInterval) -> LyricLine {
        LyricLine(id: id, time: time, text: text, words: words)
    }
}

struct ParsedLyrics: Hashable {
    var lines: [LyricLine] = []
    var isInstrumental = false
    var contributor: String?
    var translationContributor: String?
    var timeline: [TimedLyricLine]?

    var synchronizedLines: [TimedLyricLine] {
        timeline ?? lines.map { line in
            TimedLyricLine(id: "coda:\(line.id)", time: line.time,
                timingKind: line.words == nil ? .lineSynchronized : .precise,
                text: line.text, syllables: (line.words ?? []).map {
                    LyricSyllable(text: $0.text, startTime: $0.start, endTime: $0.end)
                })
        }
    }

    var isEmpty: Bool { lines.isEmpty }

    /// The playback timeline handles lyric lookup, including overlapping vocals.
    func activeIndex(at time: TimeInterval) -> Int? {
        guard time.isFinite else { return nil }
        let native = synchronizedLines
        let position = LyricPlaybackTimeline.position(at: time, in: native)
        return native.firstIndex { $0.id == position.highlightedLyricID }
    }
}

// The timed lyric parser handles parsing and annotation alignment.
// This adapter only retains Coda's API response and Japanese-reading models.
enum LyricsParser {
    static func parseLRC(_ source: String) -> [(time: TimeInterval, text: String)] {
        TimedLyricParser.parseLRC(source).map { ($0.time, $0.text) }
    }

    static func parseYRC(_ source: String) -> [LyricLine] {
        TimedLyricParser.parseYRC(source).enumerated().map { index, line in
            adapt(line, id: index, wordTiming: true)
        }
    }

    private static func adapt(_ line: TimedLyricLine, id: Int, wordTiming: Bool) -> LyricLine {
        func words(_ syllables: [LyricSyllable]) -> [LyricWord]? {
            wordTiming && !syllables.isEmpty ? syllables.map {
                LyricWord(text: $0.text, start: $0.startTime, duration: $0.endTime - $0.startTime)
            } : nil
        }
        return LyricLine(id: id, time: line.time, text: line.text,
            translation: line.translation, romaji: line.romanization,
            words: words(line.syllables),
            background: line.backgroundVocal.map {
                LyricBackground(text: $0.text, words: words($0.syllables), translation: $0.translation)
            })
    }

    /// Credit and notice lines ("作词：X", "Producer: Y", "Lyrics by Z",
    /// copyright notices) are not sung, so only the lyric body is shown.
    /// A colon line counts only when its label names a credit role: duet
    /// labels such as "男：" or "合：" are sung parts and stay.
    static func isCredit(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if creditNotices.contains(where: line.contains) { return true }
        if line.range(of: #"^(lyrics?|music|words|composed|written|arranged|produced|mixed|mastered|recorded)\s+by\s+\S"#,
                      options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard let colon = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
        let body = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return !body.isEmpty && isCreditRole(String(line[..<colon]))
    }

    /// Also consulted by the duet parser, so a credit label is never mistaken
    /// for a singer and stripped off, which would leave the bare name behind.
    static func isCreditRole(_ label: String) -> Bool {
        let head = label.lowercased().filter { !$0.isWhitespace }
        guard !head.isEmpty, head.count <= 24 else { return false }
        return exactCreditRoles.contains(head) || creditRoles.contains { head.contains($0) }
    }

    private static let creditNotices = ["未经许可", "未经授权", "未经著作权人", "著作权", "版权所有"]
    private static let exactCreditRoles: Set<String> = ["词", "曲", "鼓", "op", "sp"]
    private static let creditRoles = [
        "作词", "作曲", "填词", "词曲", "编曲", "编配", "编写", "制作", "监制", "出品", "混音", "缩混",
        "母带", "录音", "吉他", "贝斯", "键盘", "弦乐", "钢琴", "演奏", "发行", "宣传", "策划", "统筹",
        "经纪", "文案", "助理", "厂牌", "设计", "版权", "企划", "出版", "工程", "演唱", "歌手", "原唱",
        "配唱", "作者", "lyric", "compos", "writer", "arrang", "produc", "mix", "master", "record",
        "engineer", "publish", "label", "guitar", "bass", "drum", "keyboard", "piano", "string", "vocal", "artist",
    ]

    /// QQ Music and Kugou open with a "歌名 - 歌手" line. Only an opening line
    /// made of the track's own title and primary artist, joined by a dash,
    /// counts, so a sung line that merely mentions the title stays.
    static func isTitleHeader(_ text: String, track: Track) -> Bool {
        guard text.contains(where: { "-—–－".contains($0) }) else { return false }
        let key = RecordingMatcher.normalized(text)
        let title = RecordingMatcher.normalized(track.name)
        let artists = track.artists.map { RecordingMatcher.normalized($0.name) }.filter { !$0.isEmpty }
        guard !title.isEmpty, let primary = artists.first,
              key.count <= title.count + artists.reduce(0, { $0 + $1.count }) + 12 else { return false }
        return (key.hasPrefix(title) && key.dropFirst(title.count).contains(primary))
            || (key.hasPrefix(primary) && key.hasSuffix(title))
    }

    /// Indices of credit lines. Besides lines `isCredit` recognises, a credit
    /// block also carries roles no keyword list can cover ("音乐总监：X",
    /// "爱尔兰风笛 : Y"). Providers write such a block as "label：name" lines a
    /// few seconds apart (Netease 1 s; QQ Music under 3 s, even in QRC), so
    /// every colon line chained to a recognised credit within that gap goes.
    /// Sung lines sit further apart, and duet labels (男, 女, 合…) stay.
    static func creditIndices(_ lines: [(time: TimeInterval, text: String)]) -> Set<Int> {
        let maximumGap: TimeInterval = 5
        func isLabelled(_ text: String) -> Bool {
            guard let colon = text.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return false }
            let label = text[..<colon].trimmingCharacters(in: .whitespaces)
            let body = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty, (2...24).contains(label.count) || isCreditRole(label) else { return false }
            return !["男", "女", "合", "众", "男声", "女声", "合唱", "全体"].contains(label)
        }
        var drop = Set(lines.indices.filter { isCredit(lines[$0].text) })
        for seed in drop.sorted() {
            for step in [-1, 1] {
                var previous = seed, next = seed + step
                while lines.indices.contains(next), abs(lines[next].time - lines[previous].time) <= maximumGap,
                      drop.contains(next) || isLabelled(lines[next].text) {
                    drop.insert(next)
                    previous = next
                    next += step
                }
            }
        }
        return drop
    }

    /// Credits leave the raw LRC before the duet parser runs; otherwise it
    /// reads an unknown role as a singer and leaves the bare name behind.
    static func removingCredits(fromLRC source: String) -> String {
        let lines = source.components(separatedBy: .newlines)
        let timed = lines.indices.compactMap { index -> (index: Int, time: TimeInterval, text: String)? in
            let line = lines[index]
            guard let stamp = line.range(of: #"^\s*\[\d+:\d+(\.\d+)?\]"#, options: .regularExpression) else { return nil }
            let parts = line[stamp].trimmingCharacters(in: CharacterSet(charactersIn: " []")).split(separator: ":")
            let text = line.replacingOccurrences(of: #"^(\s*\[[^\]]*\])+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard parts.count == 2, let minutes = Double(parts[0]), let seconds = Double(parts[1]), !text.isEmpty else { return nil }
            return (index, minutes * 60 + seconds, text)
        }
        let drop = Set(creditIndices(timed.map { ($0.time, $0.text) }).map { timed[$0].index })
        return lines.indices.filter { !drop.contains($0) }.map { lines[$0] }.joined(separator: "\n")
    }

    /// TTML timestamps come from a remote document: a non-finite or absurd
    /// time (negative, or past a day) would poison sorting, the lyric
    /// cursor's sleep interval and word durations. Drop lines whose own
    /// time is invalid, drop invalid syllables, and clamp the rest into
    /// 0...86400. If every line drops, `parse` falls back to LRC/YRC.
    private static func sanitizedTTML(_ lines: [TimedLyricLine]) -> [TimedLyricLine] {
        let limit: TimeInterval = 86_400
        func isValid(_ time: TimeInterval) -> Bool { time.isFinite && time >= 0 && time <= limit }
        func syllables(_ syllables: [LyricSyllable]) -> [LyricSyllable] {
            syllables.compactMap { syllable in
                guard isValid(syllable.startTime), syllable.endTime.isFinite,
                      syllable.endTime >= syllable.startTime else { return nil }
                return LyricSyllable(text: syllable.text, startTime: syllable.startTime,
                                     endTime: min(syllable.endTime, limit))
            }
        }
        func duration(_ duration: TimeInterval?) -> TimeInterval? {
            guard let duration, duration.isFinite, duration >= 0 else { return nil }
            return min(duration, limit)
        }
        return lines.compactMap { line in
            guard isValid(line.time) else { return nil }
            let background = line.backgroundVocal.flatMap { vocal -> LyricBackgroundVocal? in
                guard isValid(vocal.time) else { return nil }
                return LyricBackgroundVocal(time: vocal.time, duration: duration(vocal.duration),
                    text: vocal.text, syllables: syllables(vocal.syllables),
                    translation: vocal.translation, position: vocal.position)
            }
            return TimedLyricLine(id: line.id, time: line.time, duration: duration(line.duration),
                timingKind: line.timingKind, text: line.text, syllables: syllables(line.syllables),
                romanization: line.romanization,
                romanizationSyllables: syllables(line.romanizationSyllables),
                translation: line.translation, agent: line.agent, backgroundVocal: background)
        }
    }

    static func parse(_ response: LyricResponse, track: Track? = nil) -> ParsedLyrics {
        let lrc = removingCredits(fromLRC: response.lrc?.lyric ?? "")
        // Netease writes only credit lines as JSON inside YRC.
        let yrc = (response.yrc?.lyric ?? "").components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }.joined(separator: "\n")
        // AMLL TTML carries its own vocalists, background vocals and
        // annotations; the derived LRC/YRC would lose them.
        let ttml = sanitizedTTML(response.ttml?.lyric.map(TTMLLyricParser.parse) ?? [])
        var native = !ttml.isEmpty ? ttml : TimedLyricParser.parse(
            yrc: yrc, lrc: lrc,
            translatedYRC: response.ytlrc?.lyric ?? "",
            translatedLRC: response.tlyric?.lyric ?? "",
            romanizedYRC: response.yromalrc?.lyric ?? "",
            romanizedLRC: response.romalrc?.lyric ?? "")
        var result = ParsedLyrics()
        result.isInstrumental = response.pureMusic == true
        result.contributor = response.lyricUser?.nickname
        result.translationContributor = response.transUser?.nickname
        // Preserve the provider's instrumental designation, which is outside
        // synchronization and is used by track matching and the empty state.
        let markers = ["纯音乐，请欣赏", "没有填词的纯音乐"]
        if native.count <= 10, native.contains(where: { line in markers.contains(where: line.text.contains) }) {
            result.isInstrumental = true
            native.removeAll { line in markers.contains(where: line.text.contains)
                || line.text.range(of: #"^作(词|曲)\s*[:：]"#, options: .regularExpression) != nil }
        }
        let credits = creditIndices(native.map { ($0.time, $0.text) })
        native = native.indices.filter { !credits.contains($0) }.map { native[$0] }
        if let track, let first = native.first, isTitleHeader(first.text, track: track) {
            native.removeFirst()
        }
        result.timeline = native
        result.lines = native.enumerated().map { adapt($0.element, id: $0.offset, wordTiming: true) }
        if RomajiTranscriber.isJapanese(result.lines.map(\.text)) {
            for index in result.lines.indices {
                if result.lines[index].romaji == nil {
                    result.lines[index].romaji = RomajiTranscriber.transcribe(result.lines[index].text)
                }
                result.lines[index].furigana = Furigana.segments(for: result.lines[index].text)
            }
        } else {
            for index in result.lines.indices { result.lines[index].romaji = nil }
        }
        return result
    }

    /// Display-only, system-level karaoke timing: every line gets a
    /// per-character sweep regardless of what the lyric source provided.
    /// Lines with authored word timing keep it; plain LRC lines get a
    /// locally estimated timeline weighted by script and punctuation —
    /// CJK characters carry a full beat, Latin letters a fraction (a word
    /// sings as syllables, not letters), and commas/periods add the pause
    /// a singer takes there. Kept out of `parse` so source quality scoring
    /// still sees the real coverage.
    static func withEstimatedWordTiming(_ parsed: ParsedLyrics) -> ParsedLyrics {
        var result = parsed
        for index in result.lines.indices where result.lines[index].words?.isEmpty != false {
            let line = result.lines[index]
            guard line.time.isFinite else { continue }
            let characters = Array(line.text)
            let weights = characters.map(estimatedWeight)
            let total = weights.reduce(0, +)
            // A single sung character still gets its own timed entry;
            // without one it could never wipe or glow.
            guard characters.contains(where: { !$0.isWhitespace }),
                  total.isFinite, total > 0 else { continue }
            // Boundary is the next strictly later finite timestamp:
            // duplicate or out-of-order stamps must not make the span
            // negative, zero, or spill past the line that follows them.
            let boundary = result.lines[(index + 1)...]
                .first { $0.time.isFinite && $0.time > line.time }?.time
            let gap = boundary.map { $0 - line.time } ?? .infinity
            // Sung span: the line's own pace, never spilling into the next
            // line or dragging through a long instrumental gap.
            let pace = min(max(total * 0.30, 1.6), 9)
            let span = min(gap * 0.95, pace)
            guard span.isFinite, span > 0 else { continue }
            var cursor = line.time
            result.lines[index].words = zip(characters, weights).map { character, weight in
                let duration = span * weight / total
                defer { cursor += duration }
                return LyricWord(text: String(character), start: cursor, duration: duration)
            }
        }
        return result
    }

    /// Relative sung length of one character, in beats.
    private static func estimatedWeight(_ character: Character) -> Double {
        if character.isWhitespace { return 0.25 }
        if "，。、；：！？…—·,.!?;:".contains(character) {
            return "。！？.!?…".contains(character) ? 1.1 : 0.6
        }
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return 1 // CJK / kana / hangul: one syllable each
        case 0x41...0x5A, 0x61...0x7A:
            return 0.42 // Latin letters share a syllable
        case 0x30...0x39:
            return 0.7
        default:
            return 0.6
        }
    }
}
