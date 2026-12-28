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

    private static let repo = "amboorg/TagCraft"
    private static let lastCheckKey = "lastUpdateCheckDate"
    private static let autoCheckInterval: TimeInterval = 24 * 60 * 60

    public init() {}

    public var currentVersion: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
        return short.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func checkForUpdates(userInitiated: Bool) async {
        guard !isChecking else { return }

        if !userInitiated {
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
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                if userInitiated {
                    presentStatus(
                        title: String(localized: "Update Check Failed", comment: "Alert title when checking for updates fails"),
                        message: String(localized: "Could not reach GitHub Releases. Please try again later.", comment: "Alert message when update check cannot reach GitHub")
                    )
                }
                return
            }

            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let remoteTag = release.tagName
            let cleanRemote = remoteTag.trimmingCharacters(in: CharacterSet(charactersIn: "vV \t\n"))

            if Self.isVersion(cleanRemote, newerThan: currentVersion) {
                let fallbackURL = URL(string: release.htmlURL)
                    ?? URL(string: "https://github.com/\(Self.repo)/releases/latest")!
                let macAsset = release.assets.first(where: { asset in
                    let name = asset.name.lowercased()
                    return name.contains("mac") && (name.hasSuffix(".zip") || name.hasSuffix(".dmg"))
                }) ?? release.assets.first(where: { asset in
                    let name = asset.name.lowercased()
                    return name.hasSuffix(".zip") || name.hasSuffix(".dmg")
                })
                let downloadURL = macAsset.flatMap { URL(string: $0.browserDownloadURL) } ?? fallbackURL
                let summary = (release.body ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(320)

                availableUpdate = AppUpdateInfo(
                    version: remoteTag,
                    releaseURL: fallbackURL,
                    downloadURL: downloadURL,
                    notes: String(summary)
                )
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

    private func presentStatus(title: String, message: String) {
        statusAlertTitle = title
        statusAlertMessage = message
        showStatusAlert = true
    }

    private static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let a = parseVersionComponents(lhs)
        let b = parseVersionComponents(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return false
    }

    private static func parseVersionComponents(_ value: String) -> [Int] {
        value
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV \t\n"))
            .split(separator: ".")
            .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }
}

private struct GitHubRelease: Decodable {
    let tagName: String
    let htmlURL: String
    let body: String?
    let assets: [GitHubAsset]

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
