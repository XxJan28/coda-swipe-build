import Foundation

/// A plugin's `plugin.json`: what it is and what it offers, readable without
/// running it. See docs/architecture/plugin-system.md §3.
struct PluginManifest: Codable, Hashable, Sendable {
    /// The plugin format's major version this host reads.
    static let formatVersion = 1
    /// Standard capabilities this host implements, by id@version.
    static let hostCapabilities: Set<String> = [
        "search@1", "songs@1", "playback.audio@1", "reports@1", "lyrics@1", "auth@1", "library@1", "catalog@1",
        "recommendations@1", "explore@1", "mutations@1", "covers@1",
        "coda.home@1", "coda.charts@1", "coda.browse@1", "coda.comments@1", "coda.cloud@1", "coda.stats@1",
        "coda.settingsSync@1",
    ]
    static let permissions: Set<String> = ["net", "storage", "secrets", "ui.web", "files.pick"]

    struct Text: Codable, Hashable, Sendable {
        /// By language (`zh-Hans`, `en`…); a plain string reads as every language.
        var values: [String: String]

        init(_ text: String) { values = ["": text] }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) { values = ["": text] }
            else { values = try container.decode([String: String].self) }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            if values.count == 1, let text = values[""] { try container.encode(text) } else { try container.encode(values) }
        }

        /// The text in the user's language, or the first one given.
        var localized: String {
            for language in Locale.preferredLanguages {
                if let text = values[language] { return text }
                let base = String(language.prefix { $0 != "-" })
                if let match = values.first(where: { $0.key == base || $0.key.hasPrefix(base + "-") }) { return match.value }
            }
            return values[""] ?? values["zh-Hans"] ?? values.sorted { $0.key < $1.key }.first?.value ?? ""
        }
    }

    struct Mark: Codable, Hashable, Sendable {
        /// Image in the package (`assets/mark.png`). Not drawn yet.
        var image: String?
        /// SwiftUI `Path` description on a 24-point grid, filled; or one
        /// character, drawn in a ring.
        var glyph: String?
        /// Four related tones, `#RRGGBB`.
        var palette: [String]?
    }

    struct Source: Codable, Hashable, Sendable {
        var id: String
        var name: Text
        var shortName: Text?
        var mark: Mark?
        var requires: [String]
        var enableNotice: Text?
    }

    struct Legacy: Codable, Hashable, Sendable {
        /// The keychain items of the platform's saved session to hand over.
        var keychain: [String]?
    }

    var coda: Int
    var id: String
    var name: Text
    var version: String
    var author: String?
    var description: Text?
    var main: String
    var host: String?
    var locales: String?
    var assets: String?
    var permissions: [String]?
    /// Hosts the plugin may reach; `*` for any, `*.example.com` for subdomains.
    var hosts: [String]?
    var secrets: [String]?
    var sources: [Source]
    var legacy: [String: Legacy]?
    var updateURL: String?
    var repository: String?
    var bugs: String?

    enum Problem: LocalizedError, Equatable {
        case format(Int)
        case invalidID(String)
        case invalidSourceID(String)
        case duplicateSource(String)
        case noSources
        case unknownCapability(String)
        case unknownPermission(String)
        case invalidMain
        case invalidPath(String)
        case invalidVersion(String)
        case legacyNotASource(String)
        case unknownLegacyPlatform(String)
        case hostTooOld(String)

        var errorDescription: String? {
            switch self {
            case .format(let value): return String(localized: "插件格式版本 \(value) 不受支持")
            case .invalidID(let id): return String(localized: "插件 id 无效：\(id)")
            case .invalidSourceID(let id): return String(localized: "平台 id 无效：\(id)")
            case .duplicateSource(let id): return String(localized: "平台 id 重复：\(id)")
            case .noSources: return String(localized: "插件没有声明任何平台或音源")
            case .unknownCapability(let id): return String(localized: "当前版本的 Coda 不支持能力 \(id)")
            case .unknownPermission(let name): return String(localized: "未知的权限：\(name)")
            case .invalidMain: return String(localized: "插件入口文件无效")
            case .invalidPath(let path): return String(localized: "插件路径无效：\(path)")
            case .invalidVersion(let value): return String(localized: "版本号无效：\(value)")
            case .legacyNotASource(let id): return String(localized: "承接的旧平台 \(id) 不是插件声明的平台")
            case .unknownLegacyPlatform(let id): return String(localized: "没有可承接的旧平台 \(id)")
            case .hostTooOld(let range): return String(localized: "需要 Coda \(range)")
            }
        }
    }

    /// Checks everything that can be checked without running the plugin. A bare
    /// executable (`swift run`) has no version, so `host` is not checked there.
    func validate(hostVersion: String? = PluginManifest.bundleVersion) throws {
        guard coda == Self.formatVersion else { throw Problem.format(coda) }
        guard Self.isValidID(id) else { throw Problem.invalidID(id) }
        guard SemanticVersion(version) != nil else { throw Problem.invalidVersion(version) }
        guard Self.isSafePackagePath(main), main.hasSuffix(".js") else { throw Problem.invalidMain }
        // Every path the host may read from the package stays inside it:
        // no absolute paths, no `..` components (symlinks are checked again
        // against the real directory when the file is opened).
        for path in [locales, assets].compactMap({ $0 }) where !Self.isSafePackagePath(path) {
            throw Problem.invalidPath(path)
        }
        guard !sources.isEmpty else { throw Problem.noSources }
        var seen = Set<String>()
        for source in sources {
            if let image = source.mark?.image, !Self.isSafePackagePath(image) { throw Problem.invalidPath(image) }
            guard MusicProvider(rawValue: source.id) != nil else { throw Problem.invalidSourceID(source.id) }
            guard seen.insert(source.id).inserted else { throw Problem.duplicateSource(source.id) }
            for capability in source.requires where !Self.hostCapabilities.contains(capability) {
                throw Problem.unknownCapability(capability)
            }
        }
        for permission in permissions ?? [] where !Self.permissions.contains(permission) {
            throw Problem.unknownPermission(permission)
        }
        for (platform, _) in legacy ?? [:] {
            guard seen.contains(platform) else { throw Problem.legacyNotASource(platform) }
            guard let provider = MusicProvider(rawValue: platform), MusicProvider.legacy.contains(provider) else {
                throw Problem.unknownLegacyPlatform(platform)
            }
        }
        if let host, let hostVersion, !SemanticVersion.satisfies(hostVersion, range: host) { throw Problem.hostTooOld(host) }
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }

    /// A package-relative path that cannot leave the package by spelling:
    /// relative, no `..` component, no backslashes. A trailing slash (a
    /// folder) is fine.
    static func isSafePackagePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard !trimmed.isEmpty else { return false }
        return trimmed.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != ".." }
    }

    /// `relative` resolved inside `directory`, or nil when it escapes —
    /// including through a symlink. The directory itself may be a symlink
    /// (a development folder); both sides are resolved before comparing.
    static func containedURL(_ relative: String, in directory: URL) -> URL? {
        guard isSafePackagePath(relative) else { return nil }
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let candidate = base.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path == base.path || candidate.path.hasPrefix(base.path + "/") else { return nil }
        return candidate
    }

    func allows(permission: String) -> Bool { (permissions ?? []).contains(permission) }

    /// Whether the plugin may reach `host` (`hosts` patterns; none declared allows none).
    func allows(host: String) -> Bool {
        let host = host.lowercased()
        return (hosts ?? []).contains { pattern in
            let pattern = pattern.lowercased()
            if pattern == "*" { return true }
            if pattern.hasPrefix("*.") {
                let base = String(pattern.dropFirst(2))
                return host == base || host.hasSuffix("." + base)
            }
            return host == pattern
        }
    }

    /// Whether a cookie for `domain` (with or without the leading dot) belongs
    /// to a declared host: the domain is a declared host, under one, or a
    /// parent of one — sign-in cookies are commonly set for the parent
    /// (`.163.com` for `music.163.com`). Anything unrelated is refused, so a
    /// web session can neither plant nor hand back another site's cookies.
    func allows(cookieDomain domain: String) -> Bool {
        var bare = domain.lowercased()
        if bare.hasPrefix(".") { bare = String(bare.dropFirst()) }
        guard !bare.isEmpty, !bare.contains(" "), bare.contains(".") || bare == "localhost" else { return false }
        if allows(host: bare) { return true }
        return (hosts ?? []).contains { pattern in
            let pattern = pattern.lowercased()
            if pattern == "*" { return true }
            let base = pattern.hasPrefix("*.") ? String(pattern.dropFirst(2)) : pattern
            return base.hasSuffix("." + bare)
        }
    }

    static var bundleVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    static var appVersion: String { bundleVersion ?? "0.0.0" }
}

/// `major.minor.patch`, compared numerically.
struct SemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let parts: [Int]

    init?(_ text: String) {
        let core = text.trimmingCharacters(in: .whitespaces).split(separator: "-", maxSplits: 1).first.map(String.init) ?? ""
        let numbers = core.split(separator: ".").map { Int($0) }
        guard (1...3).contains(numbers.count), numbers.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        parts = numbers.map { $0! } + Array(repeating: 0, count: 3 - numbers.count)
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }

    /// `>=0.2.0`, `<1.0.0`, `>=0.2 <1`, `0.2.0` (exact), `*`; space-separated terms all hold.
    static func satisfies(_ version: String, range: String) -> Bool {
        guard let value = SemanticVersion(version) else { return true }
        for term in range.split(separator: " ") where term != "*" {
            let text = String(term)
            if let op = [">=", "<=", ">", "<", "="].first(where: { text.hasPrefix($0) }) {
                guard let bound = SemanticVersion(String(text.dropFirst(op.count))) else { return false }
                let holds: Bool = switch op {
                case ">=": value >= bound
                case "<=": value <= bound
                case ">": value > bound
                case "<": value < bound
                default: value == bound
                }
                if !holds { return false }
            } else {
                guard let bound = SemanticVersion(text), bound == value else { return false }
            }
        }
        return true
    }
}
