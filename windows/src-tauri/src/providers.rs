use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::time::{Duration, Instant};

use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::header::HeaderMap;
use reqwest::Client;
use serde::Deserialize;
use tokio::sync::Mutex;

use crate::audio::extract_year;
use crate::lookup::{
    extract_query, score_candidate, string_similarity, ParsedTrackQuery,
};
use crate::models::{
    AlbumRelease, AlbumReleaseTrack, ArtworkPayload, AudioMetadata, AutoTagOptions, FpcalcStatus,
    LookupTrackInput, SearchCandidate, TrackLookupResult,
};

pub const USER_AGENT: &str = "TagCraft/1.1.0 (+https://github.com/amboorg/TagCraft)";

static PROVIDER_CLIENT: Lazy<Client> = Lazy::new(|| {
    Client::builder()
        .timeout(Duration::from_secs(15))
        .user_agent(USER_AGENT)
        .build()
        .expect("Failed to create HTTP client")
});

static DISCOGS_NEXT_ALLOWED: Lazy<Mutex<Instant>> =
    Lazy::new(|| Mutex::new(Instant::now() - Duration::from_secs(5)));

static ACOUSTID_LAST_REQ: Lazy<Mutex<Instant>> =
    Lazy::new(|| Mutex::new(Instant::now() - Duration::from_secs(5)));

static MB_REL_LAST_REQ: Lazy<Mutex<Instant>> =
    Lazy::new(|| Mutex::new(Instant::now() - Duration::from_secs(5)));

static DISCOGS_SUFFIX_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"\s*\(\d+\)\s*$").unwrap());

static DISCOGS_POS_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^(?:(?:cd|disc|disk|d)\s*)?(\d{1,2})[\-\.](\d{1,3})$").unwrap());

// ============================================================================
// 1. Discogs API + Rate Limiter (<= 55 req/min, X-Discogs-Ratelimit-Remaining, 429)
// ============================================================================

#[derive(Debug, Clone, PartialEq)]
pub struct DiscogsRateLimitDecision {
    pub remaining: Option<u32>,
    pub retry_after_secs: Option<f64>,
    pub should_retry: bool,
    pub suggested_delay_secs: f64,
}

pub fn evaluate_discogs_rate_limit(
    status_code: u16,
    remaining: Option<u32>,
    retry_after: Option<f64>,
) -> DiscogsRateLimitDecision {
    if status_code == 429 {
        let delay = retry_after.unwrap_or(5.0).clamp(1.0, 30.0);
        return DiscogsRateLimitDecision {
            remaining: remaining.or(Some(0)),
            retry_after_secs: retry_after,
            should_retry: true,
            suggested_delay_secs: delay,
        };
    }

    if let Some(rem) = remaining {
        if rem <= 1 {
            return DiscogsRateLimitDecision {
                remaining: Some(rem),
                retry_after_secs: None,
                should_retry: false,
                suggested_delay_secs: 6.0,
            };
        } else if rem <= 5 {
            return DiscogsRateLimitDecision {
                remaining: Some(rem),
                retry_after_secs: None,
                should_retry: false,
                suggested_delay_secs: 2.2,
            };
        }
    }

    DiscogsRateLimitDecision {
        remaining,
        retry_after_secs: retry_after,
        should_retry: false,
        suggested_delay_secs: 0.0,
    }
}

fn evaluate_discogs_headers(status_code: u16, headers: &HeaderMap) -> DiscogsRateLimitDecision {
    let remaining = headers
        .get("x-discogs-ratelimit-remaining")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<u32>().ok());
    let retry_after = headers
        .get("retry-after")
        .and_then(|v| v.to_str().ok())
        .and_then(|s| s.trim().parse::<f64>().ok());
    evaluate_discogs_rate_limit(status_code, remaining, retry_after)
}

async fn discogs_wait_turn() {
    let mut next_allowed = DISCOGS_NEXT_ALLOWED.lock().await;
    let now = Instant::now();
    if now < *next_allowed {
        let wait = (*next_allowed - now).min(Duration::from_secs(15));
        tokio::time::sleep(wait).await;
    }
    // <= 55 requests per minute (~1.091s spacing)
    *next_allowed = Instant::now() + Duration::from_millis(1100);
}

async fn discogs_record_delay(delay_secs: f64) {
    if delay_secs > 0.0 {
        let mut next_allowed = DISCOGS_NEXT_ALLOWED.lock().await;
        let candidate = Instant::now() + Duration::from_secs_f64(delay_secs.min(30.0));
        if candidate > *next_allowed {
            *next_allowed = candidate;
        }
    }
}

async fn discogs_get(url: &str, token: &str) -> Result<String, String> {
    let clean_token = token.trim();
    if clean_token.is_empty() {
        return Err("Discogs token is empty".into());
    }

    for attempt in 0..=2 {
        discogs_wait_turn().await;
        let resp = PROVIDER_CLIENT
            .get(url)
            .header("Authorization", format!("Discogs token={}", clean_token))
            .header("Accept", "application/json")
            .send()
            .await
            .map_err(|e| e.to_string())?;

        let status = resp.status().as_u16();
        let decision = evaluate_discogs_headers(status, resp.headers());
        discogs_record_delay(decision.suggested_delay_secs).await;

        if (200..300).contains(&status) {
            return resp.text().await.map_err(|e| e.to_string());
        }
        if status == 401 || status == 403 {
            return Err("Invalid Discogs Personal Access Token".into());
        }
        if decision.should_retry && attempt < 2 {
            let wait = decision.suggested_delay_secs.clamp(1.0, 12.0);
            tokio::time::sleep(Duration::from_secs_f64(wait)).await;
            continue;
        }
        if status == 429 {
            return Err("Discogs rate limit reached — try again shortly".into());
        }
        return Err(format!("Discogs returned HTTP {}", status));
    }

    Err("Discogs request failed".into())
}

pub async fn test_discogs_token(token: &str) -> Result<String, String> {
    let body = discogs_get("https://api.discogs.com/oauth/identity", token).await?;
    #[derive(Deserialize)]
    struct Identity {
        username: Option<String>,
    }
    let parsed: Identity = serde_json::from_str(&body).map_err(|e| e.to_string())?;
    Ok(parsed.username.unwrap_or_else(|| "Discogs user".into()))
}

pub fn clean_discogs_artist(name: &str) -> String {
    DISCOGS_SUFFIX_RE.replace(name, "").trim().to_string()
}

pub fn parse_discogs_duration(raw: &str) -> Option<f64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parts: Vec<f64> = trimmed
        .split(':')
        .filter_map(|p| p.parse::<f64>().ok())
        .collect();
    match parts.len() {
        2 => Some(parts[0] * 60.0 + parts[1]),
        3 => Some(parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]),
        _ => None,
    }
}

#[allow(dead_code)]
pub fn parse_discogs_position(pos: &str, fallback_index: u32) -> (u32, u32) {
    parse_discogs_position_with_default(pos, fallback_index, 1)
}

pub fn parse_discogs_position_with_default(
    pos: &str,
    fallback_index: u32,
    default_disc: u32,
) -> (u32, u32) {
    let base_disc = default_disc.max(1);
    let trimmed = pos.trim();
    if trimmed.is_empty() {
        return (base_disc, fallback_index);
    }
    if let Some(caps) = DISCOGS_POS_RE.captures(trimmed) {
        if let (Some(d), Some(t)) = (
            caps.get(1).and_then(|m| m.as_str().parse::<u32>().ok()),
            caps.get(2).and_then(|m| m.as_str().parse::<u32>().ok()),
        ) {
            return (d.max(1), t.max(1));
        }
    }
    if let Ok(n) = trimmed.parse::<u32>() {
        if n > 0 {
            return (base_disc, n);
        }
    }
    (base_disc, fallback_index)
}

pub fn parse_discogs_search_ids(raw: &str) -> Vec<i64> {
    #[derive(Deserialize)]
    struct SearchItem {
        id: i64,
    }
    #[derive(Deserialize)]
    struct SearchResp {
        results: Option<Vec<SearchItem>>,
    }
    serde_json::from_str::<SearchResp>(raw)
        .ok()
        .and_then(|r| r.results)
        .map(|items| items.into_iter().map(|i| i.id).collect())
        .unwrap_or_default()
}

pub fn parse_discogs_release_detail(raw: &str) -> Option<AlbumRelease> {
    let dto: DiscogsReleaseDTO = serde_json::from_str(raw).ok()?;
    let title = dto.title.trim().to_string();
    if title.is_empty() {
        return None;
    }

    let artist = clean_discogs_artist(
        dto.artists_sort
            .as_deref()
            .or_else(|| dto.artists.as_ref().and_then(|a| a.first().map(|x| x.name.as_str())))
            .unwrap_or(""),
    );

    let is_compilation = artist.to_lowercase().contains("various")
        || dto.formats.as_ref().map_or(false, |fmts| {
            fmts.iter().any(|f| {
                f.descriptions.as_ref().map_or(false, |ds| {
                    ds.iter().any(|d| d.to_lowercase().contains("compilation"))
                })
            })
        });

    let first_label = dto.labels.as_ref().and_then(|ls| ls.first());
    let label = first_label
        .map(|l| clean_discogs_artist(&l.name))
        .unwrap_or_default();
    let raw_catno = first_label
        .and_then(|l| l.catno.as_deref())
        .unwrap_or("")
        .trim();
    let catalog_number = if raw_catno.eq_ignore_ascii_case("none") || raw_catno == "-" {
        String::new()
    } else {
        raw_catno.to_string()
    };

    let mut genre_parts: Vec<String> = Vec::new();
    for g in dto
        .genres
        .unwrap_or_default()
        .into_iter()
        .chain(dto.styles.unwrap_or_default())
    {
        if !g.is_empty() && !genre_parts.contains(&g) {
            genre_parts.push(g);
            if genre_parts.len() >= 2 {
                break;
            }
        }
    }
    let genre = genre_parts.join(", ");

    let year = if let Some(y) = dto.year {
        if y > 0 {
            y.to_string()
        } else {
            String::new()
        }
    } else if let Some(rel) = dto.released {
        extract_year(&rel)
    } else {
        String::new()
    };

    let primary_img = dto
        .images
        .as_ref()
        .and_then(|imgs| {
            imgs.iter()
                .find(|i| i.img_type.as_deref() == Some("primary"))
                .or_else(|| imgs.first())
        });
    let artwork_url = primary_img.and_then(|i| i.uri.clone());
    let thumbnail_url = primary_img.and_then(|i| i.uri150.clone().or_else(|| i.uri.clone()));

    let mut tracks = Vec::new();
    let mut auto_num = 0u32;
    let mut heading_disc = 1u32;
    let mut per_heading_track = 0u32;
    for item in dto.tracklist.unwrap_or_default() {
        if let Some(ref t) = item.type_ {
            if t.eq_ignore_ascii_case("heading") {
                if let Some(d) = crate::lookup::parse_disc_number_from_text(&item.title) {
                    heading_disc = d;
                    per_heading_track = 0;
                }
                continue;
            }
            if !t.is_empty() && !t.eq_ignore_ascii_case("track") {
                continue;
            }
        }
        let trk_title = item.title.trim().to_string();
        if trk_title.is_empty() {
            continue;
        }
        auto_num += 1;
        per_heading_track += 1;
        let fallback_idx = if heading_disc > 1 {
            per_heading_track
        } else {
            auto_num
        };
        let (disc_number, track_number) = parse_discogs_position_with_default(
            item.position.as_deref().unwrap_or(""),
            fallback_idx,
            heading_disc,
        );
        let trk_artist = if let Some(ref ta) = item.artists {
            if !ta.is_empty() {
                clean_discogs_artist(
                    &ta.iter()
                        .map(|a| a.name.as_str())
                        .collect::<Vec<_>>()
                        .join(", "),
                )
            } else {
                artist.clone()
            }
        } else {
            artist.clone()
        };
        let duration = parse_discogs_duration(item.duration.as_deref().unwrap_or(""));

        tracks.push(AlbumReleaseTrack {
            track_number,
            disc_number,
            title: trk_title,
            artist: trk_artist,
            duration,
        });
    }

    Some(AlbumRelease {
        id: format!("discogs-{}", dto.id),
        source: "Discogs".into(),
        title,
        artist,
        year,
        genre,
        label,
        catalog_number,
        artwork_url,
        thumbnail_url,
        tracks,
        is_compilation,
    })
}

async fn fetch_discogs_release_cached(id: i64, token: &str, bypass_cache: bool) -> Option<AlbumRelease> {
    let key = crate::cache::make_key("discogs", "release-detail", &[&id.to_string()]);
    let raw = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&key) {
            hit
        } else {
            let rel_url = format!("https://api.discogs.com/releases/{}", id);
            let fetched = discogs_get(&rel_url, token).await.ok()?;
            crate::cache::shared().set(&key, &fetched);
            fetched
        }
    } else {
        let rel_url = format!("https://api.discogs.com/releases/{}", id);
        let fetched = discogs_get(&rel_url, token).await.ok()?;
        crate::cache::shared().set(&key, &fetched);
        fetched
    };
    parse_discogs_release_detail(&raw)
}

pub async fn search_discogs_releases(
    artist: &str,
    album: &str,
    token: &str,
    max_details: usize,
    bypass_cache: bool,
) -> Vec<AlbumRelease> {
    if token.trim().is_empty() {
        return Vec::new();
    }
    let cache_key = crate::cache::make_key("discogs", "release-search", &[artist, album]);
    let body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&cache_key) {
            hit
        } else {
            let url = if !artist.is_empty() && !album.is_empty() {
                format!(
                    "https://api.discogs.com/database/search?type=release&artist={}&release_title={}&per_page=6",
                    urlencoding::encode(artist),
                    urlencoding::encode(album)
                )
            } else {
                let q = [artist, album]
                    .iter()
                    .filter(|s| !s.is_empty())
                    .copied()
                    .collect::<Vec<_>>()
                    .join(" ");
                if q.is_empty() {
                    return Vec::new();
                }
                format!(
                    "https://api.discogs.com/database/search?type=release&q={}&per_page=6",
                    urlencoding::encode(&q)
                )
            };
            let Ok(fetched) = discogs_get(&url, token).await else {
                return Vec::new();
            };
            crate::cache::shared().set(&cache_key, &fetched);
            fetched
        }
    } else {
        let url = if !artist.is_empty() && !album.is_empty() {
            format!(
                "https://api.discogs.com/database/search?type=release&artist={}&release_title={}&per_page=6",
                urlencoding::encode(artist),
                urlencoding::encode(album)
            )
        } else {
            let q = [artist, album]
                .iter()
                .filter(|s| !s.is_empty())
                .copied()
                .collect::<Vec<_>>()
                .join(" ");
            if q.is_empty() {
                return Vec::new();
            }
            format!(
                "https://api.discogs.com/database/search?type=release&q={}&per_page=6",
                urlencoding::encode(&q)
            )
        };
        let Ok(fetched) = discogs_get(&url, token).await else {
            return Vec::new();
        };
        crate::cache::shared().set(&cache_key, &fetched);
        fetched
    };

    let ids = parse_discogs_search_ids(&body);
    let mut releases = Vec::new();
    for id in ids.into_iter().take(max_details) {
        if let Some(rel) = fetch_discogs_release_cached(id, token, bypass_cache).await {
            releases.push(rel);
        }
    }
    releases
}

pub async fn search_discogs_track(
    query: &ParsedTrackQuery,
    track_duration: f64,
    token: &str,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    if token.trim().is_empty() {
        return Vec::new();
    }
    let cache_key = crate::cache::make_key(
        "discogs",
        "track-search",
        &[&query.artist, &query.title, &query.album_hint],
    );
    let body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&cache_key) {
            hit
        } else {
            let mut params = vec!["type=release".to_string(), "per_page=5".to_string()];
            if !query.artist.is_empty() {
                params.push(format!("artist={}", urlencoding::encode(&query.artist)));
            }
            if !query.title.is_empty() {
                params.push(format!("track={}", urlencoding::encode(&query.title)));
            }
            if !query.album_hint.is_empty() {
                params.push(format!(
                    "release_title={}",
                    urlencoding::encode(&query.album_hint)
                ));
            }
            if query.artist.is_empty() && query.title.is_empty() {
                let sq = query.search_query();
                if sq.is_empty() {
                    return Vec::new();
                }
                params.push(format!("q={}", urlencoding::encode(&sq)));
            }
            let url = format!("https://api.discogs.com/database/search?{}", params.join("&"));
            let Ok(fetched) = discogs_get(&url, token).await else {
                return Vec::new();
            };
            crate::cache::shared().set(&cache_key, &fetched);
            fetched
        }
    } else {
        let mut params = vec!["type=release".to_string(), "per_page=5".to_string()];
        if !query.artist.is_empty() {
            params.push(format!("artist={}", urlencoding::encode(&query.artist)));
        }
        if !query.title.is_empty() {
            params.push(format!("track={}", urlencoding::encode(&query.title)));
        }
        if !query.album_hint.is_empty() {
            params.push(format!(
                "release_title={}",
                urlencoding::encode(&query.album_hint)
            ));
        }
        if query.artist.is_empty() && query.title.is_empty() {
            let sq = query.search_query();
            if sq.is_empty() {
                return Vec::new();
            }
            params.push(format!("q={}", urlencoding::encode(&sq)));
        }
        let url = format!("https://api.discogs.com/database/search?{}", params.join("&"));
        let Ok(fetched) = discogs_get(&url, token).await else {
            return Vec::new();
        };
        crate::cache::shared().set(&cache_key, &fetched);
        fetched
    };
    let ids = parse_discogs_search_ids(&body);
    let mut out = Vec::new();
    for id in ids.into_iter().take(2) {
        if let Some(rel) = fetch_discogs_release_cached(id, token, bypass_cache).await {
            let total = rel.tracks.len();
            for trk in &rel.tracks {
                let mut meta = AudioMetadata::default();
                meta.title = trk.title.clone();
                meta.artist = if trk.artist.is_empty() {
                    rel.artist.clone()
                } else {
                    trk.artist.clone()
                };
                meta.album = rel.title.clone();
                meta.album_artist = rel.artist.clone();
                meta.year = rel.year.clone();
                meta.genre = rel.genre.clone();
                meta.label = rel.label.clone();
                meta.catalog_number = rel.catalog_number.clone();
                meta.track_number = trk.track_number.to_string();
                if total > 0 {
                    meta.track_total = total.to_string();
                }
                if trk.disc_number > 1 {
                    meta.disc_number = trk.disc_number.to_string();
                }
                let mut cand = SearchCandidate {
                    id: format!("{}-t{}-{}", rel.id, trk.disc_number, trk.track_number),
                    source: "Discogs".into(),
                    metadata: meta,
                    artwork_url: rel.artwork_url.clone(),
                    thumbnail_url: rel.thumbnail_url.clone(),
                    duration: trk.duration,
                    score: 0.0,
                    release_id: Some(rel.id.clone()),
                    is_compilation: rel.is_compilation,
                };
                cand.score = score_candidate(&cand, query, track_duration);
                out.push(cand);
            }
        }
    }
    out
}

// ============================================================================
// 2. AcoustID / Chromaprint (fpcalc detection, fingerprinting, API lookup)
// ============================================================================

#[derive(Debug, Clone, PartialEq)]
pub struct FingerprintOutput {
    pub duration: f64,
    pub fingerprint: String,
}

pub enum AcoustIdOutcome {
    Matched(Vec<SearchCandidate>),
    FpcalcNotFound,
    MissingApiKey,
    Failed(String),
}

pub fn detect_fpcalc() -> FpcalcStatus {
    let bin_names: &[&str] = if cfg!(windows) {
        &["fpcalc.exe", "fpcalc"]
    } else {
        &["fpcalc"]
    };

    // 1. Check alongside current executable (especially useful on Windows)
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            for name in bin_names {
                let candidate = dir.join(name);
                if candidate.is_file() {
                    return FpcalcStatus {
                        available: true,
                        path: Some(candidate.to_string_lossy().to_string()),
                    };
                }
            }
        }
    }

    // 2. Standard macOS / Unix locations
    #[cfg(not(windows))]
    {
        for p in [
            "/opt/homebrew/bin/fpcalc",
            "/usr/local/bin/fpcalc",
            "/opt/local/bin/fpcalc",
        ] {
            let path = PathBuf::from(p);
            if path.is_file() {
                return FpcalcStatus {
                    available: true,
                    path: Some(p.to_string()),
                };
            }
        }
    }

    // 3. Search PATH
    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            for name in bin_names {
                let candidate = dir.join(name);
                if candidate.is_file() {
                    return FpcalcStatus {
                        available: true,
                        path: Some(candidate.to_string_lossy().to_string()),
                    };
                }
            }
        }
    }

    FpcalcStatus {
        available: false,
        path: None,
    }
}

pub fn parse_fpcalc_output(raw: &str) -> Option<FingerprintOutput> {
    #[derive(Deserialize)]
    struct FpJson {
        duration: f64,
        fingerprint: String,
    }
    if let Ok(parsed) = serde_json::from_str::<FpJson>(raw) {
        if parsed.duration > 0.0 && !parsed.fingerprint.is_empty() {
            return Some(FingerprintOutput {
                duration: parsed.duration,
                fingerprint: parsed.fingerprint,
            });
        }
    }

    let mut duration: Option<f64> = None;
    let mut fp: Option<String> = None;
    for line in raw.lines() {
        if let Some(v) = line.strip_prefix("DURATION=") {
            duration = v.trim().parse::<f64>().ok();
        } else if let Some(v) = line.strip_prefix("FINGERPRINT=") {
            fp = Some(v.trim().to_string());
        }
    }
    match (duration, fp) {
        (Some(d), Some(f)) if d > 0.0 && !f.is_empty() => Some(FingerprintOutput {
            duration: d,
            fingerprint: f,
        }),
        _ => None,
    }
}

pub fn parse_acoustid_response(
    raw: &str,
    track_duration: f64,
    query: &ParsedTrackQuery,
) -> Vec<SearchCandidate> {
    let Ok(decoded) = serde_json::from_str::<AcoustIdRespDTO>(raw) else {
        return Vec::new();
    };
    if decoded.status != "ok" {
        return Vec::new();
    }

    let mut results = decoded.results.unwrap_or_default();
    results.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
    });

    let mut out = Vec::new();
    let mut seen = HashSet::new();

    for res in results {
        let fp_score = res.score.clamp(0.0, 1.0);
        for rec in res.recordings.unwrap_or_default() {
            let Some(title) = rec.title else { continue };
            if title.trim().is_empty() {
                continue;
            }
            let artist = rec
                .artists
                .unwrap_or_default()
                .into_iter()
                .map(|a| a.name)
                .collect::<Vec<_>>()
                .join(", ");

            let rgs = rec.releasegroups.unwrap_or_default();
            let pref_rg = rgs
                .iter()
                .find(|rg| {
                    rg.rg_type.as_deref().map_or(false, |t| t.eq_ignore_ascii_case("album"))
                        && rg.secondarytypes.as_ref().map_or(true, |s| s.is_empty())
                })
                .or_else(|| {
                    rgs.iter().find(|rg| {
                        rg.rg_type
                            .as_deref()
                            .map_or(false, |t| t.eq_ignore_ascii_case("album"))
                    })
                })
                .or_else(|| rgs.first());

            let release = pref_rg
                .and_then(|rg| rg.releases.as_ref().and_then(|rs| rs.first()))
                .or_else(|| rec.releases.as_ref().and_then(|rs| rs.first()));

            let album = release
                .and_then(|r| r.title.clone())
                .or_else(|| pref_rg.and_then(|rg| rg.title.clone()))
                .unwrap_or_default();
            let is_comp = pref_rg.map_or(false, |rg| {
                rg.secondarytypes.as_ref().map_or(false, |st| {
                    st.iter().any(|s| s.eq_ignore_ascii_case("compilation"))
                })
            });

            let mut meta = AudioMetadata::default();
            meta.title = title;
            meta.artist = artist.clone();
            meta.album = album.clone();
            meta.album_artist = artist;
            if let Some(y) = release.and_then(|r| r.date.as_ref()).and_then(|d| d.year) {
                if y > 0 {
                    meta.year = y.to_string();
                }
            }
            if let Some(med) = release.and_then(|r| r.mediums.as_ref()).and_then(|ms| ms.first()) {
                if let Some(cnt) = med.track_count {
                    if cnt > 0 {
                        meta.track_total = cnt.to_string();
                    }
                }
                if let Some(pos) = med
                    .tracks
                    .as_ref()
                    .and_then(|ts| ts.first())
                    .and_then(|t| t.position)
                {
                    if pos > 0 {
                        meta.track_number = pos.to_string();
                    }
                }
                if let Some(dpos) = med.position {
                    if dpos > 1 {
                        meta.disc_number = dpos.to_string();
                    }
                }
            }

            let release_id = release.map(|r| r.id.clone());
            let caa = release_id
                .as_ref()
                .map(|id| format!("https://coverartarchive.org/release/{}/front-500", id));
            let cand_id = format!(
                "acoustid-{}-{}",
                rec.id,
                release_id.as_deref().unwrap_or("none")
            );
            if !seen.insert(cand_id.clone()) {
                continue;
            }

            let mut score = fp_score * 0.85;
            if let Some(dur) = rec.duration {
                if track_duration > 10.0 && dur > 10.0 {
                    let diff = (track_duration - dur).abs();
                    if diff <= 3.0 {
                        score += 0.12;
                    } else if diff <= 6.0 {
                        score += 0.08;
                    } else if diff > 25.0 {
                        score -= 0.15;
                    }
                } else {
                    score += 0.05;
                }
            } else {
                score += 0.05;
            }
            if !query.album_hint.is_empty()
                && !album.is_empty()
                && string_similarity(&query.album_hint, &album) >= 0.80
            {
                score += 0.06;
            }
            if is_comp {
                score -= 0.08;
            }

            out.push(SearchCandidate {
                id: cand_id,
                source: "AcoustID".into(),
                metadata: meta,
                artwork_url: caa.clone(),
                thumbnail_url: caa,
                duration: rec.duration,
                score: score.clamp(0.0, 1.0),
                release_id,
                is_compilation: is_comp,
            });
        }
    }

    out.sort_by(|a, b| {
        b.score
            .partial_cmp(&a.score)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    out
}

pub async fn lookup_acoustid_track(
    file_path: &str,
    track_duration: f64,
    query: &ParsedTrackQuery,
    api_key: &str,
    fpcalc_override: Option<&str>,
    bypass_cache: bool,
) -> AcoustIdOutcome {
    let clean_key = api_key.trim();
    if clean_key.is_empty() {
        return AcoustIdOutcome::MissingApiKey;
    }

    let fpcalc_bin = if let Some(ov) = fpcalc_override {
        let p = PathBuf::from(ov);
        if !p.is_file() {
            return AcoustIdOutcome::FpcalcNotFound;
        }
        ov.to_string()
    } else {
        let st = detect_fpcalc();
        match st.path {
            Some(p) if st.available => p,
            _ => return AcoustIdOutcome::FpcalcNotFound,
        }
    };

    let output = tokio::process::Command::new(&fpcalc_bin)
        .args(["-json", file_path])
        .output()
        .await;

    let Ok(out) = output else {
        return AcoustIdOutcome::Failed("Failed to execute fpcalc".into());
    };
    if !out.status.success() {
        return AcoustIdOutcome::Failed("fpcalc exited with an error".into());
    }
    let stdout = String::from_utf8_lossy(&out.stdout);
    let Some(fp) = parse_fpcalc_output(&stdout) else {
        return AcoustIdOutcome::Failed("Failed to parse fpcalc output".into());
    };

    let rounded_dur = (fp.duration.round() as u64).to_string();
    let cache_key = crate::cache::make_key("acoustid", "lookup", &[&rounded_dur, &fp.fingerprint]);
    let body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&cache_key) {
            hit
        } else {
            {
                let mut last = ACOUSTID_LAST_REQ.lock().await;
                let elapsed = last.elapsed();
                let min_gap = Duration::from_millis(350);
                if elapsed < min_gap {
                    tokio::time::sleep(min_gap - elapsed).await;
                }
                *last = Instant::now();
            }

            let url = format!(
                "https://api.acoustid.org/v2/lookup?client={}&duration={}&fingerprint={}&meta=recordings+releasegroups+releases",
                urlencoding::encode(clean_key),
                rounded_dur,
                urlencoding::encode(&fp.fingerprint)
            );
            let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
                return AcoustIdOutcome::Failed("Failed to reach AcoustID API".into());
            };
            if !resp.status().is_success() {
                return AcoustIdOutcome::Failed(format!("AcoustID returned HTTP {}", resp.status().as_u16()));
            }
            let Ok(text) = resp.text().await else {
                return AcoustIdOutcome::Failed("Failed to read AcoustID response".into());
            };
            crate::cache::shared().set(&cache_key, &text);
            text
        }
    } else {
        {
            let mut last = ACOUSTID_LAST_REQ.lock().await;
            let elapsed = last.elapsed();
            let min_gap = Duration::from_millis(350);
            if elapsed < min_gap {
                tokio::time::sleep(min_gap - elapsed).await;
            }
            *last = Instant::now();
        }

        let url = format!(
            "https://api.acoustid.org/v2/lookup?client={}&duration={}&fingerprint={}&meta=recordings+releasegroups+releases",
            urlencoding::encode(clean_key),
            rounded_dur,
            urlencoding::encode(&fp.fingerprint)
        );
        let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
            return AcoustIdOutcome::Failed("Failed to reach AcoustID API".into());
        };
        if !resp.status().is_success() {
            return AcoustIdOutcome::Failed(format!("AcoustID returned HTTP {}", resp.status().as_u16()));
        }
        let Ok(text) = resp.text().await else {
            return AcoustIdOutcome::Failed("Failed to read AcoustID response".into());
        };
        crate::cache::shared().set(&cache_key, &text);
        text
    };

    let eff_dur = if track_duration > 10.0 {
        track_duration
    } else {
        fp.duration
    };
    AcoustIdOutcome::Matched(parse_acoustid_response(&body, eff_dur, query))
}

// ============================================================================
// 3. Release-First Album Lookup (iTunes, Deezer, Discogs, MusicBrainz)
// ============================================================================

pub struct FolderReleaseMatch {
    pub release: AlbumRelease,
    pub matched_results: Vec<TrackLookupResult>,
    pub unmatched_track_ids: HashSet<String>,
    #[allow(dead_code)]
    pub coverage: f64,
}

pub async fn fetch_releases_for_folder(
    artist_hint: &str,
    album_hint: &str,
    track_count: usize,
    options: &AutoTagOptions,
    disc_count: usize,
    per_disc_counts: &HashMap<u32, usize>,
) -> Vec<AlbumRelease> {
    let query_text = [artist_hint.trim(), album_hint.trim()]
        .iter()
        .filter(|s| !s.is_empty())
        .copied()
        .collect::<Vec<_>>()
        .join(" ");
    if query_text.is_empty() {
        return Vec::new();
    }

    let bypass = options.bypass_cache;
    let (it, dz, dg, mb) = tokio::join!(
        async {
            if options.use_itunes {
                fetch_itunes_releases(&query_text, track_count, bypass).await
            } else {
                Vec::new()
            }
        },
        async {
            if options.use_deezer {
                fetch_deezer_releases(&query_text, track_count, bypass).await
            } else {
                Vec::new()
            }
        },
        async {
            if options.use_discogs && !options.discogs_token.trim().is_empty() {
                search_discogs_releases(artist_hint, album_hint, &options.discogs_token, 2, bypass).await
            } else {
                Vec::new()
            }
        },
        async {
            if options.use_musicbrainz_fallback {
                fetch_mb_releases(artist_hint, album_hint, track_count, disc_count, per_disc_counts, bypass).await
            } else {
                Vec::new()
            }
        }
    );

    it.into_iter()
        .chain(dz)
        .chain(dg)
        .chain(mb)
        .filter(|r| !r.tracks.is_empty())
        .collect()
}

pub fn match_folder_to_releases(
    inputs: &[LookupTrackInput],
    releases: &[AlbumRelease],
    folder_album_hint: &str,
    shared_artwork_by_release_id: &HashMap<String, ArtworkPayload>,
) -> Option<FolderReleaseMatch> {
    if inputs.len() < 2 || releases.is_empty() {
        return None;
    }

    let queries: Vec<ParsedTrackQuery> = inputs.iter().map(extract_query).collect();
    let mut local_disc_counts: HashMap<u32, usize> = HashMap::new();
    let mut has_explicit_multi_disc = false;
    for q in &queries {
        if let Ok(d) = q.disc_number_hint.parse::<u32>() {
            if d > 0 {
                *local_disc_counts.entry(d).or_insert(0) += 1;
                if d > 1 {
                    has_explicit_multi_disc = true;
                }
            }
        }
    }
    let local_disc_count = if local_disc_counts.len() > 1 || has_explicit_multi_disc {
        local_disc_counts.len().max(2)
    } else {
        1
    };

    struct Eval {
        release_idx: usize,
        assignments: HashMap<usize, (usize, f64)>,
        coverage: f64,
        overall_score: f64,
    }

    let mut evals: Vec<Eval> = Vec::new();

    for (rel_idx, rel) in releases.iter().enumerate() {
        if rel.tracks.is_empty() {
            continue;
        }
        let mut release_disc_counts: HashMap<u32, usize> = HashMap::new();
        for rt in &rel.tracks {
            *release_disc_counts.entry(rt.disc_number.max(1)).or_insert(0) += 1;
        }
        let release_disc_count = release_disc_counts.len().max(1);
        let is_multi_disc = local_disc_count > 1 || release_disc_count > 1;

        let mut pairs: Vec<(usize, usize, f64)> = Vec::new();
        for (local_idx, inp) in inputs.iter().enumerate() {
            let q = &queries[local_idx];
            let local_num = q.track_number_hint.parse::<u32>().ok();
            let local_disc = q.disc_number_hint.parse::<u32>().ok().filter(|&d| d > 0);
            for (t_idx, r_trk) in rel.tracks.iter().enumerate() {
                let s = pair_match_score(
                    &q.title,
                    local_num,
                    local_disc,
                    is_multi_disc,
                    inp.duration,
                    r_trk,
                    rel.tracks.len() == inputs.len(),
                );
                if s >= 0.58 {
                    pairs.push((local_idx, t_idx, s));
                }
            }
        }

        pairs.sort_by(|a, b| {
            b.2.partial_cmp(&a.2)
                .unwrap_or(std::cmp::Ordering::Equal)
        });

        let mut used_local = HashSet::new();
        let mut used_rel = HashSet::new();
        let mut assignments: HashMap<usize, (usize, f64)> = HashMap::new();
        for (li, ti, sc) in pairs {
            if used_local.insert(li) && used_rel.insert(ti) {
                assignments.insert(li, (ti, sc));
            }
        }

        let matched_count = assignments.len();
        // Require >= 60% of folder tracks matched (matched * 5 >= total * 3)
        if matched_count < 2 || matched_count * 5 < inputs.len() * 3 {
            continue;
        }

        let coverage = matched_count as f64 / inputs.len() as f64;
        let avg_pair: f64 = assignments.values().map(|(_, s)| *s).sum::<f64>() / matched_count as f64;
        let alb_sim = if !folder_album_hint.is_empty() {
            string_similarity(folder_album_hint, &rel.title)
        } else {
            0.75
        };
        let count_diff = (rel.tracks.len() as isize - inputs.len() as isize).unsigned_abs() as f64;
        let count_score = (1.0 - count_diff / inputs.len().max(1) as f64).max(0.0);
        let version_adj = crate::lookup::album_version_adjustment(folder_album_hint, &rel.title);

        let mut overall =
            coverage * 0.42 + avg_pair * 0.31 + alb_sim * 0.12 + count_score * 0.15;
        if rel.tracks.len() == inputs.len() {
            overall += 0.05;
        }
        if local_disc_count > 1 {
            if release_disc_count == local_disc_count {
                overall += 0.08;
                if release_disc_counts == local_disc_counts {
                    overall += 0.06;
                }
            } else if release_disc_count == 1 {
                overall -= 0.12;
            }
        }
        overall += version_adj;
        if rel.artwork_url.is_some() {
            overall += 0.02;
        }
        if !rel.label.is_empty() {
            overall += 0.01;
        }
        if rel.is_compilation {
            overall -= 0.06;
        }

        evals.push(Eval {
            release_idx: rel_idx,
            assignments,
            coverage,
            overall_score: overall,
        });
    }

    evals.sort_by(|a, b| {
        b.overall_score
            .partial_cmp(&a.overall_score)
            .unwrap_or(std::cmp::Ordering::Equal)
    });

    let winner = evals.first()?;
    let win_rel = &releases[winner.release_idx];
    let shared_art = shared_artwork_by_release_id.get(&win_rel.id);

    let mut matched_results = Vec::new();
    let mut unmatched_track_ids = HashSet::new();

    for (local_idx, inp) in inputs.iter().enumerate() {
        let Some(&(t_idx, score)) = winner.assignments.get(&local_idx) else {
            unmatched_track_ids.insert(inp.id.clone());
            continue;
        };
        let primary = make_candidate_from_release(win_rel, &win_rel.tracks[t_idx], score);
        let mut all_candidates = vec![primary.clone()];

        for alt_eval in evals.iter().skip(1).take(5) {
            if let Some(&(alt_t_idx, alt_score)) = alt_eval.assignments.get(&local_idx) {
                let alt_rel = &releases[alt_eval.release_idx];
                all_candidates.push(make_candidate_from_release(
                    alt_rel,
                    &alt_rel.tracks[alt_t_idx],
                    alt_score,
                ));
            }
        }

        let mut enriched = primary.metadata.clone();
        if let Some(art) = shared_art {
            enriched.artwork = Some(art.clone());
        }

        matched_results.push(TrackLookupResult {
            track_id: inp.id.clone(),
            best_candidate: Some(primary),
            all_candidates,
            enriched_metadata: Some(enriched),
            error_message: None,
        });
    }

    Some(FolderReleaseMatch {
        release: win_rel.clone(),
        matched_results,
        unmatched_track_ids,
        coverage: winner.coverage,
    })
}

fn pair_match_score(
    local_title: &str,
    local_track_num: Option<u32>,
    local_disc_num: Option<u32>,
    is_multi_disc: bool,
    local_duration: f64,
    rel_track: &AlbumReleaseTrack,
    track_count_matches: bool,
) -> f64 {
    let title_sim = string_similarity(local_title, &rel_track.title);
    let mut score = title_sim * 0.56;

    let track_num_matches = local_track_num == Some(rel_track.track_number);
    if let Some(n) = local_track_num {
        if n == rel_track.track_number {
            score += 0.24;
        } else {
            score -= 0.08;
        }
    } else {
        score += 0.06;
    }

    let disc_mismatches = if is_multi_disc {
        if let Some(ld) = local_disc_num {
            if ld == rel_track.disc_number.max(1) {
                score += 0.14;
                false
            } else {
                score -= 0.28;
                true
            }
        } else {
            false
        }
    } else {
        false
    };

    let mut duration_tight = false;
    if local_duration > 10.0 {
        if let Some(rd) = rel_track.duration {
            if rd > 10.0 {
                let diff = (local_duration - rd).abs();
                if diff <= 2.5 {
                    score += 0.22;
                    duration_tight = true;
                } else if diff <= 5.0 {
                    score += 0.18;
                    duration_tight = true;
                } else if diff <= 12.0 {
                    score += 0.07;
                } else if diff > 25.0 {
                    score -= 0.25;
                }
            }
        } else {
            score += 0.06;
        }
    } else {
        score += 0.06;
    }

    if !disc_mismatches {
        if track_num_matches && duration_tight {
            score = score.max(0.80);
        } else if track_num_matches && track_count_matches && rel_track.duration.is_none() && title_sim >= 0.35 {
            score = score.max(0.68);
        }
    }

    score.clamp(0.0, 1.0)
}

fn make_candidate_from_release(
    release: &AlbumRelease,
    track: &AlbumReleaseTrack,
    score: f64,
) -> SearchCandidate {
    let disc_set: HashSet<u32> = release.tracks.iter().map(|t| t.disc_number.max(1)).collect();
    let disc_total = disc_set.len().max(1);
    let track_disc = track.disc_number.max(1);
    let per_disc_total = release
        .tracks
        .iter()
        .filter(|t| t.disc_number.max(1) == track_disc)
        .count();

    let mut meta = AudioMetadata::default();
    meta.title = track.title.clone();
    meta.artist = if track.artist.is_empty() {
        release.artist.clone()
    } else {
        track.artist.clone()
    };
    meta.album = release.title.clone();
    meta.album_artist = release.artist.clone();
    meta.year = release.year.clone();
    meta.genre = release.genre.clone();
    meta.label = release.label.clone();
    meta.catalog_number = release.catalog_number.clone();
    meta.track_number = track.track_number.to_string();
    if per_disc_total > 0 {
        meta.track_total = per_disc_total.to_string();
    } else if !release.tracks.is_empty() {
        meta.track_total = release.tracks.len().to_string();
    }
    if disc_total > 1 {
        meta.disc_number = track_disc.to_string();
        meta.disc_total = disc_total.to_string();
    } else if track.disc_number > 1 {
        meta.disc_number = track.disc_number.to_string();
    }
    SearchCandidate {
        id: format!("{}-t{}-{}", release.id, track.disc_number, track.track_number),
        source: release.source.clone(),
        metadata: meta,
        artwork_url: release.artwork_url.clone(),
        thumbnail_url: release.thumbnail_url.clone(),
        duration: track.duration,
        score,
        release_id: Some(release.id.clone()),
        is_compilation: release.is_compilation,
    }
}

async fn fetch_itunes_releases(term: &str, track_count: usize, bypass_cache: bool) -> Vec<AlbumRelease> {
    let search_key = crate::cache::make_key("itunes", "album-search", &[term]);
    let search_body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&search_key) {
            hit
        } else {
            let url = format!(
                "https://itunes.apple.com/search?term={}&media=music&entity=album&limit=6",
                urlencoding::encode(term)
            );
            let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
                return Vec::new();
            };
            let Ok(text) = resp.text().await else {
                return Vec::new();
            };
            crate::cache::shared().set(&search_key, &text);
            text
        }
    } else {
        let url = format!(
            "https://itunes.apple.com/search?term={}&media=music&entity=album&limit=6",
            urlencoding::encode(term)
        );
        let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
            return Vec::new();
        };
        let Ok(text) = resp.text().await else {
            return Vec::new();
        };
        crate::cache::shared().set(&search_key, &text);
        text
    };
    let Ok(decoded) = serde_json::from_str::<ITunesAlbumSearchDTO>(&search_body) else {
        return Vec::new();
    };
    let mut items: Vec<_> = decoded
        .results
        .into_iter()
        .filter(|i| i.collection_id.is_some())
        .collect();
    items.sort_by_key(|i| {
        (i.track_count.unwrap_or(track_count as u32) as isize - track_count as isize).unsigned_abs()
    });

    let mut releases = Vec::new();
    for item in items.into_iter().take(2) {
        let Some(cid) = item.collection_id else { continue };
        let lookup_key = crate::cache::make_key("itunes", "album-lookup", &[&cid.to_string()]);
        let lbody = if !bypass_cache {
            if let Some(hit) = crate::cache::shared().get(&lookup_key) {
                hit
            } else {
                let lurl = format!("https://itunes.apple.com/lookup?id={}&entity=song", cid);
                let Ok(lresp) = PROVIDER_CLIENT.get(&lurl).send().await else {
                    continue;
                };
                let Ok(text) = lresp.text().await else {
                    continue;
                };
                crate::cache::shared().set(&lookup_key, &text);
                text
            }
        } else {
            let lurl = format!("https://itunes.apple.com/lookup?id={}&entity=song", cid);
            let Ok(lresp) = PROVIDER_CLIENT.get(&lurl).send().await else {
                continue;
            };
            let Ok(text) = lresp.text().await else {
                continue;
            };
            crate::cache::shared().set(&lookup_key, &text);
            text
        };
        let Ok(ldec) = serde_json::from_str::<ITunesLookupDTO>(&lbody) else {
            continue;
        };
        let tracks: Vec<AlbumReleaseTrack> = ldec
            .results
            .into_iter()
            .filter(|r| r.wrapper_type.as_deref() == Some("track"))
            .filter_map(|s| {
                let title = s.track_name?;
                if title.is_empty() {
                    return None;
                }
                Some(AlbumReleaseTrack {
                    track_number: s.track_number.unwrap_or(1),
                    disc_number: s.disc_number.unwrap_or(1),
                    title,
                    artist: s
                        .artist_name
                        .unwrap_or_else(|| item.artist_name.clone().unwrap_or_default()),
                    duration: s.track_time_millis.map(|ms| ms as f64 / 1000.0),
                })
            })
            .collect();
        if tracks.is_empty() {
            continue;
        }
        let hd = item
            .artwork_url_100
            .as_ref()
            .map(|u| u.replace("100x100bb", "1000x1000bb"));
        let thumb = item
            .artwork_url_100
            .as_ref()
            .map(|u| u.replace("100x100bb", "300x300bb"));
        let title = item.collection_name.unwrap_or_default();
        let artist = item.artist_name.unwrap_or_default();
        let is_comp =
            title.to_lowercase().contains("various") || artist.to_lowercase().contains("various");
        releases.push(AlbumRelease {
            id: format!("itunes-alb-{}", cid),
            source: "iTunes".into(),
            title,
            artist,
            year: item.release_date.map(|d| extract_year(&d)).unwrap_or_default(),
            genre: item.primary_genre_name.unwrap_or_default(),
            label: String::new(),
            catalog_number: String::new(),
            artwork_url: hd,
            thumbnail_url: thumb,
            tracks,
            is_compilation: is_comp,
        });
    }
    releases
}

async fn fetch_deezer_releases(term: &str, track_count: usize, bypass_cache: bool) -> Vec<AlbumRelease> {
    let search_key = crate::cache::make_key("deezer", "album-search", &[term]);
    let search_body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&search_key) {
            hit
        } else {
            let url = format!(
                "https://api.deezer.com/search/album?q={}&limit=6",
                urlencoding::encode(term)
            );
            let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
                return Vec::new();
            };
            let Ok(text) = resp.text().await else {
                return Vec::new();
            };
            crate::cache::shared().set(&search_key, &text);
            text
        }
    } else {
        let url = format!(
            "https://api.deezer.com/search/album?q={}&limit=6",
            urlencoding::encode(term)
        );
        let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
            return Vec::new();
        };
        let Ok(text) = resp.text().await else {
            return Vec::new();
        };
        crate::cache::shared().set(&search_key, &text);
        text
    };
    let Ok(decoded) = serde_json::from_str::<DeezerAlbumListDTO>(&search_body) else {
        return Vec::new();
    };
    let mut items = decoded.data;
    items.sort_by_key(|i| {
        (i.nb_tracks.unwrap_or(track_count as u32) as isize - track_count as isize).unsigned_abs()
    });

    let mut releases = Vec::new();
    for item in items.into_iter().take(2) {
        let detail_key = crate::cache::make_key("deezer", "album-detail", &[&item.id.to_string()]);
        let dbody = if !bypass_cache {
            if let Some(hit) = crate::cache::shared().get(&detail_key) {
                hit
            } else {
                let durl = format!("https://api.deezer.com/album/{}", item.id);
                let Ok(dresp) = PROVIDER_CLIENT.get(&durl).send().await else {
                    continue;
                };
                let Ok(text) = dresp.text().await else {
                    continue;
                };
                crate::cache::shared().set(&detail_key, &text);
                text
            }
        } else {
            let durl = format!("https://api.deezer.com/album/{}", item.id);
            let Ok(dresp) = PROVIDER_CLIENT.get(&durl).send().await else {
                continue;
            };
            let Ok(text) = dresp.text().await else {
                continue;
            };
            crate::cache::shared().set(&detail_key, &text);
            text
        };
        let Ok(detail) = serde_json::from_str::<DeezerFullAlbumDTO>(&dbody) else {
            continue;
        };
        let rel_artist = detail.artist.map(|a| a.name).unwrap_or_default();
        let tracks: Vec<AlbumReleaseTrack> = detail
            .tracks
            .map(|w| w.data)
            .unwrap_or_default()
            .into_iter()
            .enumerate()
            .map(|(i, t)| AlbumReleaseTrack {
                track_number: t.track_position.unwrap_or((i + 1) as u32),
                disc_number: t.disk_number.unwrap_or(1),
                title: t.title,
                artist: t
                    .artist
                    .map(|a| a.name)
                    .unwrap_or_else(|| rel_artist.clone()),
                duration: t.duration.map(|d| d as f64),
            })
            .collect();
        if tracks.is_empty() {
            continue;
        }
        let hd = detail
            .cover_xl
            .or(detail.cover_big.clone())
            .or(detail.cover_medium.clone());
        let thumb = detail.cover_medium.or(detail.cover_big);
        let is_comp = detail.title.to_lowercase().contains("various")
            || rel_artist.to_lowercase().contains("various");
        releases.push(AlbumRelease {
            id: format!("deezer-alb-{}", detail.id),
            source: "Deezer".into(),
            title: detail.title,
            artist: rel_artist,
            year: detail
                .release_date
                .map(|d| extract_year(&d))
                .unwrap_or_default(),
            genre: detail
                .genres
                .and_then(|w| w.data.into_iter().next())
                .map(|g| g.name)
                .unwrap_or_default(),
            label: detail.label.unwrap_or_default(),
            catalog_number: String::new(),
            artwork_url: hd,
            thumbnail_url: thumb,
            tracks,
            is_compilation: is_comp,
        });
    }
    releases
}

async fn fetch_mb_releases(
    artist: &str,
    album: &str,
    track_count: usize,
    disc_count: usize,
    per_disc_counts: &HashMap<u32, usize>,
    bypass_cache: bool,
) -> Vec<AlbumRelease> {
    if album.is_empty() {
        return Vec::new();
    }

    let mut parts = vec![format!("release:\"{}\"", album.replace('"', ""))];
    if !artist.is_empty() {
        parts.push(format!("artist:\"{}\"", artist.replace('"', "")));
    }
    if track_count > 0 && disc_count <= 1 {
        parts.push(format!("tracks:{}", track_count));
    }
    let lucene = parts.join(" AND ");
    let search_key = crate::cache::make_key("musicbrainz", "release-search", &[&lucene]);

    let search_body = if !bypass_cache {
        if let Some(hit) = crate::cache::shared().get(&search_key) {
            hit
        } else {
            {
                let mut last = MB_REL_LAST_REQ.lock().await;
                let elapsed = last.elapsed();
                let min_gap = Duration::from_millis(1050);
                if elapsed < min_gap {
                    tokio::time::sleep(min_gap - elapsed).await;
                }
                *last = Instant::now();
            }
            let url = format!(
                "https://musicbrainz.org/ws/2/release/?query={}&fmt=json&limit=6",
                urlencoding::encode(&lucene)
            );
            let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
                return Vec::new();
            };
            let Ok(text) = resp.text().await else {
                return Vec::new();
            };
            crate::cache::shared().set(&search_key, &text);
            text
        }
    } else {
        {
            let mut last = MB_REL_LAST_REQ.lock().await;
            let elapsed = last.elapsed();
            let min_gap = Duration::from_millis(1050);
            if elapsed < min_gap {
                tokio::time::sleep(min_gap - elapsed).await;
            }
            *last = Instant::now();
        }
        let url = format!(
            "https://musicbrainz.org/ws/2/release/?query={}&fmt=json&limit=6",
            urlencoding::encode(&lucene)
        );
        let Ok(resp) = PROVIDER_CLIENT.get(&url).send().await else {
            return Vec::new();
        };
        let Ok(text) = resp.text().await else {
            return Vec::new();
        };
        crate::cache::shared().set(&search_key, &text);
        text
    };

    let Ok(mut sdec) = serde_json::from_str::<MBReleaseSearchDTO>(&search_body) else {
        return Vec::new();
    };
    if sdec.releases.is_empty() {
        return Vec::new();
    }

    sdec.releases.sort_by_key(|item| {
        let mut s: i32 = 0;
        if item.status.as_deref() == Some("Official") {
            s += 20;
        }
        let m_count = item.media.as_ref().map(|m| m.len()).unwrap_or(1);
        if disc_count > 1 {
            if m_count == disc_count {
                s += 30;
            } else {
                s -= (m_count as i32 - disc_count as i32).abs() * 12;
            }
            if let Some(media) = &item.media {
                if !per_disc_counts.is_empty() {
                    let mut exact_discs = 0i32;
                    for (idx, m) in media.iter().enumerate() {
                        let pos = m.position.unwrap_or((idx + 1) as u32);
                        if let Some(tc) = m.track_count {
                            if per_disc_counts.get(&pos).copied() == Some(tc as usize) {
                                exact_discs += 1;
                            }
                        }
                    }
                    s += exact_discs * 10;
                }
            }
        }
        if let Some(total) = item.track_count {
            if track_count > 0 {
                s -= (total as i32 - track_count as i32).abs() * 2;
            }
        }
        -s
    });

    let max_details = if disc_count > 1 { 2 } else { 1 };
    let mut results = Vec::new();
    for top in sdec.releases.into_iter().take(max_details) {
        let detail_key = crate::cache::make_key("musicbrainz", "release-detail", &[&top.id]);
        let dbody = if !bypass_cache {
            if let Some(hit) = crate::cache::shared().get(&detail_key) {
                hit
            } else {
                {
                    let mut last = MB_REL_LAST_REQ.lock().await;
                    let elapsed = last.elapsed();
                    let min_gap = Duration::from_millis(1050);
                    if elapsed < min_gap {
                        tokio::time::sleep(min_gap - elapsed).await;
                    }
                    *last = Instant::now();
                }
                let durl = format!(
                    "https://musicbrainz.org/ws/2/release/{}?inc=recordings+artist-credits+labels&fmt=json",
                    top.id
                );
                let Ok(dresp) = PROVIDER_CLIENT.get(&durl).send().await else {
                    continue;
                };
                let Ok(text) = dresp.text().await else {
                    continue;
                };
                crate::cache::shared().set(&detail_key, &text);
                text
            }
        } else {
            {
                let mut last = MB_REL_LAST_REQ.lock().await;
                let elapsed = last.elapsed();
                let min_gap = Duration::from_millis(1050);
                if elapsed < min_gap {
                    tokio::time::sleep(min_gap - elapsed).await;
                }
                *last = Instant::now();
            }
            let durl = format!(
                "https://musicbrainz.org/ws/2/release/{}?inc=recordings+artist-credits+labels&fmt=json",
                top.id
            );
            let Ok(dresp) = PROVIDER_CLIENT.get(&durl).send().await else {
                continue;
            };
            let Ok(text) = dresp.text().await else {
                continue;
            };
            crate::cache::shared().set(&detail_key, &text);
            text
        };
        let Ok(detail) = serde_json::from_str::<MBReleaseDetailDTO>(&dbody) else {
            continue;
        };

        let rel_artist = detail
            .artist_credit
            .unwrap_or_default()
            .into_iter()
            .map(|c| {
                let n = c
                    .name
                    .or_else(|| c.artist.map(|a| a.name))
                    .unwrap_or_default();
                format!("{}{}", n, c.joinphrase.unwrap_or_default())
            })
            .collect::<String>();

        let first_label = detail.label_info.as_ref().and_then(|ls| ls.first());
        let label = first_label
            .and_then(|li| li.label.as_ref())
            .map(|l| l.name.clone())
            .unwrap_or_default();
        let catalog_number = first_label
            .and_then(|li| li.catalog_number.clone())
            .unwrap_or_default();
        let year = detail
            .date
            .as_deref()
            .map(extract_year)
            .unwrap_or_default();
        let caa = Some(format!(
            "https://coverartarchive.org/release/{}/front-500",
            detail.id
        ));

        let mut tracks = Vec::new();
        for med in detail.media.unwrap_or_default() {
            let dnum = med.position.unwrap_or(1);
            for (i, t) in med.tracks.unwrap_or_default().into_iter().enumerate() {
                let t_title = t
                    .title
                    .or_else(|| t.recording.as_ref().and_then(|r| r.title.clone()))
                    .unwrap_or_default();
                if t_title.is_empty() {
                    continue;
                }
                let t_artist = t
                    .artist_credit
                    .map(|cs| {
                        cs.into_iter()
                            .map(|c| {
                                let n = c
                                    .name
                                    .or_else(|| c.artist.map(|a| a.name))
                                    .unwrap_or_default();
                                format!("{}{}", n, c.joinphrase.unwrap_or_default())
                            })
                            .collect::<String>()
                    })
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| rel_artist.clone());
                let dur = t
                    .length
                    .or_else(|| t.recording.and_then(|r| r.length))
                    .map(|ms| ms as f64 / 1000.0);
                tracks.push(AlbumReleaseTrack {
                    track_number: t.position.unwrap_or((i + 1) as u32),
                    disc_number: dnum,
                    title: t_title,
                    artist: t_artist,
                    duration: dur,
                });
            }
        }

        if !tracks.is_empty() {
            results.push(AlbumRelease {
                id: format!("mb-rel-{}", detail.id),
                source: "MusicBrainz".into(),
                title: detail.title,
                artist: rel_artist.clone(),
                year,
                genre: String::new(),
                label,
                catalog_number,
                artwork_url: caa.clone(),
                thumbnail_url: caa,
                tracks,
                is_compilation: rel_artist.to_lowercase().contains("various"),
            });
        }
    }
    results
}

// ============================================================================
// DTOs
// ============================================================================

#[derive(Deserialize)]
struct DiscogsReleaseDTO {
    id: i64,
    title: String,
    artists: Option<Vec<DiscogsArtistDTO>>,
    artists_sort: Option<String>,
    year: Option<u32>,
    released: Option<String>,
    labels: Option<Vec<DiscogsLabelDTO>>,
    genres: Option<Vec<String>>,
    styles: Option<Vec<String>>,
    formats: Option<Vec<DiscogsFormatDTO>>,
    images: Option<Vec<DiscogsImageDTO>>,
    tracklist: Option<Vec<DiscogsTrackDTO>>,
}

#[derive(Deserialize)]
struct DiscogsArtistDTO {
    name: String,
}

#[derive(Deserialize)]
struct DiscogsLabelDTO {
    name: String,
    catno: Option<String>,
}

#[derive(Deserialize)]
struct DiscogsFormatDTO {
    descriptions: Option<Vec<String>>,
}

#[derive(Deserialize)]
struct DiscogsImageDTO {
    #[serde(rename = "type")]
    img_type: Option<String>,
    uri: Option<String>,
    uri150: Option<String>,
}

#[derive(Deserialize)]
struct DiscogsTrackDTO {
    position: Option<String>,
    type_: Option<String>,
    title: String,
    duration: Option<String>,
    artists: Option<Vec<DiscogsArtistDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdRespDTO {
    status: String,
    results: Option<Vec<AcoustIdResultDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdResultDTO {
    score: f64,
    recordings: Option<Vec<AcoustIdRecordingDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdRecordingDTO {
    id: String,
    title: Option<String>,
    duration: Option<f64>,
    artists: Option<Vec<AcoustIdArtistDTO>>,
    releasegroups: Option<Vec<AcoustIdReleaseGroupDTO>>,
    releases: Option<Vec<AcoustIdReleaseDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdArtistDTO {
    name: String,
}

#[derive(Deserialize)]
struct AcoustIdReleaseGroupDTO {
    title: Option<String>,
    #[serde(rename = "type")]
    rg_type: Option<String>,
    secondarytypes: Option<Vec<String>>,
    releases: Option<Vec<AcoustIdReleaseDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdReleaseDTO {
    id: String,
    title: Option<String>,
    date: Option<AcoustIdDateDTO>,
    mediums: Option<Vec<AcoustIdMediumDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdDateDTO {
    year: Option<u32>,
}

#[derive(Deserialize)]
struct AcoustIdMediumDTO {
    position: Option<u32>,
    track_count: Option<u32>,
    tracks: Option<Vec<AcoustIdTrackDTO>>,
}

#[derive(Deserialize)]
struct AcoustIdTrackDTO {
    position: Option<u32>,
}

#[derive(Deserialize)]
struct ITunesAlbumSearchDTO {
    results: Vec<ITunesAlbumItemDTO>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ITunesAlbumItemDTO {
    collection_id: Option<i64>,
    collection_name: Option<String>,
    artist_name: Option<String>,
    primary_genre_name: Option<String>,
    release_date: Option<String>,
    track_count: Option<u32>,
    artwork_url_100: Option<String>,
}

#[derive(Deserialize)]
struct ITunesLookupDTO {
    results: Vec<ITunesLookupItemDTO>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ITunesLookupItemDTO {
    wrapper_type: Option<String>,
    track_name: Option<String>,
    artist_name: Option<String>,
    track_number: Option<u32>,
    disc_number: Option<u32>,
    track_time_millis: Option<u64>,
}

#[derive(Deserialize)]
struct DeezerAlbumListDTO {
    data: Vec<DeezerAlbumSummaryDTO>,
}

#[derive(Deserialize)]
struct DeezerAlbumSummaryDTO {
    id: i64,
    nb_tracks: Option<u32>,
}

#[derive(Deserialize)]
struct DeezerFullAlbumDTO {
    id: i64,
    title: String,
    label: Option<String>,
    release_date: Option<String>,
    cover_medium: Option<String>,
    cover_big: Option<String>,
    cover_xl: Option<String>,
    artist: Option<DiscogsArtistDTO>,
    genres: Option<DeezerGenresDTO>,
    tracks: Option<DeezerTracksDTO>,
}

#[derive(Deserialize)]
struct DeezerGenresDTO {
    data: Vec<DiscogsArtistDTO>,
}

#[derive(Deserialize)]
struct DeezerTracksDTO {
    data: Vec<DeezerAlbumTrackDTO>,
}

#[derive(Deserialize)]
struct DeezerAlbumTrackDTO {
    title: String,
    duration: Option<u64>,
    track_position: Option<u32>,
    disk_number: Option<u32>,
    artist: Option<DiscogsArtistDTO>,
}

#[derive(Deserialize)]
struct MBReleaseSearchDTO {
    releases: Vec<MBReleaseSummaryDTO>,
}

#[derive(Deserialize)]
struct MBReleaseSummaryMediumDTO {
    position: Option<u32>,
    #[serde(rename = "track-count")]
    track_count: Option<u32>,
}

#[derive(Deserialize)]
struct MBReleaseSummaryDTO {
    id: String,
    status: Option<String>,
    #[serde(rename = "track-count")]
    track_count: Option<u32>,
    media: Option<Vec<MBReleaseSummaryMediumDTO>>,
}

#[derive(Deserialize)]
struct MBReleaseDetailDTO {
    id: String,
    title: String,
    date: Option<String>,
    #[serde(rename = "artist-credit")]
    artist_credit: Option<Vec<MBArtistCreditDTO>>,
    #[serde(rename = "label-info")]
    label_info: Option<Vec<MBLabelInfoDTO>>,
    media: Option<Vec<MBMediaDetailDTO>>,
}

#[derive(Deserialize)]
struct MBArtistCreditDTO {
    name: Option<String>,
    joinphrase: Option<String>,
    artist: Option<DiscogsArtistDTO>,
}

#[derive(Deserialize)]
struct MBLabelInfoDTO {
    #[serde(rename = "catalog-number")]
    catalog_number: Option<String>,
    label: Option<DiscogsArtistDTO>,
}

#[derive(Deserialize)]
struct MBMediaDetailDTO {
    position: Option<u32>,
    tracks: Option<Vec<MBTrackDetailDTO>>,
}

#[derive(Deserialize)]
struct MBTrackDetailDTO {
    position: Option<u32>,
    title: Option<String>,
    length: Option<u64>,
    recording: Option<MBRecordingRefDTO>,
    #[serde(rename = "artist-credit")]
    artist_credit: Option<Vec<MBArtistCreditDTO>>,
}

#[derive(Deserialize)]
struct MBRecordingRefDTO {
    title: Option<String>,
    length: Option<u64>,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lookup::{clean_for_fallback_search, fallback_queries};

    fn make_art(tag: &str) -> ArtworkPayload {
        ArtworkPayload {
            data_url: format!("data:image/jpeg;base64,{}", tag),
            mime_type: "image/jpeg".into(),
            width: 1000,
            height: 1000,
            byte_size: 4096,
            content_hash: format!("hash-{}", tag),
        }
    }

    fn make_tagless_input(id: &str, path: &str, file_base_name: &str, duration: f64) -> LookupTrackInput {
        LookupTrackInput {
            id: id.into(),
            path: path.into(),
            file_base_name: file_base_name.into(),
            duration,
            current: AudioMetadata::default(),
            custom_query: None,
        }
    }

    #[test]
    fn tagless_file_parsing_and_fallback_query_stages() {
        let inp_a = make_tagless_input(
            "a",
            r"C:\Audio\Bicep - Isles (2021) [FLAC] WEB\01 - Atlas (Original Mix).flac",
            "01 - Atlas (Original Mix)",
            352.0,
        );
        let q_a = extract_query(&inp_a);
        assert_eq!(q_a.track_number_hint, "1");
        assert_eq!(q_a.artist, "Bicep");
        assert_eq!(q_a.title, "Atlas (Original Mix)");
        assert_eq!(q_a.album_hint, "Isles");

        let stages = fallback_queries(&q_a);
        assert_eq!(stages.len(), 4);
        assert_eq!(stages[0].search_query_with_album(), "Bicep Atlas (Original Mix) Isles");
        assert_eq!(stages[1].title, "Atlas");
        assert_eq!(stages[1].search_query_with_album(), "Bicep Atlas Isles");
        assert_eq!(stages[2].search_query(), "Bicep Atlas");
        assert!(stages[2].album_hint.is_empty());
        assert!(stages[3].artist.is_empty());
        assert_eq!(stages[3].search_query(), "Atlas");

        let inp_b = make_tagless_input(
            "b",
            "/library/Burial/Untrue (2007) Vinyl/01. Archangel (Remastered 2020) feat. Guest [FLAC].flac",
            "01. Archangel (Remastered 2020) feat. Guest [FLAC]",
            238.0,
        );
        let q_b = extract_query(&inp_b);
        assert_eq!(q_b.track_number_hint, "1");
        assert_eq!(q_b.artist, "Burial");
        assert_eq!(q_b.album_hint, "Untrue");
        assert_eq!(clean_for_fallback_search(&q_b.title), "Archangel");

        let inp_c = make_tagless_input(
            "c",
            r"C:\Users\Downloads\03_-_Four_Tet_-_Two_Thousand_and_Seventeen_320kbps.mp3",
            "03_-_Four_Tet_-_Two_Thousand_and_Seventeen_320kbps",
            252.0,
        );
        let q_c = extract_query(&inp_c);
        assert_eq!(q_c.track_number_hint, "3");
        assert_eq!(q_c.artist, "Four Tet");
        assert_eq!(q_c.title, "Two Thousand and Seventeen");
        assert!(q_c.album_hint.is_empty());

        // Case D: Downloader-sanitized filename (005. R_I - The Wave.flac -> R&I - The Wave)
        let inp_d = make_tagless_input(
            "d",
            r"C:\Users\Downloads\005. R_I - The Wave.flac",
            "005. R_I - The Wave",
            215.0,
        );
        let q_d = extract_query(&inp_d);
        assert_eq!(q_d.track_number_hint, "5");
        assert_eq!(q_d.artist, "R_I");
        assert_eq!(q_d.title, "The Wave");

        let stages_d = fallback_queries(&q_d);
        let terms_d: Vec<String> = stages_d.iter().map(|s| s.search_query()).collect();
        assert!(terms_d.contains(&"R&I The Wave".to_string()), "terms: {:?}", terms_d);
        assert!(terms_d.contains(&"R I The Wave".to_string()), "terms: {:?}", terms_d);
        assert_eq!(stages_d.last().unwrap().artist, "");
        assert_eq!(stages_d.last().unwrap().title, "The Wave");

        let mut meta_d = AudioMetadata::default();
        meta_d.title = "The Wave".into();
        meta_d.artist = "R&I".into();
        meta_d.album = "The Wave".into();
        let cand_d = SearchCandidate {
            id: "cand-ri".into(),
            source: "iTunes".into(),
            metadata: meta_d,
            artwork_url: Some("https://example.com/wave.jpg".into()),
            thumbnail_url: None,
            duration: Some(216.0),
            score: 0.0,
            release_id: None,
            is_compilation: false,
        };
        let score_d = score_candidate(&cand_d, &q_d, 215.0);
        assert!(score_d > 0.85, "expected >0.85, got {}", score_d);

        let (tn1, a1, t1) = crate::lookup::parse_filename_with_track("1_AC_DC - Back In Black");
        assert_eq!(tn1, "1");
        assert_eq!(a1, "AC_DC");
        assert_eq!(t1, "Back In Black");
        assert!((string_similarity("AC_DC", "AC/DC") - 1.0).abs() < 0.001);
    }

    #[test]
    fn release_first_six_track_album_mapping_with_messy_filenames() {
        let folder = r"C:\Library\Boards of Canada - Geogaddi (2002) [FLAC]";
        let inputs = vec![
            make_tagless_input("1", &format!(r"{}\01 - Ready Lets Go.flac", folder), "01 - Ready Lets Go", 59.0),
            make_tagless_input("2", &format!(r"{}\02 - Music Is Math.flac", folder), "02 - Music Is Math", 321.0),
            make_tagless_input("3", &format!(r"{}\03 - Beware the Friendly Stranger.flac", folder), "03 - Beware the Friendly Stranger", 37.0),
            make_tagless_input("4", &format!(r"{}\04 - Gyroscope.flac", folder), "04 - Gyroscope", 214.0),
            make_tagless_input("5", &format!(r"{}\05_unknown_vinyl_rip_sideB.flac", folder), "05_unknown_vinyl_rip_sideB", 229.0),
            make_tagless_input("6", &format!(r"{}\06_rip_track_06_final.flac", folder), "06_rip_track_06_final", 277.0),
        ];

        let warp_tracks = vec![
            AlbumReleaseTrack { track_number: 1, disc_number: 1, title: "Ready Lets Go".into(), artist: String::new(), duration: Some(59.0) },
            AlbumReleaseTrack { track_number: 2, disc_number: 1, title: "Music Is Math".into(), artist: String::new(), duration: Some(321.0) },
            AlbumReleaseTrack { track_number: 3, disc_number: 1, title: "Beware the Friendly Stranger".into(), artist: String::new(), duration: Some(37.0) },
            AlbumReleaseTrack { track_number: 4, disc_number: 1, title: "Gyroscope".into(), artist: String::new(), duration: Some(214.0) },
            AlbumReleaseTrack { track_number: 5, disc_number: 1, title: "Sunshine Recorder".into(), artist: String::new(), duration: Some(231.0) },
            AlbumReleaseTrack { track_number: 6, disc_number: 1, title: "Julie and Candy".into(), artist: String::new(), duration: Some(275.0) },
        ];

        let warp_rel = AlbumRelease {
            id: "discogs-12345".into(),
            source: "Discogs".into(),
            title: "Geogaddi".into(),
            artist: "Boards of Canada".into(),
            year: "2002".into(),
            genre: "Electronic, IDM".into(),
            label: "Warp Records".into(),
            catalog_number: "WARP LP 101".into(),
            artwork_url: Some("https://example.com/geogaddi.jpg".into()),
            thumbnail_url: Some("https://example.com/geogaddi-thumb.jpg".into()),
            tracks: warp_tracks.clone(),
            is_compilation: false,
        };

        let alt_rel = AlbumRelease {
            id: "itunes-alb-999".into(),
            source: "iTunes".into(),
            title: "Geogaddi (Japan Edition)".into(),
            artist: "Boards of Canada".into(),
            year: "2002".into(),
            genre: "Electronic".into(),
            label: String::new(),
            catalog_number: String::new(),
            artwork_url: Some("https://example.com/geogaddi-jp.jpg".into()),
            thumbnail_url: None,
            tracks: warp_tracks,
            is_compilation: false,
        };

        let shared_cover = make_art("geogaddi");
        let mut art_map = HashMap::new();
        art_map.insert(warp_rel.id.clone(), shared_cover.clone());

        let m = match_folder_to_releases(&inputs, &[warp_rel.clone(), alt_rel.clone()], "Geogaddi", &art_map)
            .expect("should match 6/6 tracks to Geogaddi release");

        assert_eq!(m.release.id, warp_rel.id);
        assert_eq!(m.matched_results.len(), 6);
        assert!(m.unmatched_track_ids.is_empty());

        let expected_titles = [
            "Ready Lets Go",
            "Music Is Math",
            "Beware the Friendly Stranger",
            "Gyroscope",
            "Sunshine Recorder",
            "Julie and Candy",
        ];
        for (i, res) in m.matched_results.iter().enumerate() {
            let meta = res.enriched_metadata.as_ref().unwrap();
            assert_eq!(meta.title, expected_titles[i]);
            assert_eq!(meta.album, "Geogaddi");
            assert_eq!(meta.label, "Warp Records");
            assert_eq!(meta.catalog_number, "WARP LP 101");
            assert_eq!(meta.artwork.as_ref(), Some(&shared_cover));
            assert_eq!(res.all_candidates.len(), 2);
            assert_eq!(res.all_candidates[0].release_id.as_deref(), Some("discogs-12345"));
            assert_eq!(res.all_candidates[1].release_id.as_deref(), Some("itunes-alb-999"));
        }
    }

    #[test]
    fn discogs_release_parsing_and_rate_limit_evaluation() {
        let sample = r#"{
          "id": 456789,
          "title": "Selected Ambient Works 85-92",
          "artists_sort": "Aphex Twin (2)",
          "year": 1992,
          "labels": [{ "name": "Apollo (4)", "catno": "AMB 3922" }],
          "genres": ["Electronic"],
          "styles": ["Ambient", "IDM"],
          "formats": [{ "descriptions": ["LP", "Album"] }],
          "images": [
            { "type": "secondary", "uri": "https://img.discogs.com/back.jpg" },
            { "type": "primary", "uri": "https://img.discogs.com/front.jpg", "uri150": "https://img.discogs.com/front-150.jpg" }
          ],
          "tracklist": [
            { "position": "", "type_": "heading", "title": "Side A" },
            { "position": "A1", "type_": "track", "title": "Xtal", "duration": "4:54" },
            { "position": "A2", "type_": "track", "title": "Tha", "duration": "9:06" },
            { "position": "B1", "type_": "track", "title": "Pulsewidth", "duration": "3:46" }
          ]
        }"#;

        let rel = parse_discogs_release_detail(sample).expect("should parse Discogs release");
        assert_eq!(rel.id, "discogs-456789");
        assert_eq!(rel.artist, "Aphex Twin");
        assert_eq!(rel.year, "1992");
        assert_eq!(rel.label, "Apollo");
        assert_eq!(rel.catalog_number, "AMB 3922");
        assert_eq!(rel.genre, "Electronic, Ambient");
        assert_eq!(rel.artwork_url.as_deref(), Some("https://img.discogs.com/front.jpg"));
        assert_eq!(rel.tracks.len(), 3);
        assert_eq!(rel.tracks[0].title, "Xtal");
        assert_eq!(rel.tracks[0].duration, Some(294.0));

        let d429 = evaluate_discogs_rate_limit(429, Some(0), Some(8.0));
        assert!(d429.should_retry);
        assert_eq!(d429.suggested_delay_secs, 8.0);

        let low = evaluate_discogs_rate_limit(200, Some(1), None);
        assert!(!low.should_retry);
        assert!(low.suggested_delay_secs >= 5.0);
    }

    #[tokio::test]
    async fn acoustid_parsing_and_safe_fallback_when_fpcalc_missing() {
        let fp = parse_fpcalc_output(r#"{"duration": 248.4, "fingerprint": "AQAA_TEST"}"#)
            .expect("should parse fpcalc json");
        assert!((fp.duration - 248.4).abs() < 0.01);
        assert_eq!(fp.fingerprint, "AQAA_TEST");

        let json = r#"{
          "status": "ok",
          "results": [{
            "score": 0.97,
            "recordings": [{
              "id": "rec-123",
              "title": "Windowlicker",
              "duration": 367.0,
              "artists": [{ "name": "Aphex Twin" }],
              "releasegroups": [
                {
                  "title": "Warp 10+3 Compilation",
                  "type": "Album",
                  "secondarytypes": ["Compilation"],
                  "releases": [{ "id": "rel-comp", "title": "Warp 10+3 Compilation" }]
                },
                {
                  "title": "Windowlicker",
                  "type": "Album",
                  "secondarytypes": [],
                  "releases": [{
                    "id": "rel-main-uuid",
                    "title": "Windowlicker",
                    "date": { "year": 1999 },
                    "mediums": [{ "position": 1, "track_count": 3, "tracks": [{ "position": 1 }] }]
                  }]
                }
              ]
            }]
          }]
        }"#;

        let q = ParsedTrackQuery {
            artist: String::new(),
            title: "unknown".into(),
            album_hint: String::new(),
            folder_album_hint: String::new(),
            track_number_hint: String::new(),
            disc_number_hint: String::new(),
        };
        let hits = parse_acoustid_response(json, 367.0, &q);
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].source, "AcoustID");
        assert_eq!(hits[0].metadata.title, "Windowlicker");
        assert_eq!(hits[0].metadata.album, "Windowlicker");
        assert_eq!(hits[0].metadata.year, "1999");
        assert_eq!(hits[0].metadata.track_number, "1");
        assert_eq!(hits[0].metadata.track_total, "3");
        assert_eq!(
            hits[0].artwork_url.as_deref(),
            Some("https://coverartarchive.org/release/rel-main-uuid/front-500")
        );

        let outcome = lookup_acoustid_track(
            "/tmp/nonexistent.flac",
            240.0,
            &q,
            "test-key",
            Some("/tmp/definitely-missing-fpcalc-binary"),
            false,
        )
        .await;
        assert!(matches!(outcome, AcoustIdOutcome::FpcalcNotFound));
    }

    #[test]
    fn release_first_prefers_exact_live_volume_and_track_count() {
        let titles = ["Seek Up", "Crush", "Two Step", "Ants Marching"];
        let durs = [482.0, 415.0, 510.0, 390.0];
        let inputs: Vec<LookupTrackInput> = titles
            .iter()
            .enumerate()
            .map(|(i, t)| LookupTrackInput {
                id: format!("t-{}", i + 1),
                path: format!(
                    r"C:\Music\Dave Matthews Band - Live Trax, Vol. 75 (2025)\0{} - {}.flac",
                    i + 1,
                    t
                ),
                file_base_name: format!("0{} - {}", i + 1, t),
                duration: durs[i],
                current: AudioMetadata {
                    title: (*t).to_string(),
                    artist: "Dave Matthews Band".to_string(),
                    album: "Live Trax, Vol. 75".to_string(),
                    ..Default::default()
                },
                custom_query: None,
            })
            .collect();

        let rel75 = AlbumRelease {
            id: "rel-v75".into(),
            source: "iTunes".into(),
            title: "Live Trax, Vol. 75".into(),
            artist: "Dave Matthews Band".into(),
            year: "2025".into(),
            genre: "Rock".into(),
            label: String::new(),
            catalog_number: String::new(),
            artwork_url: Some("https://example.com/v75.jpg".into()),
            thumbnail_url: Some("https://example.com/v75.jpg".into()),
            is_compilation: false,
            tracks: titles
                .iter()
                .enumerate()
                .map(|(i, t)| AlbumReleaseTrack {
                    track_number: (i + 1) as u32,
                    disc_number: 1,
                    title: (*t).into(),
                    artist: "Dave Matthews Band".into(),
                    duration: Some(durs[i]),
                })
                .collect(),
        };

        let mut v74_tracks = rel75.tracks.clone();
        v74_tracks.push(AlbumReleaseTrack {
            track_number: 5,
            disc_number: 1,
            title: "Warehouse".into(),
            artist: "Dave Matthews Band".into(),
            duration: Some(460.0),
        });
        let rel74 = AlbumRelease {
            id: "rel-v74".into(),
            title: "Live Trax, Vol. 74".into(),
            year: "2024".into(),
            tracks: v74_tracks,
            ..rel75.clone()
        };

        let m = match_folder_to_releases(
            &inputs,
            &[rel74, rel75],
            "Live Trax, Vol. 75",
            &HashMap::new(),
        )
        .expect("expected live volume match");

        assert_eq!(m.release.id, "rel-v75");
        assert_eq!(m.matched_results.len(), 4);
        for res in &m.matched_results {
            assert_eq!(
                res.best_candidate.as_ref().map(|c| c.metadata.album.as_str()),
                Some("Live Trax, Vol. 75")
            );
            assert!(res.all_candidates.iter().any(|c| c.metadata.album == "Live Trax, Vol. 74"));
        }
    }

    #[test]
    fn multi_disc_box_set_release_first_and_discogs_headings() {
        let base = r"C:\Music\Pink Floyd - The Wall (1979)";
        let track_specs = [
            ("CD1", "01 - In the Flesh?", 199.0),
            ("CD1", "02 - The Thin Ice", 147.0),
            ("CD1", "03 - Another Brick in the Wall, Pt. 1", 191.0),
            ("CD2", "01 - Hey You", 280.0),
            ("CD2", "02 - Is There Anybody Out There?", 164.0),
            ("CD2", "03 - Comfortably Numb", 382.0),
        ];
        let inputs: Vec<LookupTrackInput> = track_specs
            .iter()
            .enumerate()
            .map(|(i, (sub, name, dur))| LookupTrackInput {
                id: format!("box-{}", i + 1),
                path: format!(r"{}\{}\{}.flac", base, sub, name),
                file_base_name: (*name).into(),
                duration: *dur,
                current: AudioMetadata::default(),
                custom_query: None,
            })
            .collect();

        let single_disc = AlbumRelease {
            id: "rel-single".into(),
            source: "iTunes".into(),
            title: "The Wall".into(),
            artist: "Pink Floyd".into(),
            year: "1979".into(),
            genre: "Rock".into(),
            label: String::new(),
            catalog_number: String::new(),
            artwork_url: Some("https://example.com/wall-1cd.jpg".into()),
            thumbnail_url: None,
            is_compilation: false,
            tracks: vec![
                AlbumReleaseTrack { track_number: 1, disc_number: 1, title: "In the Flesh?".into(), artist: "Pink Floyd".into(), duration: Some(199.0) },
                AlbumReleaseTrack { track_number: 2, disc_number: 1, title: "The Thin Ice".into(), artist: "Pink Floyd".into(), duration: Some(147.0) },
                AlbumReleaseTrack { track_number: 3, disc_number: 1, title: "Another Brick in the Wall, Pt. 1".into(), artist: "Pink Floyd".into(), duration: Some(191.0) },
                AlbumReleaseTrack { track_number: 4, disc_number: 1, title: "Hey You".into(), artist: "Pink Floyd".into(), duration: Some(280.0) },
                AlbumReleaseTrack { track_number: 5, disc_number: 1, title: "Is There Anybody Out There?".into(), artist: "Pink Floyd".into(), duration: Some(164.0) },
                AlbumReleaseTrack { track_number: 6, disc_number: 1, title: "Comfortably Numb".into(), artist: "Pink Floyd".into(), duration: Some(382.0) },
            ],
        };

        let two_disc = AlbumRelease {
            id: "rel-box-2cd".into(),
            source: "MusicBrainz".into(),
            title: "The Wall".into(),
            artist: "Pink Floyd".into(),
            year: "1979".into(),
            genre: "Rock".into(),
            label: String::new(),
            catalog_number: String::new(),
            artwork_url: Some("https://example.com/wall-2cd.jpg".into()),
            thumbnail_url: None,
            is_compilation: false,
            tracks: vec![
                AlbumReleaseTrack { track_number: 1, disc_number: 1, title: "In the Flesh?".into(), artist: "Pink Floyd".into(), duration: Some(199.0) },
                AlbumReleaseTrack { track_number: 2, disc_number: 1, title: "The Thin Ice".into(), artist: "Pink Floyd".into(), duration: Some(147.0) },
                AlbumReleaseTrack { track_number: 3, disc_number: 1, title: "Another Brick in the Wall, Pt. 1".into(), artist: "Pink Floyd".into(), duration: Some(191.0) },
                AlbumReleaseTrack { track_number: 1, disc_number: 2, title: "Hey You".into(), artist: "Pink Floyd".into(), duration: Some(280.0) },
                AlbumReleaseTrack { track_number: 2, disc_number: 2, title: "Is There Anybody Out There?".into(), artist: "Pink Floyd".into(), duration: Some(164.0) },
                AlbumReleaseTrack { track_number: 3, disc_number: 2, title: "Comfortably Numb".into(), artist: "Pink Floyd".into(), duration: Some(382.0) },
            ],
        };

        let m = match_folder_to_releases(&inputs, &[single_disc, two_disc], "The Wall", &HashMap::new())
            .expect("expected 2-disc box set match");
        assert_eq!(m.release.id, "rel-box-2cd");
        assert_eq!(m.matched_results.len(), 6);

        let by_id: HashMap<&str, &TrackLookupResult> = m
            .matched_results
            .iter()
            .map(|r| (r.track_id.as_str(), r))
            .collect();
        for i in 0..3 {
            let meta = by_id[format!("box-{}", i + 1).as_str()].enriched_metadata.as_ref().unwrap();
            assert_eq!(meta.disc_number, "1");
            assert_eq!(meta.disc_total, "2");
            assert_eq!(meta.track_number, (i + 1).to_string());
            assert_eq!(meta.track_total, "3");
        }
        for i in 3..6 {
            let meta = by_id[format!("box-{}", i + 1).as_str()].enriched_metadata.as_ref().unwrap();
            assert_eq!(meta.disc_number, "2");
            assert_eq!(meta.disc_total, "2");
            assert_eq!(meta.track_number, (i - 2).to_string());
            assert_eq!(meta.track_total, "3");
        }

        // Discogs multi-disc headings & CD2-02 position
        let discogs_json = r#"{
          "id": 999001,
          "title": "The Wall",
          "artists_sort": "Pink Floyd",
          "year": 1979,
          "tracklist": [
            { "position": "", "type_": "heading", "title": "Disc 1" },
            { "position": "1", "type_": "track", "title": "In the Flesh?", "duration": "3:19" },
            { "position": "", "type_": "heading", "title": "Disc 2" },
            { "position": "1", "type_": "track", "title": "Hey You", "duration": "4:40" },
            { "position": "CD2-02", "type_": "track", "title": "Comfortably Numb", "duration": "6:22" }
          ]
        }"#;
        let parsed = parse_discogs_release_detail(discogs_json).expect("should parse multi-disc Discogs");
        assert_eq!(parsed.tracks.len(), 3);
        assert_eq!((parsed.tracks[0].disc_number, parsed.tracks[0].track_number), (1, 1));
        assert_eq!((parsed.tracks[1].disc_number, parsed.tracks[1].track_number), (2, 1));
        assert_eq!((parsed.tracks[2].disc_number, parsed.tracks[2].track_number), (2, 2));
    }
}
