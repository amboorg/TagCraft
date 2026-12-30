import AppKit
import Foundation
import Observation

public struct AppUpdateInfo: Equatable, Sendable {
    public let version: String
    public let releaseURL: URL
    public let downloadURL: URL
    public let notes: String
}

@MainActor
@Observable
public final class UpdateChecker {
    public var isChecking: Bool = false
    public var availableUpdate: AppUpdateInfo? = nil
    public var showUpdateAlert: Bool = false
    public var statusAlertTitle: String = ""
    public var statusAlertMessage: String = ""
    public var showStatusAlert: Bool = false
    public var autoCheckOnLaunch: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckOnLaunch, forKey: Self.autoCheckEnabledKey)
        }
    }

    private static let repo = "amboorg/TagCraft"
    private static let lastCheckKey = "lastUpdateCheckDate"
    private static let autoCheckEnabledKey = "autoCheckUpdatesOnLaunch"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60
    public static let brewUpgradeCommand = "brew upgrade --cask tagcraft"

    public init() {
        if UserDefaults.standard.object(forKey: Self.autoCheckEnabledKey) == nil {
            self.autoCheckOnLaunch = true
        } else {
            self.autoCheckOnLaunch = UserDefaults.standard.bool(forKey: Self.autoCheckEnabledKey)
        }
    }

    public var currentVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.1"
        return short.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func checkForUpdates(userInitiated: Bool) async {
        guard !isChecking else { return }

        if !userInitiated {
            guard autoCheckOnLaunch else { return }
            let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
            if last > 0 && Date().timeIntervalSince1970 - last < Self.autoCheckInterval {
                return
            }
        }

        isChecking = true
        defer { isChecking = false }

        guard let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TagCraft/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                if userInitiated {
                    presentStatus(
                        title: String(localized: "Update Check Failed", comment: "Alert title when checking for updates fails"),
                        message: String(localized: "Could not reach GitHub Releases. Please try again later.", comment: "Alert message when update check cannot reach GitHub")
                    )
                }
                return
            }

            if http.statusCode == 403 || http.statusCode == 429 {
                if userInitiated {
                    presentStatus(
                        title: String(localized: "Update Check Failed", comment: "Alert title when checking for updates fails"),
                        message: String(localized: "GitHub API rate limit reached. Please try again later.", comment: "Alert message when GitHub API returns rate limit error")
                    )
                }
                return
            }

            guard (200...299).contains(http.statusCode),
                  let parsed = Self.parseReleaseJSON(data)
            else {
                if userInitiated {
                    presentStatus(
                        title: String(localized: "Update Check Failed", comment: "Alert title when checking for updates fails"),
                        message: String(localized: "Could not reach GitHub Releases. Please try again later.", comment: "Alert message when update check cannot reach GitHub")
                    )
                }
                return
            }

            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)

            if Self.isVersion(parsed.version, newerThan: currentVersion) {
                availableUpdate = parsed
                showUpdateAlert = true
            } else if userInitiated {
                presentStatus(
                    title: String(localized: "You’re Up to Date", comment: "Alert title when running the latest version"),
                    message: String(localized: "TagCraft \(currentVersion) is currently the newest version available.", comment: "Alert message confirming no newer version exists")
                )
            }
        } catch {
            if userInitiated {
                presentStatus(
                    title: String(localized: "Update Check Failed", comment: "Alert title when checking for updates fails"),
                    message: String(localized: "Could not reach GitHub Releases. Please try again later.", comment: "Alert message when update check cannot reach GitHub")
                )
            }
        }
    }

    public func openDownload() {
        guard let url = availableUpdate?.downloadURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func openReleasePage() {
        guard let url = availableUpdate?.releaseURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func copyBrewUpgradeCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.brewUpgradeCommand, forType: .string)
    }

    private func presentStatus(title: String, message: String) {
        statusAlertTitle = title
        statusAlertMessage = message
        showStatusAlert = true
    }

    // MARK: - Pure SemVer & GitHub Release JSON Parsers (Unit-Testable)

    nonisolated public static func parseSemVer(_ value: String) -> (major: Int, minor: Int, patch: Int)? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = (trimmed.hasPrefix("v") || trimmed.hasPrefix("V"))
            ? String(trimmed.dropFirst())
            : trimmed
        // Strip optional pre-release/build suffix (e.g. -beta.1, +build)
        let core = stripped.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? stripped
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0,
              let patch = Int(parts[2]), patch >= 0
        else {
            return nil
        }
        return (major, minor, patch)
    }

    nonisolated public static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        guard let a = parseSemVer(lhs), let b = parseSemVer(rhs) else { return false }
        if a.major != b.major { return a.major > b.major }
        if a.minor != b.minor { return a.minor > b.minor }
        return a.patch > b.patch
    }

    nonisolated public static func parseReleaseJSON(_ data: Data) -> AppUpdateInfo? {
        guard let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
            return nil
        }
        let remoteTag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parseSemVer(remoteTag) != nil else { return nil }

        let fallbackURL = URL(string: release.htmlURL)
            ?? URL(string: "https://github.com/\(repo)/releases/latest")!
        let assets = release.assets ?? []
        let macAsset = assets.first(where: { asset in
            let name = asset.name.lowercased()
            return name.contains("mac") && (name.hasSuffix(".zip") || name.hasSuffix(".dmg"))
        }) ?? assets.first(where: { asset in
            let name = asset.name.lowercased()
            return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
        })
        let downloadURL = macAsset.flatMap { URL(string: $0.browserDownloadURL) } ?? fallbackURL
        let summary = String(
            (release.body ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix(400)
        )
        return AppUpdateInfo(
            version: remoteTag,
            releaseURL: fallbackURL,
            downloadURL: downloadURL,
            notes: summary
        )
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let htmlURL: String
    let body: String?
    let assets: [GitHubAsset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}
