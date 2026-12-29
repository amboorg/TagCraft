use std::time::Duration;

use reqwest::Client;
use serde::Deserialize;

use crate::models::{AppUpdateInfo, UpdateCheckResult};

const REPO: &str = "amboorg/TagCraft";

pub fn parse_semver(value: &str) -> Option<(u64, u64, u64)> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return None;
    }
    let stripped = trimmed
        .strip_prefix('v')
        .or_else(|| trimmed.strip_prefix('V'))
        .unwrap_or(trimmed);
    let core = stripped.split(['-', '+']).next().unwrap_or(stripped);
    let parts: Vec<&str> = core.split('.').collect();
    if parts.len() != 3 {
        return None;
    }
    let major = parts[0].parse::<u64>().ok()?;
    let minor = parts[1].parse::<u64>().ok()?;
    let patch = parts[2].parse::<u64>().ok()?;
    Some((major, minor, patch))
}

pub fn is_version_newer(candidate: &str, current: &str) -> bool {
    let (Some(a), Some(b)) = (parse_semver(candidate), parse_semver(current)) else {
        return false;
    };
    a > b
}

pub fn parse_release_json(raw: &str) -> Option<AppUpdateInfo> {
    parse_release_json_for_mode(raw, false)
}

pub fn parse_release_json_for_mode(raw: &str, prefer_portable: bool) -> Option<AppUpdateInfo> {
    let release: GitHubReleaseDTO = serde_json::from_str(raw).ok()?;
    let tag = release.tag_name.trim().to_string();
    parse_semver(&tag)?;

    let release_url = if release.html_url.trim().is_empty() {
        format!("https://github.com/{}/releases/latest", REPO)
    } else {
        release.html_url.trim().to_string()
    };

    let assets = release.assets.unwrap_or_default();
    let portable_asset = if prefer_portable {
        assets.iter().find(|a| {
            let n = a.name.to_lowercase();
            n.contains("portable") && n.ends_with(".zip")
        })
    } else {
        None
    };
    let win_asset = portable_asset
        .or_else(|| {
            assets.iter().find(|a| {
                let n = a.name.to_lowercase();
                n.ends_with(".exe") || n.ends_with(".msi")
            })
        })
        .or_else(|| assets.first());

    let download_url = win_asset
        .map(|a| a.browser_download_url.clone())
        .filter(|u| !u.is_empty())
        .unwrap_or_else(|| release_url.clone());

    let notes: String = release
        .body
        .unwrap_or_default()
        .trim()
        .chars()
        .take(400)
        .collect();

    Some(AppUpdateInfo {
        version: tag,
        release_url,
        download_url,
        notes,
    })
}

pub async fn check_for_updates(current_version: &str) -> UpdateCheckResult {
    let client = match Client::builder()
        .timeout(Duration::from_secs(10))
        .user_agent(format!("TagCraft/{}", current_version))
        .build()
    {
        Ok(c) => c,
        Err(e) => {
            return UpdateCheckResult {
                status: "error".into(),
                current_version: current_version.into(),
                update: None,
                message: Some(e.to_string()),
            };
        }
    };

    let url = format!("https://api.github.com/repos/{}/releases/latest", REPO);
    let resp = match client
        .get(&url)
        .header("Accept", "application/vnd.github+json")
        .send()
        .await
    {
        Ok(r) => r,
        Err(_) => {
            return UpdateCheckResult {
                status: "error".into(),
                current_version: current_version.into(),
                update: None,
                message: Some("Could not reach GitHub Releases. Please try again later.".into()),
            };
        }
    };

    let code = resp.status().as_u16();
    if code == 403 || code == 429 {
        return UpdateCheckResult {
            status: "rateLimited".into(),
            current_version: current_version.into(),
            update: None,
            message: Some("GitHub API rate limit reached. Please try again later.".into()),
        };
    }
    if !(200..300).contains(&code) {
        return UpdateCheckResult {
            status: "error".into(),
            current_version: current_version.into(),
            update: None,
            message: Some("Could not reach GitHub Releases. Please try again later.".into()),
        };
    }

    let Ok(body) = resp.text().await else {
        return UpdateCheckResult {
            status: "error".into(),
            current_version: current_version.into(),
            update: None,
            message: Some("Failed to read GitHub Releases response.".into()),
        };
    };

    let Some(parsed) = parse_release_json_for_mode(&body, crate::paths::shared().is_portable()) else {
        return UpdateCheckResult {
            status: "error".into(),
            current_version: current_version.into(),
            update: None,
            message: Some("Invalid GitHub Releases payload.".into()),
        };
    };

    if is_version_newer(&parsed.version, current_version) {
        UpdateCheckResult {
            status: "available".into(),
            current_version: current_version.into(),
            update: Some(parsed),
            message: None,
        }
    } else {
        UpdateCheckResult {
            status: "upToDate".into(),
            current_version: current_version.into(),
            update: None,
            message: Some(format!(
                "TagCraft {} is currently the newest version available.",
                current_version
            )),
        }
    }
}

#[derive(Deserialize)]
struct GitHubReleaseDTO {
    tag_name: String,
    html_url: String,
    body: Option<String>,
    assets: Option<Vec<GitHubAssetDTO>>,
}

#[derive(Deserialize)]
struct GitHubAssetDTO {
    name: String,
    browser_download_url: String,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn semver_comparison_handles_v_prefix_and_strict_ordering() {
        assert_eq!(parse_semver("v1.1.0"), Some((1, 1, 0)));
        assert_eq!(parse_semver("1.0.2"), Some((1, 0, 2)));
        assert_eq!(parse_semver("V2.10.3-beta.1"), Some((2, 10, 3)));
        assert_eq!(parse_semver("invalid"), None);
        assert_eq!(parse_semver("1.0"), None);

        assert!(is_version_newer("v1.1.0", "1.0.2"));
        assert!(is_version_newer("1.10.0", "v1.2.9"));
        assert!(is_version_newer("2.0.0", "1.99.99"));
        assert!(!is_version_newer("v1.1.0", "1.1.0"));
        assert!(!is_version_newer("v1.0.9", "1.1.0"));
        assert!(!is_version_newer("not-a-version", "1.1.0"));
    }

    #[test]
    fn parses_github_release_json_and_picks_windows_installer() {
        let sample = r#"{
            "tag_name": "v1.2.0",
            "html_url": "https://github.com/amboorg/TagCraft/releases/tag/v1.2.0",
            "body": "- Release-First Album Lookup\n- Discogs & AcoustID integration",
            "assets": [
                {
                    "name": "TagCraft-1.2.0-macOS.zip",
                    "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft-1.2.0-macOS.zip"
                },
                {
                    "name": "TagCraft_1.2.0_x64-setup.exe",
                    "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft_1.2.0_x64-setup.exe"
                }
            ]
        }"#;

        let parsed = parse_release_json(sample).expect("should parse release JSON");
        assert_eq!(parsed.version, "v1.2.0");
        assert_eq!(
            parsed.release_url,
            "https://github.com/amboorg/TagCraft/releases/tag/v1.2.0"
        );
        assert_eq!(
            parsed.download_url,
            "https://github.com/amboorg/TagCraft/releases/download/v1.2.0/TagCraft_1.2.0_x64-setup.exe"
        );
        assert!(parsed.notes.contains("Release-First Album Lookup"));
    }

    #[test]
    fn prefers_portable_zip_asset_when_in_portable_mode() {
        let sample = r#"{
            "tag_name": "v1.3.0",
            "html_url": "https://github.com/amboorg/TagCraft/releases/tag/v1.3.0",
            "body": "Portable release",
            "assets": [
                {
                    "name": "TagCraft-1.3.0-macOS.zip",
                    "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.3.0/TagCraft-1.3.0-macOS.zip"
                },
                {
                    "name": "TagCraft_1.3.0_x64-setup.exe",
                    "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.3.0/TagCraft_1.3.0_x64-setup.exe"
                },
                {
                    "name": "TagCraft_1.3.0_x64-portable.zip",
                    "browser_download_url": "https://github.com/amboorg/TagCraft/releases/download/v1.3.0/TagCraft_1.3.0_x64-portable.zip"
                }
            ]
        }"#;

        let portable = parse_release_json_for_mode(sample, true).expect("should parse");
        assert!(portable.download_url.ends_with("TagCraft_1.3.0_x64-portable.zip"));

        let installed = parse_release_json_for_mode(sample, false).expect("should parse");
        assert!(installed.download_url.ends_with("TagCraft_1.3.0_x64-setup.exe"));
    }
}
