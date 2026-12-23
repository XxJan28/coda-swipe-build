import Foundation

/// A 私人漫游 (personal FM) listening mode: the three primary modes plus the
/// scene modes, mirroring NetEase's mode picker.
///
/// Plugin contract: Coda passes the mode to the platform plugin as the single
/// argument of `recommendations@1.getPersonalFm`, an object `{ "mode": <id> }`
/// where `<id>` is this type's `id` string:
/// - `"DEFAULT"` — 默认模式
/// - `"FAMILIAR"` — 熟悉模式
/// - `"EXPLORE"` — 探索模式
/// - `"scene:<slug>"` — a scene mode, e.g. `"scene:sad"`, `"scene:sport"`
///   (full list in `scenes` below)
///
/// Mapping an id to the platform's own parameters (for NetEase, its FM mode /
/// scene parameters) is the plugin's job. A plugin that does not know modes
/// simply ignores the argument and returns its default feed, so an old plugin
/// keeps working — it just always plays the default mode. Coda cannot detect
/// that case and does not pretend to.
struct PersonalFMMode: Identifiable, Hashable {
    /// The contract string sent to the plugin (see above); also the persisted
    /// identity of the mode.
    let id: String
    let name: String
    /// The one-line explanation shown under a primary mode's name; scenes have none.
    let subtitle: String?
    /// SF Symbol for the mode's card / grid cell.
    let systemImage: String
    /// The mode's accent color as `0xRRGGBB`, for its icon.
    let tint: UInt32
    let isScene: Bool

    static let `default` = PersonalFMMode(
        id: "DEFAULT", name: String(localized: "默认模式"),
        subtitle: String(localized: "沿着目前喜好继续聆听"),
        systemImage: "wave.3.right", tint: 0xEC4949, isScene: false)
    static let familiar = PersonalFMMode(
        id: "FAMILIAR", name: String(localized: "熟悉模式"),
        subtitle: String(localized: "喜欢过的歌曲与相似推荐"),
        systemImage: "heart.fill", tint: 0xFF3F7F, isScene: false)
    static let explore = PersonalFMMode(
        id: "EXPLORE", name: String(localized: "探索模式"),
        subtitle: String(localized: "偏好曲风与潜力好歌"),
        systemImage: "safari.fill", tint: 0x0A8BFF, isScene: false)

    /// The three modes shown as large cards at the top of the picker.
    static let primary: [PersonalFMMode] = [.default, .familiar, .explore]

    /// The scene modes shown as a grid under 「场景模式」.
    static let scenes: [PersonalFMMode] = [
        scene("sad", "伤感", "figure.fall", 0x3A5FC0),
        scene("sport", "运动", "figure.run", 0xFF3B1F),
        scene("sleep", "助眠", "moon.zzz.fill", 0x3B3FD8),
        scene("relax", "放松", "figure.mind.and.body", 0x18A83A),
        scene("happy", "欢快", "figure.jumprope", 0xFF8A00),
        scene("lyrical", "抒情", "music.quarternote.3", 0xC8662B),
        scene("healing", "治愈", "figure.2.arms.open", 0x00B596),
        scene("focus", "专注", "book.fill", 0x12799C),
        scene("love", "情歌", "heart.fill", 0xFF3F7F),
        scene("rnb", "R&B", "music.mic", 0xC81F9E),
        scene("rain", "下雨天", "umbrella.fill", 0x2B6BFF),
        scene("game", "打游戏", "gamecontroller.fill", 0x8A2BFF),
        scene("rap", "说唱", "tv.fill", 0xD6283A),
        scene("kpop", "K-Pop", "character.textbox", 0xFF6F61),
        scene("original", "宝藏原创", "opticaldisc.fill", 0xB8860B),
        scene("electronic", "电音", "chart.bar.fill", 0x6A35D0),
    ]

    static let all: [PersonalFMMode] = primary + scenes

    /// The mode with this contract id; an unknown or missing id (a mode from a
    /// newer build, a cleared preference) falls back to the default mode.
    static func mode(id: String?) -> PersonalFMMode {
        all.first { $0.id == id } ?? .default
    }

    private static func scene(_ slug: String, _ name: String,
                              _ systemImage: String, _ tint: UInt32) -> PersonalFMMode {
        PersonalFMMode(id: "scene:\(slug)", name: name,
                       subtitle: nil, systemImage: systemImage, tint: tint, isScene: true)
    }
}
