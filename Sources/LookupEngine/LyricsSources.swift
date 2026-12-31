import Foundation

/// Which services are asked for lyrics. They are asked in this order: the user's own server,
/// LRCLIB, Karalyr, Lyrics.ovh.
public struct LyricsSources: Equatable, Sendable {
    public static let customName = "Custom"
    public static let karalyrBaseURL = "https://www.karalyr.com"

    public var useLRCLIB: Bool
    public var useKaralyr: Bool
    public var useLyricsOvh: Bool
    /// As typed; only used when `endpoint` accepts it
    public var customURL: String

    public init(useLRCLIB: Bool = true, useKaralyr: Bool = false, useLyricsOvh: Bool = true, customURL: String = "") {
        self.useLRCLIB = useLRCLIB
        self.useKaralyr = useKaralyr
        self.useLyricsOvh = useLyricsOvh
        self.customURL = customURL
    }

    public var endpoint: String? { Self.normalizedEndpoint(customURL) }

    public var isCustomURLInvalid: Bool {
        !customURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && endpoint == nil
    }

    /// Changes exactly when other services are asked
    public var signature: String {
        "\(useLRCLIB) \(useKaralyr) \(useLyricsOvh) \(endpoint ?? "")"
    }

    /// An `http` or `https` address without trailing slashes; nil for anything else
    public static func normalizedEndpoint(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.contains(where: \.isWhitespace),
              let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              parts.host?.isEmpty == false,
              parts.query == nil, parts.fragment == nil, parts.user == nil, parts.password == nil
        else { return nil }
        return text
    }

    public static func displayName(_ source: String) -> String {
        source == customName ? String(localized: "Custom", comment: "Lyrics source: the user's own server") : source
    }

    public func providers() -> [any LyricsProvider] {
        var list: [any LyricsProvider] = []
        if let endpoint {
            list.append(LrcLibProvider(gate: .customLyrics, name: Self.customName, baseURL: endpoint))
        }
        if useLRCLIB { list.append(LrcLibProvider()) }
        if useKaralyr {
            list.append(LrcLibProvider(
                gate: .karalyr, name: "Karalyr", baseURL: Self.karalyrBaseURL,
                headers: ["X-Karalyr-Client": AppUserAgent.karalyrClient]
            ))
        }
        if useLyricsOvh { list.append(LyricsOvhProvider()) }
        return list
    }

    // MARK: - Settings

    private enum Key {
        static let lrclib = "tagcraft.lyrics.useLRCLIB"
        static let karalyr = "tagcraft.lyrics.useKaralyr"
        static let lyricsOvh = "tagcraft.lyrics.useLyricsOvh"
        static let customURL = "tagcraft.lyrics.customURL"
    }

    public static func load(from defaults: UserDefaults = .standard) -> LyricsSources {
        var sources = LyricsSources()
        if let value = defaults.object(forKey: Key.lrclib) as? Bool { sources.useLRCLIB = value }
        if let value = defaults.object(forKey: Key.karalyr) as? Bool { sources.useKaralyr = value }
        if let value = defaults.object(forKey: Key.lyricsOvh) as? Bool { sources.useLyricsOvh = value }
        sources.customURL = defaults.string(forKey: Key.customURL) ?? ""
        return sources
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(useLRCLIB, forKey: Key.lrclib)
        defaults.set(useKaralyr, forKey: Key.karalyr)
        defaults.set(useLyricsOvh, forKey: Key.lyricsOvh)
        defaults.set(customURL, forKey: Key.customURL)
    }
}
