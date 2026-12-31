use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};

use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::Client;
use serde::Deserialize;
use tokio::sync::Mutex;

use crate::audio::{build_artwork_payload, extract_year, normalize_image_for_embedding};
use crate::models::{
    ArtworkPayload, AudioMetadata, AutoTagOptions, CoverArtOption, LookupTrackInput,
    SearchCandidate, TrackLookupResult,
};

static HTTP_CLIENT: Lazy<Client> = Lazy::new(|| {
    Client::builder()
        .timeout(Duration::from_secs(15))
        .user_agent(crate::providers::USER_AGENT)
        .build()
        .expect("Failed to create HTTP client")
});

static ARTWORK_CACHE: Lazy<Mutex<ArtworkCache>> =
    Lazy::new(|| Mutex::new(ArtworkCache::new(200 * 1024 * 1024)));

/// Downloaded covers; the ones that were not used for the longest time go first
struct ArtworkCache {
    entries: HashMap<String, (ArtworkPayload, u64)>,
    bytes: usize,
    max_bytes: usize,
    clock: u64,
}

impl ArtworkCache {
    fn new(max_bytes: usize) -> Self {
        Self { entries: HashMap::new(), bytes: 0, max_bytes, clock: 0 }
    }

    fn get(&mut self, url: &str) -> Option<ArtworkPayload> {
        self.clock += 1;
        let (art, used) = self.entries.get_mut(url)?;
        *used = self.clock;
        Some(art.clone())
    }

    fn insert(&mut self, url: &str, art: ArtworkPayload) {
        self.clock += 1;
        self.bytes += art.data_url.len();
        if let Some((old, _)) = self.entries.insert(url.to_string(), (art, self.clock)) {
            self.bytes -= old.data_url.len();
        }
        while self.bytes > self.max_bytes {
            let Some(oldest) =
                self.entries.iter().min_by_key(|(_, (_, used))| *used).map(|(url, _)| url.clone())
            else {
                break;
            };
            if let Some((old, _)) = self.entries.remove(&oldest) {
                self.bytes -= old.data_url.len();
            }
        }
    }

    fn clear(&mut self) {
        self.entries.clear();
        self.bytes = 0;
    }
}

static MB_RATE_LIMIT: Lazy<Mutex<Instant>> =
    Lazy::new(|| Mutex::new(Instant::now() - Duration::from_secs(5)));

static JUNK_REGEXES: Lazy<Vec<Regex>> = Lazy::new(|| {
    let patterns = [
        r"(?i)\[\s*\d{2,4}\s*k(?:bps)?\s*\]",
        r"(?i)\(\s*\d{2,4}\s*k(?:bps)?\s*\)",
        r"(?i)\b(?:64|96|128|160|192|224|256|320)\s*kbps\b",
        r"(?i)\[\s*(?:flac|mp3|wav|alac|aac|ogg|opus|hq|hd|lossless|web|web-dl|cd|cd-rip|vinyl|24\s*bit|16\s*bit|v0|v2|cbr|vbr)[^\]]*\]",
        r"(?i)\(\s*(?:flac|mp3|wav|alac|aac|ogg|opus|lossless|web|web-dl|cd|cd-rip|vinyl|24\s*bit|16\s*bit|v0|v2|cbr|vbr)(?:\s+[^\)]*)?\s*\)",
        r"(?i)\(\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd|audio|video|visualizer|full\s*version)\s*\)",
        r"(?i)\[\s*(?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|hq|hd)\s*\]",
        r"(?i)(?:https?://)?(?:www\.)?[a-z0-9\-]+\.(?:net|com|ru|org|me|cc|fm|mp3|club|info)\b",
        r"(?i)\b(?:zaycev|mp3party|muzofond|drivemusic|hitmo|kissvk|mp3uk|sefon|lightaudio|pesni)\b",
        r"\(\s*\)",
        r"\[\s*\]",
    ];
    patterns
        .iter()
        .filter_map(|p| Regex::new(p).ok())
        .collect()
});

static LEADING_TRACK_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^(?:(?:0*(\d{1,2})-)?0*(\d{1,3}))(?:\s*[\.\-\)_]\s*|\s+)(.+)$").unwrap());
static EXPLICIT_DISC_TRACK_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)^(?:disc|disk|cd|d)\s*0*(\d{1,2})\s*[\.\-\s_]+\s*0*(\d{1,3})(?:\s*[\.\-\)_]\s*|\s+)(.+)$")
        .unwrap()
});

static PAREN_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"[\(\[].*?[\)\]]").unwrap());
static FEAT_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)\b(?:feat|ft|featuring|prod|with)\.?\b.*").unwrap());
static NON_ALNUM_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"[^\p{L}\p{N}\s]").unwrap());
static MULTISPACE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s{2,}").unwrap());
static VOL_TOKEN_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)\bvol(?:ume)?\.?\s*0*(\d{1,4})\b").unwrap());
static DISC_TOKEN_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)\b(?:disc|disk|cd)\s*0*(\d{1,3})\b").unwrap());
static EDITION_REGEXES: Lazy<Vec<(&'static str, Regex)>> = Lazy::new(|| {
    vec![
        ("digital_deluxe", Regex::new(r"(?i)\bdigital\s+deluxe\b").unwrap()),
        ("super_deluxe", Regex::new(r"(?i)\bsuper\s+deluxe\b").unwrap()),
        ("deluxe", Regex::new(r"(?i)\bdeluxe\b").unwrap()),
        ("anniversary", Regex::new(r"(?i)\banniversary\b").unwrap()),
        ("remastered", Regex::new(r"(?i)\bremaster(?:ed)?\b").unwrap()),
        ("expanded", Regex::new(r"(?i)\bexpanded\b").unwrap()),
        ("special_edition", Regex::new(r"(?i)\bspecial\s+edition\b").unwrap()),
        ("collectors", Regex::new(r"(?i)\bcollector'?s?\s+edition\b").unwrap()),
    ]
});
static FOLDER_YEAR_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?:\(|\[|^)\s*((?:19|20)\d{2})\s*(?:\)|\]|\s*[\-\.]\s*)|\s*[\-\.]\s*((?:19|20)\d{2})\s*$").unwrap()
});
static LEADING_YEAR_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^((?:19|20)\d{2})\s*[\-\.]\s*(.+)$").unwrap());
static DISC_SUBFOLDER_NUM_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)^(?:cd|disc|disk)\s*[\-_]?\s*0*(\d{1,2})(?:\s*[\(\[\-–—:].*)?$").unwrap()
});
static DISC_SUBFOLDER_SIDE_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)^side\s*([a-d])(?:\s*[\(\[\-–—:].*)?$").unwrap());

pub fn parse_disc_number_from_text(input: &str) -> Option<u32> {
    let trimmed = input.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(caps) = DISC_SUBFOLDER_NUM_RE.captures(trimmed) {
        if let Some(n) = caps.get(1).and_then(|m| m.as_str().parse::<u32>().ok()) {
            if (1..=99).contains(&n) {
                return Some(n);
            }
        }
    }
    if let Some(caps) = DISC_SUBFOLDER_SIDE_RE.captures(trimmed) {
        if let Some(letter) = caps.get(1).map(|m| m.as_str().to_ascii_lowercase()) {
            return match letter.as_str() {
                "a" => Some(1),
                "b" => Some(2),
                "c" => Some(3),
                "d" => Some(4),
                _ => None,
            };
        }
    }
    None
}

const GENERIC_FOLDERS: &[&str] = &[
    "music", "downloads", "desktop", "documents", "songs", "tracks", "audio", "mp3", "flac",
    "new folder", "untitled", "untitled folder", "singles", "favorites", "favourites",
    "playlist", "playlists", "unsorted", "misc", "other", "media", "library", "itunes",
    "albums", "artists", "collections", "mix", "mixes", "downloaded", "unknown album",
    "новая папка", "музыка", "загрузки", "рабочий стол", "избранное", "плейлист",
    "треки", "песни", "альбомы", "сборник", "разное", "разные", "various", "unknown",
    "inbox", "tmp", "temp",
];

fn is_generic_name(name: &str) -> bool {
    let lower = name.trim().to_lowercase();
    lower.is_empty() || GENERIC_FOLDERS.contains(&lower.as_str())
}

static FOLDER_RELEASE_JUNK_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)\b(?:web|web-dl|vinyl|vinyl\s*rip|cd-rip|lossless|flac|mp3|alac|wav|24\s*bit|16\s*bit)\b").unwrap()
});

static FALLBACK_NOISE_REGEXES: Lazy<Vec<Regex>> = Lazy::new(|| {
    let patterns = [
        r"(?i)\(\s*(?:original\s*mix|extended\s*mix|club\s*mix|radio\s*edit|album\s*version|single\s*version|remaster(?:ed)?(?:\s*\d{4})?|\d{4}\s*remaster(?:ed)?|deluxe(?:\s*edition)?|bonus\s*track|explicit|clean|dirty|main\s*mix|dub\s*mix)\s*\)",
        r"(?i)\[\s*(?:original\s*mix|extended\s*mix|club\s*mix|radio\s*edit|remaster(?:ed)?(?:\s*\d{4})?|\d{4}\s*remaster(?:ed)?|flac|mp3|web|vinyl|lossless|320\s*kbps?)[^\]]*\]",
        r"(?i)\(\s*(?:feat|ft|featuring|prod|with)\.?\s+[^\)]*\)",
        r"(?i)\[\s*(?:feat|ft|featuring|prod|with)\.?\s+[^\]]*\]",
        r"(?i)\b(?:feat|ft|featuring|prod)\.?\s+.*$",
        r"(?i)\b(?:64|96|128|160|192|224|256|320)\s*kbps\b",
    ];
    patterns.iter().filter_map(|p| Regex::new(p).ok()).collect()
});

#[derive(Debug, Clone)]
pub struct ParsedTrackQuery {
    pub artist: String,
    pub title: String,
    pub album_hint: String,
    pub folder_album_hint: String,
    pub track_number_hint: String,
    pub disc_number_hint: String,
}

impl ParsedTrackQuery {
    pub fn search_query(&self) -> String {
        [self.artist.trim(), self.title.trim()]
            .iter()
            .filter(|s| !s.is_empty())
            .copied()
            .collect::<Vec<_>>()
            .join(" ")
    }

    pub fn search_query_with_album(&self) -> String {
        [self.artist.trim(), self.title.trim(), self.album_hint.trim()]
            .iter()
            .filter(|s| !s.is_empty())
            .copied()
            .collect::<Vec<_>>()
            .join(" ")
    }

    pub fn contains_cyrillic(&self) -> bool {
        self.artist
            .chars()
            .chain(self.title.chars())
            .chain(self.album_hint.chars())
            .chain(self.folder_album_hint.chars())
            .any(|c| ('\u{0400}'..='\u{04FF}').contains(&c))
    }
}

pub fn clean_string(input: &str) -> String {
    clean_string_with_options(input, false)
}

pub fn clean_string_with_options(input: &str, preserve_inline_underscores: bool) -> String {
    let mut text = if preserve_inline_underscores {
        let s = input.replace(" _ ", " - ").replace("_-_", " - ");
        let re_multi = Regex::new(r"_{2,}").unwrap();
        re_multi.replace_all(&s, " ").to_string()
    } else {
        input.replace('_', " ")
    };
    for re in JUNK_REGEXES.iter() {
        text = re.replace_all(&text, " ").to_string();
    }
    text = MULTISPACE_RE.replace_all(&text, " ").to_string();
    text.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '_' | '.'))
        .to_string()
}

pub fn has_inline_underscore(input: &str) -> bool {
    let chars: Vec<char> = input.chars().collect();
    if chars.len() < 3 {
        return false;
    }
    for i in 1..(chars.len() - 1) {
        if chars[i] == '_'
            && !chars[i - 1].is_whitespace()
            && chars[i - 1] != '_'
            && !chars[i + 1].is_whitespace()
            && chars[i + 1] != '_'
        {
            return true;
        }
    }
    false
}

pub fn replace_inline_underscores(input: &str, replacement: &str) -> String {
    let chars: Vec<char> = input.chars().collect();
    if chars.len() < 3 {
        return input.to_string();
    }
    let mut out = String::with_capacity(input.len() + 4);
    for i in 0..chars.len() {
        if chars[i] == '_'
            && i > 0
            && i < chars.len() - 1
            && !chars[i - 1].is_whitespace()
            && chars[i - 1] != '_'
            && !chars[i + 1].is_whitespace()
            && chars[i + 1] != '_'
        {
            out.push_str(replacement);
        } else {
            out.push(chars[i]);
        }
    }
    out
}

pub fn clean_folder_component(input: &str) -> String {
    let mut text = clean_string(input);
    text = FOLDER_RELEASE_JUNK_RE.replace_all(&text, " ").to_string();
    text = MULTISPACE_RE.replace_all(&text, " ").to_string();
    text.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '_' | '.'))
        .to_string()
}

pub fn clean_for_fallback_search(input: &str) -> String {
    clean_for_fallback_search_with_options(input, false)
}

pub fn clean_for_fallback_search_with_options(
    input: &str,
    preserve_inline_underscores: bool,
) -> String {
    let mut text = clean_string_with_options(input, preserve_inline_underscores);
    if let Some(caps) = LEADING_TRACK_RE.captures(&text.clone()) {
        if let (Some(num_m), Some(rem_m)) = (caps.get(2), caps.get(3)) {
            if let Ok(n) = num_m.as_str().parse::<u32>() {
                let rem = rem_m.as_str().trim();
                if (1..=999).contains(&n) && !rem.is_empty() {
                    text = rem.to_string();
                }
            }
        }
    }
    for re in FALLBACK_NOISE_REGEXES.iter() {
        text = re.replace_all(&text, " ").to_string();
    }
    text = MULTISPACE_RE.replace_all(&text, " ").to_string();
    text.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '_' | '.'))
        .to_string()
}

pub fn fallback_queries(query: &ParsedTrackQuery) -> Vec<ParsedTrackQuery> {
    let mut stages = Vec::new();
    let mut seen = HashSet::new();

    let mut push_unique = |q: ParsedTrackQuery, term: String| {
        let key = term.trim().to_lowercase();
        if !key.is_empty() && seen.insert(key) {
            stages.push(q);
        }
    };

    let artist_has_inline = has_inline_underscore(&query.artist);
    let title_has_inline = has_inline_underscore(&query.title);
    let has_inline = artist_has_inline || title_has_inline;

    // Stage 1: Full query (artist + title + album when available)
    let term1 = if !query.album_hint.is_empty() {
        query.search_query_with_album()
    } else {
        query.search_query()
    };
    push_unique(query.clone(), term1);

    // Stage 2: Cleaned query (stripped track numbers, feat./ft., (Original Mix), (Remastered), junk)
    let cleaned_artist = clean_for_fallback_search_with_options(&query.artist, artist_has_inline);
    let cleaned_title_raw = clean_for_fallback_search_with_options(&query.title, title_has_inline);
    let cleaned_title = if cleaned_title_raw.is_empty() {
        query.title.clone()
    } else {
        cleaned_title_raw
    };
    let cleaned_album = clean_for_fallback_search(&query.album_hint);
    let stage2 = ParsedTrackQuery {
        artist: cleaned_artist.clone(),
        title: cleaned_title.clone(),
        album_hint: cleaned_album.clone(),
        folder_album_hint: query.folder_album_hint.clone(),
        track_number_hint: query.track_number_hint.clone(),
        disc_number_hint: query.disc_number_hint.clone(),
    };
    let term2 = if !stage2.album_hint.is_empty() {
        stage2.search_query_with_album()
    } else {
        stage2.search_query()
    };
    push_unique(stage2, term2);

    // Inline underscore variants (downloader sanitizing of & or /): try '&' then ' '
    if has_inline {
        let amp_q = ParsedTrackQuery {
            artist: replace_inline_underscores(&cleaned_artist, "&"),
            title: replace_inline_underscores(&cleaned_title, "&"),
            album_hint: String::new(),
            folder_album_hint: query.folder_album_hint.clone(),
            track_number_hint: query.track_number_hint.clone(),
            disc_number_hint: query.disc_number_hint.clone(),
        };
        let amp_term = amp_q.search_query();
        push_unique(amp_q, amp_term);

        let space_artist = MULTISPACE_RE
            .replace_all(&replace_inline_underscores(&cleaned_artist, " "), " ")
            .to_string();
        let space_title = MULTISPACE_RE
            .replace_all(&replace_inline_underscores(&cleaned_title, " "), " ")
            .to_string();
        let space_q = ParsedTrackQuery {
            artist: space_artist,
            title: space_title,
            album_hint: String::new(),
            folder_album_hint: query.folder_album_hint.clone(),
            track_number_hint: query.track_number_hint.clone(),
            disc_number_hint: query.disc_number_hint.clone(),
        };
        let space_term = space_q.search_query();
        push_unique(space_q, space_term);
    }

    // Stage 3: Artist + cleaned title only (no album) with duration verification
    let stage3 = ParsedTrackQuery {
        artist: cleaned_artist,
        title: cleaned_title.clone(),
        album_hint: String::new(),
        folder_album_hint: query.folder_album_hint.clone(),
        track_number_hint: query.track_number_hint.clone(),
        disc_number_hint: query.disc_number_hint.clone(),
    };
    let term3 = stage3.search_query();
    push_unique(stage3, term3);

    // Final stage: Title-only query (only run when previous stages return 0 results)
    let final_title = if has_inline {
        MULTISPACE_RE
            .replace_all(&replace_inline_underscores(&cleaned_title, " "), " ")
            .to_string()
    } else {
        cleaned_title
    };
    if !query.artist.is_empty() && !final_title.is_empty() {
        let title_only = ParsedTrackQuery {
            artist: String::new(),
            title: final_title,
            album_hint: String::new(),
            folder_album_hint: query.folder_album_hint.clone(),
            track_number_hint: query.track_number_hint.clone(),
            disc_number_hint: query.disc_number_hint.clone(),
        };
        let t_term = title_only.search_query();
        push_unique(title_only, t_term);
    }

    stages
}

pub fn split_artist_title(text: &str) -> Option<(String, String)> {
    for sep in [" - ", " – ", " — ", " _ "] {
        if let Some(idx) = text.find(sep) {
            let left = text[..idx].trim();
            let right = text[(idx + sep.len())..].trim();
            if !left.is_empty() && !right.is_empty() && left.parse::<u32>().is_err() {
                return Some((left.to_string(), right.to_string()));
            }
        }
    }
    None
}

pub fn parse_filename_with_disc(raw_name: &str) -> (String, String, String, String) {
    let mut name = clean_string_with_options(raw_name, raw_name.contains(' '));
    let mut disc_num = String::new();
    let mut track_num = String::new();

    if let Some(caps) = EXPLICIT_DISC_TRACK_RE.captures(&name.clone()) {
        if let (Some(d_m), Some(t_m), Some(rem_m)) = (caps.get(1), caps.get(2), caps.get(3)) {
            if let (Ok(d), Ok(t)) = (d_m.as_str().parse::<u32>(), t_m.as_str().parse::<u32>()) {
                let rem = rem_m.as_str().trim();
                if (1..=99).contains(&d) && (1..=999).contains(&t) && !rem.is_empty() {
                    disc_num = d.to_string();
                    track_num = t.to_string();
                    name = rem.to_string();
                }
            }
        }
    }

    if track_num.is_empty() {
        if let Some(caps) = LEADING_TRACK_RE.captures(&name.clone()) {
            if let (Some(num_m), Some(rem_m)) = (caps.get(2), caps.get(3)) {
                if let Ok(n) = num_m.as_str().parse::<u32>() {
                    let rem = rem_m.as_str().trim();
                    if (1..=999).contains(&n) && !rem.is_empty() {
                        if let Some(d) = caps.get(1).and_then(|m| m.as_str().parse::<u32>().ok()) {
                            if (1..=99).contains(&d) {
                                disc_num = d.to_string();
                            }
                        }
                        track_num = n.to_string();
                        name = rem.to_string();
                    }
                }
            }
        }
    }

    if let Some((a, t)) = split_artist_title(&name) {
        (disc_num, track_num, a, t)
    } else {
        (disc_num, track_num, String::new(), name)
    }
}

pub fn parse_filename_with_track(raw_name: &str) -> (String, String, String) {
    let (_, trk, a, t) = parse_filename_with_disc(raw_name);
    (trk, a, t)
}

#[allow(dead_code)]
pub fn parse_filename(raw_name: &str) -> (String, String) {
    let (_, a, t) = parse_filename_with_track(raw_name);
    (a, t)
}

#[allow(dead_code)]
pub fn parent_directory_key(path_str: &str) -> String {
    let normalized = path_str.replace('\\', "/");
    let trimmed = normalized.trim_end_matches('/');
    match trimmed.rfind('/') {
        Some(idx) if idx > 0 => trimmed[..idx].to_lowercase(),
        Some(_) => "/".to_string(),
        None => String::new(),
    }
}

/// Returns the album root directory path (preserving case) for grouping multi-disc subfolders
/// (`Album/CD1`, `Album/Disc 2`, `Album/Side A`) into a single Release-First / Consensus group.
pub fn album_group_dir(path_str: &str) -> String {
    let normalized = path_str.replace('\\', "/");
    let trimmed = normalized.trim_end_matches('/');
    let Some(parent_idx) = trimmed.rfind('/') else {
        return String::new();
    };
    if parent_idx == 0 {
        return "/".to_string();
    }
    let parent = &trimmed[..parent_idx];
    let parent_name = parent.rsplit('/').next().unwrap_or("");
    if parse_disc_number_from_text(parent_name).is_some() {
        if let Some(grand_idx) = parent.rfind('/') {
            if grand_idx > 0 {
                let grand = &parent[..grand_idx];
                let grand_name = grand.rsplit('/').next().unwrap_or("");
                if !is_generic_name(&clean_folder_component(grand_name)) {
                    return grand.to_string();
                }
            }
        }
    }
    parent.to_string()
}

pub fn album_group_key(path_str: &str) -> String {
    album_group_dir(path_str).to_lowercase()
}

fn dir_segments_for_file(path_str: &str) -> Vec<String> {
    let normalized = path_str.replace('\\', "/");
    let trimmed = normalized.trim_end_matches('/');
    let Some(idx) = trimmed.rfind('/') else {
        return Vec::new();
    };
    trimmed[..idx]
        .split('/')
        .filter(|s| !s.is_empty() && !s.ends_with(':'))
        .map(|s| s.to_string())
        .collect()
}

pub fn parse_parent_folder(path_str: &str) -> (String, String) {
    let mut dirs = dir_segments_for_file(path_str);
    if let Some(last) = dirs.last() {
        if parse_disc_number_from_text(last).is_some() && dirs.len() >= 2 {
            dirs.pop();
        }
    }

    let Some(raw_parent) = dirs.last() else {
        return (String::new(), String::new());
    };
    let parent = clean_folder_component(raw_parent);
    if is_generic_name(&parent) {
        return (String::new(), String::new());
    }

    let folder = MULTISPACE_RE
        .replace_all(&FOLDER_YEAR_RE.replace_all(&parent, " "), " ")
        .trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '.'))
        .to_string();

    if is_generic_name(&folder) {
        return (String::new(), String::new());
    }

    if let Some((a, mut alb)) = split_artist_title(&folder) {
        if let Some(caps) = LEADING_YEAR_RE.captures(&alb.clone()) {
            if let Some(rem) = caps.get(2) {
                alb = rem
                    .as_str()
                    .trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | '–' | '—' | '.'))
                    .to_string();
            }
        }
        let valid_album = if is_generic_name(&alb) {
            String::new()
        } else {
            alb
        };
        return (a, valid_album);
    }

    let grand = if dirs.len() >= 2 {
        clean_folder_component(&dirs[dirs.len() - 2])
    } else {
        String::new()
    };
    let artist = if !is_generic_name(&grand) {
        grand
    } else {
        String::new()
    };
    (artist, folder)
}

pub fn extract_folder_album_hint_from_dir(dir_path: &str) -> String {
    let synthetic = format!("{}/track.audio", dir_path.trim_end_matches(&['/', '\\'][..]));
    parse_parent_folder(&synthetic).1
}

pub fn extract_query(input: &LookupTrackInput) -> ParsedTrackQuery {
    if let Some(custom) = &input.custom_query {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            if let Some((a, t)) = split_artist_title(trimmed) {
                return ParsedTrackQuery {
                    artist: a,
                    title: t,
                    album_hint: String::new(),
                    folder_album_hint: String::new(),
                    track_number_hint: String::new(),
                    disc_number_hint: String::new(),
                };
            }
            return ParsedTrackQuery {
                artist: String::new(),
                title: trimmed.to_string(),
                album_hint: String::new(),
                folder_album_hint: String::new(),
                track_number_hint: String::new(),
                disc_number_hint: String::new(),
            };
        }
    }

    let tag_artist = clean_string(&input.current.artist);
    let tag_title = clean_string(&input.current.title);
    let raw_tag_album = clean_string(&input.current.album);
    let tag_album = if is_generic_name(&raw_tag_album) {
        String::new()
    } else {
        raw_tag_album
    };
    let (file_disc_num, file_track_num, file_artist, file_title) =
        parse_filename_with_disc(&input.file_base_name);
    let (folder_artist, folder_album) = parse_parent_folder(&input.path);

    let mut artist = if !tag_artist.is_empty() {
        tag_artist
    } else {
        file_artist
    };
    let mut title = if !tag_title.is_empty() {
        tag_title
    } else {
        file_title
    };
    let album_hint = if !tag_album.is_empty() {
        tag_album
    } else {
        folder_album.clone()
    };

    if artist.is_empty() {
        if let Some((a, t)) = split_artist_title(&title) {
            artist = a;
            title = t;
        }
    }
    if artist.is_empty() && !folder_artist.is_empty() {
        artist = folder_artist;
    }
    if title.is_empty() {
        title = clean_string(&input.file_base_name);
    }

    let track_number_hint = if !input.current.track_number.trim().is_empty() {
        input.current.track_number.trim().to_string()
    } else {
        file_track_num
    };

    let tag_disc = input
        .current
        .disc_number
        .trim()
        .split('/')
        .next()
        .and_then(|s| s.parse::<u32>().ok())
        .filter(|&n| n > 0)
        .map(|n| n.to_string())
        .unwrap_or_default();
    let folder_disc = dir_segments_for_file(&input.path)
        .last()
        .and_then(|seg| parse_disc_number_from_text(seg))
        .map(|n| n.to_string())
        .unwrap_or_default();
    let disc_number_hint = if !tag_disc.is_empty() {
        tag_disc
    } else if !file_disc_num.is_empty() {
        file_disc_num
    } else {
        folder_disc
    };

    ParsedTrackQuery {
        artist,
        title,
        album_hint,
        folder_album_hint: folder_album,
        track_number_hint,
        disc_number_hint,
    }
}

pub fn normalize_for_match(input: &str) -> String {
    let mut s = input.to_lowercase().replace('ё', "е");
    s = PAREN_RE.replace_all(&s, " ").to_string();
    s = FEAT_RE.replace_all(&s, " ").to_string();
    s = NON_ALNUM_RE.replace_all(&s, " ").to_string();
    s = MULTISPACE_RE.replace_all(&s, " ").to_string();
    s.trim().to_string()
}

pub fn extract_volume_disc_tokens(input: &str) -> Vec<String> {
    let mut tokens = HashSet::new();
    for cap in VOL_TOKEN_RE.captures_iter(input) {
        if let Some(m) = cap.get(1) {
            if let Ok(n) = m.as_str().parse::<u32>() {
                tokens.insert(format!("vol:{n}"));
            }
        }
    }
    for cap in DISC_TOKEN_RE.captures_iter(input) {
        if let Some(m) = cap.get(1) {
            if let Ok(n) = m.as_str().parse::<u32>() {
                tokens.insert(format!("disc:{n}"));
            }
        }
    }
    let mut out: Vec<String> = tokens.into_iter().collect();
    out.sort();
    out
}

pub fn extract_edition_markers(input: &str) -> Vec<String> {
    let mut markers = HashSet::new();
    for (tag, re) in EDITION_REGEXES.iter() {
        if re.is_match(input) {
            markers.insert((*tag).to_string());
        }
    }
    let mut out: Vec<String> = markers.into_iter().collect();
    out.sort();
    out
}

pub fn album_consensus_key(album: &str) -> String {
    let base = normalize_for_match(album);
    if base.is_empty() {
        return String::new();
    }
    let vols = extract_volume_disc_tokens(album);
    let eds = extract_edition_markers(album);
    let mut key = base;
    if !vols.is_empty() {
        key.push_str("|v:");
        key.push_str(&vols.join(","));
    }
    if !eds.is_empty() {
        key.push_str("|e:");
        key.push_str(&eds.join(","));
    }
    key
}

pub fn are_album_editions_compatible(a: &str, b: &str) -> bool {
    let va = extract_volume_disc_tokens(a);
    let vb = extract_volume_disc_tokens(b);
    if (!va.is_empty() || !vb.is_empty()) && va != vb {
        return false;
    }
    let ea = extract_edition_markers(a);
    let eb = extract_edition_markers(b);
    if (!ea.is_empty() || !eb.is_empty()) && ea != eb {
        return false;
    }
    true
}

pub fn album_version_adjustment(query_album: &str, candidate_album: &str) -> f64 {
    if query_album.is_empty() || candidate_album.is_empty() {
        return 0.0;
    }
    let mut adj = 0.0;

    let q_vols = extract_volume_disc_tokens(query_album);
    let c_vols = extract_volume_disc_tokens(candidate_album);
    if !q_vols.is_empty() && !c_vols.is_empty() {
        adj += if q_vols == c_vols { 0.10 } else { -0.30 };
    } else if !q_vols.is_empty() && c_vols.is_empty() {
        adj -= 0.22;
    } else if q_vols.is_empty() && !c_vols.is_empty() {
        adj -= 0.08;
    }

    let q_eds = extract_edition_markers(query_album);
    let c_eds = extract_edition_markers(candidate_album);
    if !q_eds.is_empty() {
        let c_set: HashSet<&String> = c_eds.iter().collect();
        let overlap = q_eds.iter().filter(|e| c_set.contains(e)).count();
        if overlap > 0 {
            let ratio = overlap as f64 / q_eds.len().max(c_eds.len()) as f64;
            adj += 0.08 + 0.08 * ratio;
        } else {
            adj -= 0.12;
        }
    } else if !c_eds.is_empty() {
        adj -= 0.03;
    }

    adj
}

fn levenshtein_ratio(a: &str, b: &str) -> f64 {
    let ac: Vec<char> = a.chars().collect();
    let bc: Vec<char> = b.chars().collect();
    let n = ac.len();
    let m = bc.len();
    if n == 0 || m == 0 || n > 120 || m > 120 {
        return 0.0;
    }
    let mut prev: Vec<usize> = (0..=m).collect();
    let mut curr = vec![0usize; m + 1];
    for i in 1..=n {
        curr[0] = i;
        for j in 1..=m {
            let cost = if ac[i - 1] == bc[j - 1] { 0 } else { 1 };
            curr[j] = (prev[j] + 1).min(curr[j - 1] + 1).min(prev[j - 1] + cost);
        }
        std::mem::swap(&mut prev, &mut curr);
    }
    1.0 - (prev[m] as f64 / n.max(m) as f64)
}

pub fn string_similarity(a: &str, b: &str) -> f64 {
    let na = normalize_for_match(a);
    let nb = normalize_for_match(b);
    if na.is_empty() || nb.is_empty() {
        return 0.0;
    }
    if na == nb {
        return 1.0;
    }
    if na.contains(&nb) || nb.contains(&na) {
        let ratio = na.chars().count().min(nb.chars().count()) as f64
            / na.chars().count().max(nb.chars().count()) as f64;
        return 0.72 + 0.25 * ratio;
    }
    let ta: HashSet<&str> = na.split_whitespace().collect();
    let tb: HashSet<&str> = nb.split_whitespace().collect();
    let inter = ta.intersection(&tb).count() as f64;
    let union = ta.union(&tb).count() as f64;
    let jaccard = if union > 0.0 { inter / union } else { 0.0 };
    let lev = levenshtein_ratio(&na, &nb);
    (jaccard * 0.65 + lev * 0.35).max(lev * 0.9)
}

pub fn score_candidate(
    cand: &SearchCandidate,
    query: &ParsedTrackQuery,
    track_duration: f64,
) -> f64 {
    let title_sim = string_similarity(&query.title, &cand.metadata.title);
    let artist_sim = if !query.artist.is_empty() {
        string_similarity(&query.artist, &cand.metadata.artist)
    } else {
        let qn = normalize_for_match(&query.title);
        let an = normalize_for_match(&cand.metadata.artist);
        if !an.is_empty() && qn.contains(&an) {
            0.85
        } else {
            0.55
        }
    };

    let mut score = if !query.artist.is_empty() {
        title_sim * 0.46 + artist_sim * 0.30
    } else {
        title_sim * 0.64 + artist_sim * 0.12
    };

    if track_duration > 10.0 {
        if let Some(cd) = cand.duration {
            if cd > 10.0 {
                let diff = (track_duration - cd).abs();
                if diff <= 2.5 {
                    score += 0.10;
                } else if diff <= 5.0 {
                    score += 0.08;
                } else if diff <= 14.0 {
                    score += 0.03;
                } else if diff > 35.0 {
                    score -= 0.18;
                } else if diff > 20.0 {
                    score -= 0.08;
                }
            }
        } else {
            score += 0.04;
        }
    } else {
        score += 0.04;
    }

    if !cand.metadata.album.is_empty() {
        let tag_sim = if !query.album_hint.is_empty() {
            string_similarity(&query.album_hint, &cand.metadata.album)
        } else {
            0.0
        };
        let folder_sim = if !query.folder_album_hint.is_empty() {
            string_similarity(&query.folder_album_hint, &cand.metadata.album)
        } else {
            0.0
        };
        let best_alb_sim = tag_sim.max(folder_sim);

        let primary_hint = if !query.album_hint.is_empty() {
            query.album_hint.as_str()
        } else {
            query.folder_album_hint.as_str()
        };
        let version_adj = album_version_adjustment(primary_hint, &cand.metadata.album);

        if version_adj >= 0.0 {
            if best_alb_sim >= 0.80 {
                score += 0.12;
            } else if best_alb_sim >= 0.58 {
                score += 0.07;
            } else if best_alb_sim >= 0.42 {
                score += 0.03;
            }

            if !query.album_hint.is_empty()
                && !query.folder_album_hint.is_empty()
                && tag_sim >= 0.75
                && folder_sim >= 0.75
            {
                score += 0.02;
            }
        }

        score += version_adj;
    }

    if cand.artwork_url.is_some() {
        score += 0.02;
    }

    let q_lower = format!(
        "{} {} {} {}",
        query.title, query.artist, query.album_hint, query.folder_album_hint
    )
    .to_lowercase();
    let c_lower = format!(
        "{} {} {}",
        cand.metadata.title, cand.metadata.album, cand.metadata.artist
    )
    .to_lowercase();

    if cand.is_compilation && !q_lower.contains("hits") && !q_lower.contains("compilation") {
        score -= 0.10;
    }

    let bad_words = [
        "karaoke",
        "tribute",
        "ringtone",
        "8-bit",
        "lullaby",
        "made famous by",
        "originally performed by",
        "instrumental version",
        "cover version",
        "piano version",
        "workout",
        "top 100",
        "best of 20",
        "summer hits",
        "party hits",
        "greatest hits",
        "compilation",
        "club hits",
        "mega mix",
        "tiktok",
        "sped up",
        "slowed + reverb",
    ];
    for w in bad_words {
        if c_lower.contains(w) && !q_lower.contains(w) {
            score -= 0.22;
            break;
        }
    }

    for tag in [
        "remix",
        "live",
        "acoustic",
        "instrumental",
        "acapella",
        "demo",
        "radio edit",
    ] {
        let in_q = q_lower.contains(tag);
        let in_c = c_lower.contains(tag);
        if in_c && !in_q {
            score -= 0.12;
        } else if in_q && in_c {
            score += 0.06;
        }
    }

    score.clamp(0.0, 1.0)
}

pub async fn fetch_artwork(url: &str) -> Option<ArtworkPayload> {
    if let Some(hit) = ARTWORK_CACHE.lock().await.get(url) {
        return Some(hit);
    }

    let resp = HTTP_CLIENT.get(url).send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let bytes = resp.bytes().await.ok()?;
    if bytes.len() < 512 {
        return None;
    }
    let (norm, mime) =
        normalize_image_for_embedding(&bytes, 1200).unwrap_or_else(|_| (bytes.to_vec(), String::new()));
    let payload = build_artwork_payload(&norm, if mime.is_empty() { None } else { Some(&mime) })?;

    ARTWORK_CACHE.lock().await.insert(url, payload.clone());
    Some(payload)
}

pub async fn clear_artwork_cache() {
    ARTWORK_CACHE.lock().await.clear();
}

async fn search_itunes(
    query: &ParsedTrackQuery,
    track_duration: f64,
    include_album_in_term: bool,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    let term = if include_album_in_term {
        query.search_query_with_album()
    } else {
        query.search_query()
    };
    if term.is_empty() {
        return Vec::new();
    }
    let country = if query.contains_cyrillic() { "RU" } else { "US" };
    let mut results = fetch_itunes_tracks(&term, country, query, track_duration, bypass_cache).await;
    if results.is_empty() && country == "RU" {
        results = fetch_itunes_tracks(&term, "US", query, track_duration, bypass_cache).await;
    }
    results
}

/// Returns true if the JSON payload is not a valid JSON object or carries a top-level
/// `"error"` field (e.g. Deezer quota errors returned as HTTP 200) or `"status": "error"` (AcoustID).
pub fn response_has_api_error(body: &str) -> bool {
    let Ok(serde_json::Value::Object(map)) = serde_json::from_str::<serde_json::Value>(body) else {
        return true;
    };
    if let Some(err) = map.get("error") {
        if !err.is_null() {
            return true;
        }
    }
    if map
        .get("status")
        .and_then(|v| v.as_str())
        .is_some_and(|s| s.eq_ignore_ascii_case("error"))
    {
        return true;
    }
    false
}

pub fn retry_delay_for_status(
    status: u16,
    retry_after_header: Option<&str>,
    attempt: usize,
    max_retries: usize,
) -> Option<Duration> {
    if attempt >= max_retries || !(status == 429 || (500..=599).contains(&status)) {
        return None;
    }
    let retry_after = retry_after_header
        .and_then(|raw| raw.trim().parse::<f64>().ok())
        .filter(|secs| secs.is_finite() && *secs > 0.0);
    let secs = retry_after
        .unwrap_or_else(|| 0.6 * 2.0_f64.powi(attempt as i32))
        .clamp(0.25, 5.0);
    Some(Duration::from_secs_f64(secs))
}

/// Unified HTTP GET with up to 2 retries on HTTP 429/5xx, honoring `Retry-After`.
/// Returns `Some(body)` only on HTTP 2xx.
pub async fn fetch_text_with_retry(client: &Client, url: &str) -> Option<String> {
    const MAX_RETRIES: usize = 2;
    for attempt in 0..=MAX_RETRIES {
        let Ok(resp) = client.get(url).send().await else {
            return None;
        };
        let status = resp.status().as_u16();
        if (200..=299).contains(&status) {
            return resp.text().await.ok();
        }
        let retry_after = resp
            .headers()
            .get(reqwest::header::RETRY_AFTER)
            .and_then(|v| v.to_str().ok())
            .map(|s| s.to_string());
        if let Some(delay) =
            retry_delay_for_status(status, retry_after.as_deref(), attempt, MAX_RETRIES)
        {
            tokio::time::sleep(delay).await;
            continue;
        }
        return None;
    }
    None
}

/// Fetches and parses JSON, writing to `cache` only when HTTP status is 2xx,
/// the payload has no API `"error"` field, and `serde_json::from_str::<T>` succeeds.
pub async fn fetch_cached_json_with<T, F, Fut>(
    cache: &crate::cache::LookupCache,
    cache_key: &str,
    bypass_cache: bool,
    fetch: F,
) -> Option<T>
where
    T: serde::de::DeserializeOwned,
    F: FnOnce() -> Fut,
    Fut: std::future::Future<Output = Option<String>>,
{
    if !bypass_cache {
        if let Some(hit) = cache.get(cache_key) {
            if !response_has_api_error(&hit) {
                if let Ok(decoded) = serde_json::from_str::<T>(&hit) {
                    return Some(decoded);
                }
            }
        }
    }
    let body = fetch().await?;
    if response_has_api_error(&body) {
        return None;
    }
    let decoded = serde_json::from_str::<T>(&body).ok()?;
    cache.set(cache_key, &body);
    Some(decoded)
}

pub async fn fetch_cached_json<T: serde::de::DeserializeOwned>(
    client: &Client,
    url: &str,
    cache_key: &str,
    bypass_cache: bool,
) -> Option<T> {
    fetch_cached_json_with(crate::cache::shared(), cache_key, bypass_cache, || {
        fetch_text_with_retry(client, url)
    })
    .await
}

async fn fetch_itunes_tracks(
    term: &str,
    country: &str,
    query: &ParsedTrackQuery,
    track_duration: f64,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    let cache_key = crate::cache::make_key("itunes", "song-search", &[country, term, "10"]);
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=song&country={}&limit=10",
        urlencoding::encode(term),
        country
    );
    let Some(decoded) =
        fetch_cached_json::<ITunesResponse>(&HTTP_CLIENT, &url, &cache_key, bypass_cache).await
    else {
        return Vec::new();
    };
    decoded
        .results
        .into_iter()
        .filter_map(|item| {
            let title = item.track_name?;
            if title.is_empty() {
                return None;
            }
            let mut meta = AudioMetadata::default();
            meta.title = title;
            meta.artist = item.artist_name.unwrap_or_default();
            meta.album = item.collection_name.clone().unwrap_or_default();
            meta.album_artist = item
                .collection_artist_name
                .clone()
                .unwrap_or_else(|| meta.artist.clone());
            meta.genre = item.primary_genre_name.unwrap_or_default();
            if let Some(d) = item.release_date {
                meta.year = extract_year(&d);
            }
            if let Some(n) = item.track_number {
                if n > 0 {
                    meta.track_number = n.to_string();
                }
            }
            if let Some(t) = item.track_count {
                if t > 0 {
                    meta.track_total = t.to_string();
                }
            }
            if let Some(d) = item.disc_number {
                if d > 0 {
                    meta.disc_number = d.to_string();
                }
            }
            if let Some(dt) = item.disc_count {
                if dt > 0 {
                    meta.disc_total = dt.to_string();
                }
            }
            let thumb = item
                .artwork_url_100
                .as_ref()
                .map(|s| s.replace("100x100bb", "300x300bb"));
            let hd = item
                .artwork_url_100
                .as_ref()
                .map(|s| s.replace("100x100bb", "1000x1000bb"));
            let is_comp = meta.album.to_lowercase().contains("various")
                || meta.album_artist.to_lowercase().contains("various");
            let mut cand = SearchCandidate {
                id: format!("itunes-{}", item.track_id.unwrap_or(0)),
                source: "iTunes".into(),
                metadata: meta,
                artwork_url: hd,
                thumbnail_url: thumb,
                duration: item.track_time_millis.map(|ms| ms as f64 / 1000.0),
                score: 0.0,
                release_id: item.collection_id.map(|id| id.to_string()),
                is_compilation: is_comp,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            Some(cand)
        })
        .collect()
}

async fn search_deezer(
    query: &ParsedTrackQuery,
    track_duration: f64,
    include_album_in_term: bool,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    let q = if include_album_in_term
        && !query.artist.is_empty()
        && !query.title.is_empty()
        && !query.album_hint.is_empty()
    {
        format!(
            "artist:\"{}\" track:\"{}\" album:\"{}\"",
            query.artist, query.title, query.album_hint
        )
    } else if !query.artist.is_empty() && !query.title.is_empty() {
        format!("artist:\"{}\" track:\"{}\"", query.artist, query.title)
    } else if include_album_in_term {
        query.search_query_with_album()
    } else {
        query.search_query()
    };
    if q.is_empty() {
        return Vec::new();
    }
    let mut results = fetch_deezer_tracks(&q, query, track_duration, bypass_cache).await;
    if results.is_empty() && !query.artist.is_empty() {
        let broad = if include_album_in_term {
            query.search_query_with_album()
        } else {
            query.search_query()
        };
        results = fetch_deezer_tracks(&broad, query, track_duration, bypass_cache).await;
    }
    results
}

async fn fetch_deezer_tracks(
    q: &str,
    query: &ParsedTrackQuery,
    track_duration: f64,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    let cache_key = crate::cache::make_key("deezer", "track-search", &[q, "10"]);
    let url = format!(
        "https://api.deezer.com/search?q={}&limit=10",
        urlencoding::encode(q)
    );
    let Some(decoded) =
        fetch_cached_json::<DeezerSearchResponse>(&HTTP_CLIENT, &url, &cache_key, bypass_cache)
            .await
    else {
        return Vec::new();
    };
    decoded
        .data
        .into_iter()
        .filter(|i| !i.title.is_empty())
        .map(|item| {
            let mut meta = AudioMetadata::default();
            meta.title = item.title;
            meta.artist = item.artist.as_ref().map(|a| a.name.clone()).unwrap_or_default();
            meta.album = item.album.as_ref().map(|a| a.title.clone()).unwrap_or_default();
            meta.album_artist = meta.artist.clone();
            if let Some(p) = item.track_position {
                if p > 0 {
                    meta.track_number = p.to_string();
                }
            }
            if let Some(d) = item.disk_number {
                if d > 0 {
                    meta.disc_number = d.to_string();
                }
            }
            if let Some(b) = item.bpm {
                if b > 0.0 {
                    meta.bpm = (b.round() as u32).to_string();
                }
            }
            if let Some(isrc) = item.isrc {
                meta.isrc = isrc;
            }
            let hd = item.album.as_ref().and_then(|a| {
                a.cover_xl
                    .clone()
                    .or_else(|| a.cover_big.clone())
                    .or_else(|| a.cover_medium.clone())
            });
            let thumb = item
                .album
                .as_ref()
                .and_then(|a| a.cover_medium.clone().or_else(|| a.cover_big.clone()));
            let is_comp = meta.album.to_lowercase().contains("various");
            let mut cand = SearchCandidate {
                id: format!("deezer-{}", item.id),
                source: "Deezer".into(),
                metadata: meta,
                artwork_url: hd,
                thumbnail_url: thumb,
                duration: item.duration.map(|d| d as f64),
                score: 0.0,
                release_id: item.album.map(|a| a.id.to_string()),
                is_compilation: is_comp,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            cand
        })
        .collect()
}

async fn enrich_deezer(
    meta: &mut AudioMetadata,
    track_id: &str,
    album_id: Option<&str>,
    bypass_cache: bool,
) {
    let num_id = track_id.trim_start_matches("deezer-");
    let track_url = format!("https://api.deezer.com/track/{}", num_id);
    let track_key = crate::cache::make_key("deezer", "track-detail", &[num_id]);
    if let Some(detail) =
        fetch_cached_json::<DeezerTrackDetail>(&HTTP_CLIENT, &track_url, &track_key, bypass_cache).await
    {
        if meta.year.is_empty() {
            if let Some(r) = detail.release_date {
                meta.year = extract_year(&r);
            }
        }
        if meta.bpm.is_empty() {
            if let Some(b) = detail.bpm {
                if b > 0.0 {
                    meta.bpm = (b.round() as u32).to_string();
                }
            }
        }
        if meta.track_number.is_empty() {
            if let Some(p) = detail.track_position {
                if p > 0 {
                    meta.track_number = p.to_string();
                }
            }
        }
    }
    if let Some(alb_id) = album_id {
        let alb_url = format!("https://api.deezer.com/album/{}", alb_id);
        let alb_key = crate::cache::make_key("deezer", "album-detail", &[alb_id]);
        if let Some(alb) =
            fetch_cached_json::<DeezerAlbumDetail>(&HTTP_CLIENT, &alb_url, &alb_key, bypass_cache).await
        {
            if meta.year.is_empty() {
                if let Some(r) = alb.release_date {
                    meta.year = extract_year(&r);
                }
            }
            if meta.track_total.is_empty() {
                if let Some(nb) = alb.nb_tracks {
                    if nb > 0 {
                        meta.track_total = nb.to_string();
                    }
                }
            }
            if meta.genre.is_empty() {
                if let Some(g) = alb.genres.and_then(|w| w.data.into_iter().next()) {
                    meta.genre = g.name;
                }
            }
        }
    }
}

async fn search_musicbrainz(
    query: &ParsedTrackQuery,
    track_duration: f64,
    bypass_cache: bool,
) -> Vec<SearchCandidate> {
    if query.search_query().is_empty() {
        return Vec::new();
    }

    let lucene = if !query.artist.is_empty() && !query.title.is_empty() {
        format!(
            "recording:\"{}\" AND artist:\"{}\"",
            query.title.replace('"', ""),
            query.artist.replace('"', "")
        )
    } else {
        query.search_query()
    };

    let cache_key = crate::cache::make_key("musicbrainz", "recording-search", &[&lucene, "6"]);
    let url = format!(
        "https://musicbrainz.org/ws/2/recording/?query={}&fmt=json&limit=6",
        urlencoding::encode(&lucene)
    );
    let Some(decoded) =
        fetch_cached_json_with::<MBResponse, _, _>(
            crate::cache::shared(),
            &cache_key,
            bypass_cache,
            || async {
                {
                    let mut last = MB_RATE_LIMIT.lock().await;
                    let elapsed = last.elapsed();
                    let min_gap = Duration::from_millis(1050);
                    if elapsed < min_gap {
                        tokio::time::sleep(min_gap - elapsed).await;
                    }
                    *last = Instant::now();
                }
                fetch_text_with_retry(&HTTP_CLIENT, &url).await
            },
        )
        .await
    else {
        return Vec::new();
    };

    decoded
        .recordings
        .into_iter()
        .map(|rec| {
            let mut meta = AudioMetadata::default();
            meta.title = rec.title;
            meta.artist = rec
                .artist_credit
                .unwrap_or_default()
                .into_iter()
                .map(|c| {
                    let n = c
                        .name
                        .or_else(|| c.artist.map(|a| a.name))
                        .unwrap_or_default();
                    let j = c.joinphrase.unwrap_or_default();
                    format!("{}{}", n, j)
                })
                .collect::<String>();

            let release = rec
                .releases
                .as_ref()
                .and_then(|rs| rs.iter().find(|r| r.status.as_deref() == Some("Official")))
                .or_else(|| rec.releases.as_ref().and_then(|rs| rs.first()));

            if let Some(rel) = release {
                meta.album = rel.title.clone().unwrap_or_default();
                meta.album_artist = meta.artist.clone();
                if let Some(d) = rel.date.as_ref().or(rec.first_release_date.as_ref()) {
                    meta.year = extract_year(d);
                }
                if let Some(m) = rel.media.as_ref().and_then(|ms| ms.first()) {
                    if let Some(cnt) = m.track_count {
                        if cnt > 0 {
                            meta.track_total = cnt.to_string();
                        }
                    }
                    if let Some(num) = m
                        .track
                        .as_ref()
                        .and_then(|ts| ts.first())
                        .and_then(|t| t.number.clone())
                    {
                        meta.track_number = num;
                    }
                }
            }
            if let Some(top_tag) = rec
                .tags
                .unwrap_or_default()
                .into_iter()
                .max_by_key(|t| t.count.unwrap_or(0))
            {
                meta.genre = capitalize_first(&top_tag.name.unwrap_or_default());
            }

            let caa = release.map(|r| format!("https://coverartarchive.org/release/{}/front-500", r.id));
            let mut cand = SearchCandidate {
                id: format!("mb-{}", rec.id),
                source: "MusicBrainz".into(),
                metadata: meta,
                artwork_url: caa.clone(),
                thumbnail_url: caa,
                duration: rec.length.map(|ms| ms as f64 / 1000.0),
                score: 0.0,
                release_id: release.map(|r| r.id.clone()),
                is_compilation: false,
            };
            cand.score = score_candidate(&cand, query, track_duration);
            cand
        })
        .collect()
}

fn capitalize_first(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        None => String::new(),
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
    }
}

pub async fn build_enriched_metadata(
    best: &SearchCandidate,
    all_candidates: &[SearchCandidate],
    fetch_art: bool,
    bypass_cache: bool,
) -> AudioMetadata {
    let mut meta = best.metadata.clone();

    for alt in all_candidates {
        if alt.id == best.id || alt.score < best.score - 0.12 {
            continue;
        }
        if meta.year.is_empty() && !alt.metadata.year.is_empty() {
            meta.year = alt.metadata.year.clone();
        }
        if meta.genre.is_empty() && !alt.metadata.genre.is_empty() {
            meta.genre = alt.metadata.genre.clone();
        }
        if meta.bpm.is_empty() && !alt.metadata.bpm.is_empty() {
            meta.bpm = alt.metadata.bpm.clone();
        }
        if meta.isrc.is_empty() && !alt.metadata.isrc.is_empty() {
            meta.isrc = alt.metadata.isrc.clone();
        }
        if meta.track_number.is_empty() && !alt.metadata.track_number.is_empty() {
            meta.track_number = alt.metadata.track_number.clone();
        }
        if meta.track_total.is_empty() && !alt.metadata.track_total.is_empty() {
            meta.track_total = alt.metadata.track_total.clone();
        }
        if meta.album_artist.is_empty() && !alt.metadata.album_artist.is_empty() {
            meta.album_artist = alt.metadata.album_artist.clone();
        }
        if meta.label.is_empty() && !alt.metadata.label.is_empty() {
            meta.label = alt.metadata.label.clone();
        }
        if meta.catalog_number.is_empty() && !alt.metadata.catalog_number.is_empty() {
            meta.catalog_number = alt.metadata.catalog_number.clone();
        }
    }

    if best.source == "Deezer"
        && (meta.year.is_empty() || meta.genre.is_empty() || meta.bpm.is_empty())
    {
        enrich_deezer(&mut meta, &best.id, best.release_id.as_deref(), bypass_cache).await;
    }

    if fetch_art {
        let mut urls: Vec<String> = Vec::new();
        if let Some(u) = &best.artwork_url {
            urls.push(u.clone());
        }
        for c in all_candidates {
            if let Some(u) = &c.artwork_url {
                if !urls.contains(u) {
                    urls.push(u.clone());
                }
            }
        }
        for u in urls {
            if let Some(art) = fetch_artwork(&u).await {
                meta.artwork = Some(art);
                break;
            }
        }
    }

    meta
}

pub async fn lookup_single(
    input: LookupTrackInput,
    options: Arc<AutoTagOptions>,
) -> TrackLookupResult {
    let query = extract_query(&input);
    let has_empty_text_tags =
        input.current.title.trim().is_empty() && input.current.artist.trim().is_empty();

    let stages = fallback_queries(&query);
    let mut all: Vec<SearchCandidate> = Vec::new();

    for (stage_idx, stage_q) in stages.iter().enumerate() {
        let is_title_only_fallback = stage_q.artist.is_empty() && !query.artist.is_empty();
        if is_title_only_fallback && !all.is_empty() {
            continue;
        }
        let include_album = stage_idx == 0 && !stage_q.album_hint.is_empty();
        let (itunes_res, deezer_res) = tokio::join!(
            async {
                if options.use_itunes {
                    search_itunes(stage_q, input.duration, include_album, options.bypass_cache).await
                } else {
                    Vec::new()
                }
            },
            async {
                if options.use_deezer {
                    search_deezer(stage_q, input.duration, include_album, options.bypass_cache).await
                } else {
                    Vec::new()
                }
            }
        );

        for mut c in itunes_res.into_iter().chain(deezer_res.into_iter()) {
            let orig_score = score_candidate(&c, &query, input.duration);
            if orig_score > c.score {
                c.score = orig_score;
            }
            all.push(c);
        }
        all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));

        if all.first().map(|c| c.score).unwrap_or(0.0) >= 0.68 {
            break;
        }
    }

    let top_after_primary = all.first().map(|c| c.score).unwrap_or(0.0);
    if options.use_discogs && !options.discogs_token.trim().is_empty() && top_after_primary < 0.82 {
        let clean_q = stages.last().unwrap_or(&query);
        let dg = crate::providers::search_discogs_track(
            clean_q,
            input.duration,
            &options.discogs_token,
            options.bypass_cache,
        )
        .await;
        all.extend(dg);
        all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));
    }

    let top_score = all.first().map(|c| c.score).unwrap_or(0.0);
    if options.use_musicbrainz_fallback && top_score < 0.72 {
        let mb_q = stages.last().unwrap_or(&query);
        let mb = search_musicbrainz(mb_q, input.duration, options.bypass_cache).await;
        all.extend(mb);
        all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));
    }

    let score_before_fp = all.first().map(|c| c.score).unwrap_or(0.0);
    if options.use_acoustid
        && !options.acoustid_api_key.trim().is_empty()
        && (has_empty_text_tags || score_before_fp < options.minimum_confidence)
    {
        if let crate::providers::AcoustIdOutcome::Matched(fp_hits) =
            crate::providers::lookup_acoustid_track(
                &input.path,
                input.duration,
                &query,
                &options.acoustid_api_key,
                None,
                options.bypass_cache,
            )
            .await
        {
            all.extend(fp_hits);
            all.sort_by(|a, b| b.score.partial_cmp(&a.score).unwrap_or(std::cmp::Ordering::Equal));
        }
    }

    if all.is_empty() && query.search_query().is_empty() {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: Vec::new(),
            enriched_metadata: None,
            error_message: Some("Not enough data to search".into()),
        };
    }

    let mut seen = HashSet::new();
    let mut deduped = Vec::new();
    for c in all {
        let key = format!(
            "{}|{}|{}|{}",
            normalize_for_match(&c.metadata.artist),
            normalize_for_match(&c.metadata.title),
            album_consensus_key(&c.metadata.album),
            c.source
        );
        if seen.insert(key) {
            deduped.push(c);
            if deduped.len() >= 8 {
                break;
            }
        }
    }

    let Some(best) = deduped.first().cloned() else {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: deduped,
            enriched_metadata: None,
            error_message: None,
        };
    };

    if best.score < options.minimum_confidence {
        return TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: deduped,
            enriched_metadata: None,
            error_message: None,
        };
    }

    let enriched = build_enriched_metadata(&best, &deduped, options.fetch_artwork, options.bypass_cache).await;
    TrackLookupResult {
        track_id: input.id,
        best_candidate: Some(best),
        all_candidates: deduped,
        enriched_metadata: Some(enriched),
        error_message: None,
    }
}

pub async fn lookup_fingerprint(
    input: LookupTrackInput,
    options: Arc<AutoTagOptions>,
) -> TrackLookupResult {
    let query = extract_query(&input);
    let outcome = crate::providers::lookup_acoustid_track(
        &input.path,
        input.duration,
        &query,
        &options.acoustid_api_key,
        None,
        options.bypass_cache,
    )
    .await;

    match outcome {
        crate::providers::AcoustIdOutcome::MissingApiKey => TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: Vec::new(),
            enriched_metadata: None,
            error_message: Some("AcoustID API Key is not configured in Settings".into()),
        },
        crate::providers::AcoustIdOutcome::FpcalcNotFound => TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: Vec::new(),
            enriched_metadata: None,
            error_message: Some(
                "fpcalc not found. Download Chromaprint from acoustid.org/chromaprint and add fpcalc to PATH".into(),
            ),
        },
        crate::providers::AcoustIdOutcome::Failed(msg) => TrackLookupResult {
            track_id: input.id,
            best_candidate: None,
            all_candidates: Vec::new(),
            enriched_metadata: None,
            error_message: Some(msg),
        },
        crate::providers::AcoustIdOutcome::Matched(candidates) => {
            let mut seen = HashSet::new();
            let mut deduped = Vec::new();
            for c in candidates {
                let key = format!(
                    "{}|{}|{}|{}",
                    normalize_for_match(&c.metadata.artist),
                    normalize_for_match(&c.metadata.title),
                    normalize_for_match(&c.metadata.album),
                    c.source
                );
                if seen.insert(key) {
                    deduped.push(c);
                    if deduped.len() >= 8 {
                        break;
                    }
                }
            }
            let Some(best) = deduped.first().cloned() else {
                return TrackLookupResult {
                    track_id: input.id,
                    best_candidate: None,
                    all_candidates: deduped,
                    enriched_metadata: None,
                    error_message: None,
                };
            };
            if best.score < options.minimum_confidence {
                return TrackLookupResult {
                    track_id: input.id,
                    best_candidate: None,
                    all_candidates: deduped,
                    enriched_metadata: None,
                    error_message: None,
                };
            }
            let enriched = build_enriched_metadata(&best, &deduped, options.fetch_artwork, options.bypass_cache).await;
            TrackLookupResult {
                track_id: input.id,
                best_candidate: Some(best),
                all_candidates: deduped,
                enriched_metadata: Some(enriched),
                error_message: None,
            }
        }
    }
}

#[derive(Default)]
struct AlbumGroupStats {
    win_count: usize,
    non_compilation_wins: usize,
    score_sum: f64,
    folder_candidate_track_count: usize,
    display_counts: HashMap<String, (usize, f64)>,
}

/// Post-processes batch lookup results grouped by parent directory so tracks in an album folder
/// converge on the dominant album release and share the same cover art, while preserving all
/// alternative candidates for 1-click switching.
/// Returns indices of modified results.
pub async fn apply_album_consensus(
    inputs: &[LookupTrackInput],
    results: &mut [TrackLookupResult],
    options: &AutoTagOptions,
    allow_network: bool,
) -> Vec<usize> {
    if results.len() < 2 {
        return Vec::new();
    }

    let input_by_id: HashMap<&str, &LookupTrackInput> =
        inputs.iter().map(|i| (i.id.as_str(), i)).collect();

    let mut groups_by_dir: HashMap<String, (String, Vec<usize>)> = HashMap::new();
    for (idx, res) in results.iter().enumerate() {
        let Some(inp) = input_by_id.get(res.track_id.as_str()) else {
            continue;
        };
        let dir_key = album_group_key(&inp.path);
        let raw_dir = album_group_dir(&inp.path);
        groups_by_dir
            .entry(dir_key)
            .or_insert_with(|| (raw_dir, Vec::new()))
            .1
            .push(idx);
    }

    let min_acceptable_score = (options.minimum_confidence - 0.15).max(0.30);
    let mut changed_indices = Vec::new();

    for (_dir_key, (raw_dir, group_indices)) in groups_by_dir {
        if group_indices.len() < 2 {
            continue;
        }

        let folder_album_hint = extract_folder_album_hint_from_dir(&raw_dir);
        let mut stats_by_norm: HashMap<String, AlbumGroupStats> = HashMap::new();

        for &idx in &group_indices {
            let res = &results[idx];
            if let Some(best) = &res.best_candidate {
                let key = album_consensus_key(&best.metadata.album);
                if !key.is_empty() {
                    let st = stats_by_norm.entry(key).or_default();
                    st.win_count += 1;
                    if !best.is_compilation {
                        st.non_compilation_wins += 1;
                    }
                    st.score_sum += best.score;
                    let entry = st
                        .display_counts
                        .entry(best.metadata.album.clone())
                        .or_insert((0, 0.0));
                    entry.0 += 1;
                    entry.1 = entry.1.max(best.score);
                }
            }

            if !folder_album_hint.is_empty() {
                let mut seen_keys = HashSet::new();
                for cand in &res.all_candidates {
                    if cand.score < min_acceptable_score {
                        continue;
                    }
                    let key = album_consensus_key(&cand.metadata.album);
                    if key.is_empty() {
                        continue;
                    }
                    if !are_album_editions_compatible(&cand.metadata.album, &folder_album_hint) {
                        continue;
                    }
                    if string_similarity(&cand.metadata.album, &folder_album_hint) >= 0.78
                        && seen_keys.insert(key.clone())
                    {
                        let st = stats_by_norm.entry(key).or_default();
                        st.folder_candidate_track_count += 1;
                        let entry = st
                            .display_counts
                            .entry(cand.metadata.album.clone())
                            .or_insert((0, 0.0));
                        entry.0 += 1;
                        entry.1 = entry.1.max(cand.score);
                    }
                }
            }
        }

        if stats_by_norm.is_empty() {
            continue;
        }

        let mut ranked_winners: Vec<(&String, &AlbumGroupStats)> = stats_by_norm
            .iter()
            .filter(|(_, st)| st.win_count > 0)
            .collect();
        ranked_winners.sort_by(|a, b| {
            b.1.win_count
                .cmp(&a.1.win_count)
                .then_with(|| b.1.non_compilation_wins.cmp(&a.1.non_compilation_wins))
                .then_with(|| {
                    b.1.score_sum
                        .partial_cmp(&a.1.score_sum)
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
        });

        let mut consensus_norm: Option<String> = None;

        // 1. Check folder-name matching album (at least 2 tracks in folder have it as a viable candidate)
        if !folder_album_hint.is_empty() {
            let mut folder_matches: Vec<(&String, &AlbumGroupStats)> = stats_by_norm
                .iter()
                .filter(|(_, st)| st.folder_candidate_track_count >= 2)
                .collect();
            folder_matches.sort_by(|a, b| {
                b.1.win_count
                    .cmp(&a.1.win_count)
                    .then_with(|| {
                        b.1.folder_candidate_track_count
                            .cmp(&a.1.folder_candidate_track_count)
                    })
                    .then_with(|| {
                        b.1.score_sum
                            .partial_cmp(&a.1.score_sum)
                            .unwrap_or(std::cmp::Ordering::Equal)
                    })
            });

            if let Some((top_key, top_st)) = folder_matches.first() {
                let top_other_wins = ranked_winners
                    .iter()
                    .find(|(k, _)| *k != *top_key)
                    .map(|(_, st)| st.win_count)
                    .unwrap_or(0);
                if top_st.win_count >= 1 || top_other_wins * 2 <= group_indices.len() {
                    consensus_norm = Some((*top_key).clone());
                }
            }
        }

        // 2. Otherwise require plurality winner: >= 2 tracks AND >= 40% of folder AND strict plurality
        if consensus_norm.is_none() {
            if let Some((top_key, top_st)) = ranked_winners.first() {
                let meets_min = top_st.win_count >= 2;
                let meets_ratio = top_st.win_count * 5 >= group_indices.len() * 2;
                let second_wins = ranked_winners
                    .get(1)
                    .map(|(_, st)| st.win_count)
                    .unwrap_or(0);
                if meets_min && meets_ratio && top_st.win_count > second_wins {
                    consensus_norm = Some((*top_key).clone());
                }
            }
        }

        let Some(chosen_norm) = consensus_norm else {
            continue;
        };

        let consensus_display_album = stats_by_norm
            .get(&chosen_norm)
            .and_then(|st| {
                st.display_counts
                    .iter()
                    .max_by(|a, b| {
                        a.1 .0
                            .cmp(&b.1 .0)
                            .then_with(|| {
                                a.1 .1
                                    .partial_cmp(&b.1 .1)
                                    .unwrap_or(std::cmp::Ordering::Equal)
                            })
                    })
                    .map(|(k, _)| k.clone())
            })
            .unwrap_or_default();

        let is_album_match = |album: &str| -> bool {
            let key = album_consensus_key(album);
            if !key.is_empty() && key == chosen_norm {
                return true;
            }
            !album.is_empty()
                && !consensus_display_album.is_empty()
                && are_album_editions_compatible(album, &consensus_display_album)
                && string_similarity(album, &consensus_display_album) >= 0.85
        };

        let mut artwork_votes: HashMap<String, (ArtworkPayload, usize, f64)> = HashMap::new();
        let mut artwork_url_votes: HashMap<String, (usize, f64)> = HashMap::new();
        let mut year_votes: HashMap<String, usize> = HashMap::new();
        let mut album_artist_votes: HashMap<String, usize> = HashMap::new();

        for &idx in &group_indices {
            let res = &results[idx];
            if let Some(best) = &res.best_candidate {
                if is_album_match(&best.metadata.album) {
                    if let Some(art) = res.enriched_metadata.as_ref().and_then(|m| m.artwork.as_ref()) {
                        let entry = artwork_votes
                            .entry(art.content_hash.clone())
                            .or_insert_with(|| (art.clone(), 0, 0.0));
                        entry.1 += 1;
                        entry.2 = entry.2.max(best.score);
                    }
                    if let Some(url) = &best.artwork_url {
                        let entry = artwork_url_votes.entry(url.clone()).or_insert((0, 0.0));
                        entry.0 += 1;
                        entry.1 = entry.1.max(best.score);
                    }
                    let y = res
                        .enriched_metadata
                        .as_ref()
                        .filter(|m| !m.year.is_empty())
                        .map(|m| m.year.as_str())
                        .unwrap_or(best.metadata.year.as_str());
                    if !y.is_empty() {
                        *year_votes.entry(y.to_string()).or_insert(0) += 1;
                    }
                    let aa = res
                        .enriched_metadata
                        .as_ref()
                        .filter(|m| !m.album_artist.is_empty())
                        .map(|m| m.album_artist.as_str())
                        .unwrap_or(best.metadata.album_artist.as_str());
                    if !aa.is_empty() {
                        *album_artist_votes.entry(aa.to_string()).or_insert(0) += 1;
                    }
                }
            }
        }

        if artwork_url_votes.is_empty() {
            for &idx in &group_indices {
                for cand in &results[idx].all_candidates {
                    if cand.score >= min_acceptable_score && is_album_match(&cand.metadata.album) {
                        if let Some(url) = &cand.artwork_url {
                            let entry = artwork_url_votes.entry(url.clone()).or_insert((0, 0.0));
                            entry.0 += 1;
                            entry.1 = entry.1.max(cand.score);
                        }
                        if !cand.metadata.year.is_empty() {
                            *year_votes.entry(cand.metadata.year.clone()).or_insert(0) += 1;
                        }
                        if !cand.metadata.album_artist.is_empty() {
                            *album_artist_votes
                                .entry(cand.metadata.album_artist.clone())
                                .or_insert(0) += 1;
                        }
                    }
                }
            }
        }

        let mut consensus_artwork: Option<ArtworkPayload> = artwork_votes
            .into_values()
            .max_by(|a, b| {
                a.1.cmp(&b.1).then_with(|| {
                    a.2.partial_cmp(&b.2)
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
            })
            .map(|(art, _, _)| art);

        let consensus_artwork_url: Option<String> = artwork_url_votes
            .into_iter()
            .max_by(|a, b| {
                a.1 .0.cmp(&b.1 .0).then_with(|| {
                    a.1 .1
                        .partial_cmp(&b.1 .1)
                        .unwrap_or(std::cmp::Ordering::Equal)
                })
            })
            .map(|(url, _)| url);

        let consensus_year = year_votes
            .into_iter()
            .max_by_key(|(_, c)| *c)
            .map(|(y, _)| y)
            .unwrap_or_default();
        let consensus_album_artist = album_artist_votes
            .into_iter()
            .max_by_key(|(_, c)| *c)
            .map(|(aa, _)| aa)
            .unwrap_or_default();

        if options.fetch_artwork && consensus_artwork.is_none() && allow_network {
            if let Some(url) = &consensus_artwork_url {
                consensus_artwork = fetch_artwork(url).await;
            }
        }

        let matches_consensus = |cand: &SearchCandidate| -> bool {
            if is_album_match(&cand.metadata.album) {
                return true;
            }
            if !consensus_display_album.is_empty()
                && !are_album_editions_compatible(&cand.metadata.album, &consensus_display_album)
            {
                return false;
            }
            if let (Some(c_url), Some(cand_url)) = (&consensus_artwork_url, &cand.artwork_url) {
                if c_url == cand_url {
                    return true;
                }
            }
            false
        };

        for &idx in &group_indices {
            let already_aligned = results[idx]
                .best_candidate
                .as_ref()
                .map(|b| matches_consensus(b))
                .unwrap_or(false);

            if already_aligned {
                let mut did_modify = false;
                if let Some(meta) = results[idx].enriched_metadata.as_mut() {
                    if options.fetch_artwork {
                        if let Some(shared_art) = &consensus_artwork {
                            if meta.artwork.as_ref() != Some(shared_art) {
                                meta.artwork = Some(shared_art.clone());
                                did_modify = true;
                            }
                        }
                    }
                    if !consensus_display_album.is_empty()
                        && album_consensus_key(&meta.album) == chosen_norm
                        && meta.album != consensus_display_album
                    {
                        meta.album = consensus_display_album.clone();
                        did_modify = true;
                    }
                }
                if did_modify {
                    changed_indices.push(idx);
                }
                continue;
            }

            // Outlier track: find best matching candidate in its candidate list
            let chosen_cand_idx = results[idx]
                .all_candidates
                .iter()
                .enumerate()
                .filter(|(_, c)| c.score >= min_acceptable_score && matches_consensus(c))
                .max_by(|(_, lhs), (_, rhs)| {
                    let lhs_art = consensus_artwork_url.is_some()
                        && lhs.artwork_url == consensus_artwork_url;
                    let rhs_art = consensus_artwork_url.is_some()
                        && rhs.artwork_url == consensus_artwork_url;
                    lhs_art.cmp(&rhs_art).then_with(|| {
                        lhs.score
                            .partial_cmp(&rhs.score)
                            .unwrap_or(std::cmp::Ordering::Equal)
                    })
                })
                .map(|(i, _)| i);

            let Some(cand_idx) = chosen_cand_idx else {
                continue;
            };

            // Promote matching candidate to #1 without deleting any other candidates
            let promoted = results[idx].all_candidates.remove(cand_idx);
            results[idx].all_candidates.insert(0, promoted.clone());

            let mut meta = promoted.metadata.clone();
            for alt in &results[idx].all_candidates {
                if alt.id == promoted.id || alt.score < promoted.score - 0.12 {
                    continue;
                }
                if meta.year.is_empty() && !alt.metadata.year.is_empty() {
                    meta.year = alt.metadata.year.clone();
                }
                if meta.genre.is_empty() && !alt.metadata.genre.is_empty() {
                    meta.genre = alt.metadata.genre.clone();
                }
                if meta.bpm.is_empty() && !alt.metadata.bpm.is_empty() {
                    meta.bpm = alt.metadata.bpm.clone();
                }
                if meta.isrc.is_empty() && !alt.metadata.isrc.is_empty() {
                    meta.isrc = alt.metadata.isrc.clone();
                }
                if meta.track_number.is_empty() && !alt.metadata.track_number.is_empty() {
                    meta.track_number = alt.metadata.track_number.clone();
                }
                if meta.track_total.is_empty() && !alt.metadata.track_total.is_empty() {
                    meta.track_total = alt.metadata.track_total.clone();
                }
                if meta.album_artist.is_empty() && !alt.metadata.album_artist.is_empty() {
                    meta.album_artist = alt.metadata.album_artist.clone();
                }
                if meta.label.is_empty() && !alt.metadata.label.is_empty() {
                    meta.label = alt.metadata.label.clone();
                }
                if meta.catalog_number.is_empty() && !alt.metadata.catalog_number.is_empty() {
                    meta.catalog_number = alt.metadata.catalog_number.clone();
                }
            }

            if allow_network
                && promoted.source == "Deezer"
                && (meta.year.is_empty() || meta.genre.is_empty() || meta.bpm.is_empty())
            {
                enrich_deezer(&mut meta, &promoted.id, promoted.release_id.as_deref(), options.bypass_cache).await;
            }

            if !consensus_display_album.is_empty()
                && (meta.album.is_empty() || album_consensus_key(&meta.album) == chosen_norm)
            {
                meta.album = consensus_display_album.clone();
            }
            if meta.year.is_empty() && !consensus_year.is_empty() {
                meta.year = consensus_year.clone();
            }
            if meta.album_artist.is_empty() && !consensus_album_artist.is_empty() {
                meta.album_artist = consensus_album_artist.clone();
            }

            if options.fetch_artwork {
                if let Some(shared_art) = &consensus_artwork {
                    meta.artwork = Some(shared_art.clone());
                } else if allow_network {
                    let mut urls: Vec<String> = Vec::new();
                    if let Some(u) = &promoted.artwork_url {
                        urls.push(u.clone());
                    }
                    for c in &results[idx].all_candidates {
                        if let Some(u) = &c.artwork_url {
                            if !urls.contains(u) {
                                urls.push(u.clone());
                            }
                        }
                    }
                    for u in urls {
                        if let Some(art) = fetch_artwork(&u).await {
                            meta.artwork = Some(art);
                            break;
                        }
                    }
                }
            }

            results[idx].best_candidate = Some(promoted);
            results[idx].enriched_metadata = Some(meta);
            results[idx].error_message = None;
            changed_indices.push(idx);
        }
    }

    changed_indices
}

pub async fn search_cover_gallery(query: &str) -> Vec<CoverArtOption> {
    let q = query.trim();
    if q.is_empty() {
        return Vec::new();
    }
    let (it, dz) = tokio::join!(fetch_itunes_albums(q), fetch_deezer_albums(q));
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for item in it.into_iter().chain(dz.into_iter()) {
        if seen.insert(item.full_res_url.clone()) {
            out.push(item);
        }
    }
    out
}

async fn fetch_itunes_albums(term: &str) -> Vec<CoverArtOption> {
    let url = format!(
        "https://itunes.apple.com/search?term={}&media=music&entity=album&limit=12",
        urlencoding::encode(term)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<ITunesResponse>().await else {
        return Vec::new();
    };
    decoded
        .results
        .into_iter()
        .filter_map(|item| {
            let raw = item.artwork_url_100?;
            Some(CoverArtOption {
                id: format!("itunes-alb-{}", item.collection_id.unwrap_or(0)),
                source: "iTunes".into(),
                title: item.collection_name.unwrap_or_else(|| "Album".into()),
                subtitle: item.artist_name.unwrap_or_default(),
                thumbnail_url: raw.replace("100x100bb", "300x300bb"),
                full_res_url: raw.replace("100x100bb", "1200x1200bb"),
            })
        })
        .collect()
}

async fn fetch_deezer_albums(term: &str) -> Vec<CoverArtOption> {
    let url = format!(
        "https://api.deezer.com/search/album?q={}&limit=12",
        urlencoding::encode(term)
    );
    let Ok(resp) = HTTP_CLIENT.get(&url).send().await else {
        return Vec::new();
    };
    let Ok(decoded) = resp.json::<DeezerAlbumSearchResponse>().await else {
        return Vec::new();
    };
    decoded
        .data
        .into_iter()
        .filter_map(|item| {
            let thumb = item.cover_medium.or_else(|| item.cover_big.clone())?;
            let hd = item.cover_xl.or(item.cover_big).unwrap_or_else(|| thumb.clone());
            Some(CoverArtOption {
                id: format!("deezer-alb-{}", item.id),
                source: "Deezer".into(),
                title: item.title,
                subtitle: item.artist.map(|a| a.name).unwrap_or_default(),
                thumbnail_url: thumb,
                full_res_url: hd,
            })
        })
        .collect()
}

// --- DTOs ---

#[derive(Deserialize)]
struct ITunesResponse {
    results: Vec<ITunesItem>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ITunesItem {
    track_id: Option<i64>,
    collection_id: Option<i64>,
    track_name: Option<String>,
    artist_name: Option<String>,
    collection_name: Option<String>,
    collection_artist_name: Option<String>,
    primary_genre_name: Option<String>,
    release_date: Option<String>,
    track_number: Option<u32>,
    track_count: Option<u32>,
    disc_number: Option<u32>,
    disc_count: Option<u32>,
    track_time_millis: Option<u64>,
    artwork_url_100: Option<String>,
}

#[derive(Deserialize)]
struct DeezerSearchResponse {
    data: Vec<DeezerTrackItem>,
}

#[derive(Deserialize)]
struct DeezerTrackItem {
    id: i64,
    title: String,
    duration: Option<u64>,
    track_position: Option<u32>,
    disk_number: Option<u32>,
    bpm: Option<f64>,
    isrc: Option<String>,
    artist: Option<DeezerArtist>,
    album: Option<DeezerAlbum>,
}

#[derive(Deserialize)]
struct DeezerArtist {
    name: String,
}

#[derive(Deserialize)]
struct DeezerAlbum {
    id: i64,
    title: String,
    cover_medium: Option<String>,
    cover_big: Option<String>,
    cover_xl: Option<String>,
}

#[derive(Deserialize)]
struct DeezerTrackDetail {
    release_date: Option<String>,
    bpm: Option<f64>,
    track_position: Option<u32>,
}

#[derive(Deserialize)]
struct DeezerAlbumDetail {
    release_date: Option<String>,
    nb_tracks: Option<u32>,
    genres: Option<DeezerGenresWrapper>,
}

#[derive(Deserialize)]
struct DeezerGenresWrapper {
    data: Vec<DeezerGenreItem>,
}

#[derive(Deserialize)]
struct DeezerGenreItem {
    name: String,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchResponse {
    data: Vec<DeezerAlbumSearchItem>,
}

#[derive(Deserialize)]
struct DeezerAlbumSearchItem {
    id: i64,
    title: String,
    cover_medium: Option<String>,
    cover_big: Option<String>,
    cover_xl: Option<String>,
    artist: Option<DeezerArtist>,
}

#[derive(Deserialize)]
struct MBResponse {
    recordings: Vec<MBRecording>,
}

#[derive(Deserialize)]
struct MBRecording {
    id: String,
    title: String,
    length: Option<u64>,
    #[serde(rename = "first-release-date")]
    first_release_date: Option<String>,
    #[serde(rename = "artist-credit")]
    artist_credit: Option<Vec<MBArtistCredit>>,
    releases: Option<Vec<MBRelease>>,
    tags: Option<Vec<MBTag>>,
}

#[derive(Deserialize)]
struct MBArtistCredit {
    name: Option<String>,
    joinphrase: Option<String>,
    artist: Option<MBArtist>,
}

#[derive(Deserialize)]
struct MBArtist {
    name: String,
}

#[derive(Deserialize)]
struct MBRelease {
    id: String,
    title: Option<String>,
    status: Option<String>,
    date: Option<String>,
    media: Option<Vec<MBMedia>>,
}

#[derive(Deserialize)]
struct MBMedia {
    #[serde(rename = "track-count")]
    track_count: Option<u32>,
    track: Option<Vec<MBTrackNum>>,
}

#[derive(Deserialize)]
struct MBTrackNum {
    number: Option<String>,
}

#[derive(Deserialize)]
struct MBTag {
    count: Option<i64>,
    name: Option<String>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn make_artwork(tag: &str) -> ArtworkPayload {
        ArtworkPayload {
            data_url: format!("data:image/jpeg;base64,{}", tag),
            mime_type: "image/jpeg".into(),
            width: 1000,
            height: 1000,
            byte_size: 4096,
            content_hash: format!("hash-{}", tag),
        }
    }

    fn make_input(id: &str, path: &str, title: &str, artist: &str, album: &str) -> LookupTrackInput {
        let mut current = AudioMetadata::default();
        current.title = title.into();
        current.artist = artist.into();
        current.album = album.into();
        LookupTrackInput {
            id: id.into(),
            path: path.into(),
            file_base_name: format!("{} - {}", artist, title),
            duration: 240.0,
            current,
            custom_query: None,
        }
    }

    fn make_candidate(
        id: &str,
        source: &str,
        title: &str,
        artist: &str,
        album: &str,
        year: &str,
        artwork_url: Option<&str>,
        score: f64,
        is_compilation: bool,
    ) -> SearchCandidate {
        let mut meta = AudioMetadata::default();
        meta.title = title.into();
        meta.artist = artist.into();
        meta.album = album.into();
        meta.album_artist = artist.into();
        meta.year = year.into();
        SearchCandidate {
            id: id.into(),
            source: source.into(),
            metadata: meta,
            artwork_url: artwork_url.map(|s| s.to_string()),
            thumbnail_url: artwork_url.map(|s| s.to_string()),
            duration: Some(240.0),
            score,
            release_id: None,
            is_compilation,
        }
    }

    #[test]
    fn folder_parsing_cleans_junk_and_ignores_generic_folders() {
        let (artist, album) = parse_parent_folder(
            r"C:\Audio\Daft Punk - Random Access Memories (2013) [FLAC 24bit] 320kbps\01 - Give Life Back to Music.flac",
        );
        assert_eq!(artist, "Daft Punk");
        assert_eq!(album, "Random Access Memories");

        let (artist2, album2) =
            parse_parent_folder("/audio/Radiohead - 1997 - OK Computer (FLAC)/01.flac");
        assert_eq!(artist2, "Radiohead");
        assert_eq!(album2, "OK Computer");

        let (artist3, album3) =
            parse_parent_folder(r"D:\Library\Pink Floyd - The Wall (1979)\CD1\01.flac");
        assert_eq!(artist3, "Pink Floyd");
        assert_eq!(album3, "The Wall");

        for generic in ["Downloads", "Desktop", "Music", "Temp", "New Folder"] {
            let (_, alb) = parse_parent_folder(&format!(r"C:\Root\{}\01 - Track.mp3", generic));
            assert!(
                alb.is_empty(),
                "Generic folder '{}' should not yield an album hint",
                generic
            );
        }

        assert_eq!(
            clean_string("Bruno Mars - 24k Magic [320kbps]"),
            "Bruno Mars - 24k Magic"
        );
    }

    #[test]
    fn album_hint_and_folder_bonus_boosts_matching_candidate() {
        let input = make_input(
            "t1",
            r"C:\Library\Daft Punk - Random Access Memories (2013) [FLAC]\08 - Get Lucky.flac",
            "Get Lucky",
            "Daft Punk",
            "",
        );
        let query = extract_query(&input);
        assert_eq!(query.album_hint, "Random Access Memories");
        assert_eq!(query.folder_album_hint, "Random Access Memories");

        let album_cand = make_candidate(
            "alb-1",
            "iTunes",
            "Get Lucky",
            "Daft Punk",
            "Random Access Memories",
            "2013",
            Some("https://example.com/ram.jpg"),
            0.0,
            false,
        );
        let single_cand = make_candidate(
            "sng-1",
            "iTunes",
            "Get Lucky",
            "Daft Punk",
            "Get Lucky - Single",
            "2013",
            Some("https://example.com/single.jpg"),
            0.0,
            false,
        );

        let alb_score = score_candidate(&album_cand, &query, 240.0);
        let sng_score = score_candidate(&single_cand, &query, 240.0);
        assert!(
            alb_score > sng_score && (alb_score - sng_score) >= 0.08,
            "Album candidate ({}) should clearly outscore single ({})",
            alb_score,
            sng_score
        );

        // Existing album tag should also boost inside a generic Downloads folder
        let tag_input = make_input(
            "t2",
            r"C:\Root\Downloads\08 - Get Lucky.mp3",
            "Get Lucky",
            "Daft Punk",
            "Random Access Memories",
        );
        let tag_query = extract_query(&tag_input);
        assert_eq!(tag_query.album_hint, "Random Access Memories");
        assert!(tag_query.folder_album_hint.is_empty());

        let tag_alb_score = score_candidate(&album_cand, &tag_query, 240.0);
        let tag_sng_score = score_candidate(&single_cand, &tag_query, 240.0);
        assert!(tag_alb_score > tag_sng_score);
    }

    #[tokio::test]
    async fn six_track_album_folder_consensus_fixes_two_outliers_and_unifies_artwork() {
        let folder = r"C:\Library\Daft Punk - Random Access Memories (2013) [FLAC]";
        let album_art = make_artwork("ram-cover");
        let single_art = make_artwork("single-cover");
        let comp_art = make_artwork("hits-cover");

        let titles = [
            "Give Life Back to Music",
            "The Game of Love",
            "Giorgio by Moroder",
            "Within",
            "Instant Crush",
            "Get Lucky",
        ];

        let inputs: Vec<LookupTrackInput> = titles
            .iter()
            .enumerate()
            .map(|(i, title)| {
                make_input(
                    &format!("track-{}", i + 1),
                    &format!(r"{}\0{} - {}.flac", folder, i + 1, title),
                    title,
                    "Daft Punk",
                    "",
                )
            })
            .collect();

        let mut results: Vec<TrackLookupResult> = Vec::new();

        // 4 tracks matched the real album
        for i in 0..4 {
            let alb = make_candidate(
                &format!("ram-{}", i),
                "iTunes",
                titles[i],
                "Daft Punk",
                "Random Access Memories",
                "2013",
                Some("https://example.com/ram-cover.jpg"),
                0.96,
                false,
            );
            let mut enriched = alb.metadata.clone();
            enriched.artwork = Some(album_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(alb.clone()),
                all_candidates: vec![alb],
                enriched_metadata: Some(enriched),
                error_message: None,
            });
        }

        // Track 5 pulled from a compilation, real album is #2
        let comp5 = make_candidate(
            "comp-5",
            "iTunes",
            titles[4],
            "Daft Punk",
            "Summer Electronic Hits 2013",
            "2013",
            Some("https://example.com/hits-cover.jpg"),
            0.90,
            true,
        );
        let alb5 = make_candidate(
            "ram-5",
            "iTunes",
            titles[4],
            "Daft Punk",
            "Random Access Memories",
            "2013",
            Some("https://example.com/ram-cover.jpg"),
            0.87,
            false,
        );
        let mut enr5 = comp5.metadata.clone();
        enr5.artwork = Some(comp_art.clone());
        results.push(TrackLookupResult {
            track_id: inputs[4].id.clone(),
            best_candidate: Some(comp5.clone()),
            all_candidates: vec![comp5, alb5],
            enriched_metadata: Some(enr5),
            error_message: None,
        });

        // Track 6 pulled from a single, real album is #2, extra candidate #3
        let single6 = make_candidate(
            "single-6",
            "iTunes",
            titles[5],
            "Daft Punk",
            "Get Lucky - Single",
            "2013",
            Some("https://example.com/single-cover.jpg"),
            0.92,
            false,
        );
        let alb6 = make_candidate(
            "ram-6",
            "iTunes",
            titles[5],
            "Daft Punk",
            "Random Access Memories",
            "2013",
            Some("https://example.com/ram-cover.jpg"),
            0.88,
            false,
        );
        let alt6 = make_candidate(
            "alt-6",
            "Deezer",
            titles[5],
            "Daft Punk",
            "Club Anthems",
            "2013",
            Some("https://example.com/hits-cover.jpg"),
            0.72,
            true,
        );
        let mut enr6 = single6.metadata.clone();
        enr6.artwork = Some(single_art.clone());
        results.push(TrackLookupResult {
            track_id: inputs[5].id.clone(),
            best_candidate: Some(single6.clone()),
            all_candidates: vec![single6, alb6, alt6],
            enriched_metadata: Some(enr6),
            error_message: None,
        });

        let opts = AutoTagOptions::default();
        let changed = apply_album_consensus(&inputs, &mut results, &opts, false).await;
        assert_eq!(changed.len(), 2);

        for (idx, res) in results.iter().enumerate() {
            assert_eq!(
                res.best_candidate.as_ref().map(|c| c.metadata.album.as_str()),
                Some("Random Access Memories"),
                "Track {} should have consensus album",
                idx + 1
            );
            assert_eq!(
                res.enriched_metadata.as_ref().map(|m| m.album.as_str()),
                Some("Random Access Memories")
            );
            assert_eq!(
                res.enriched_metadata.as_ref().and_then(|m| m.artwork.as_ref()),
                Some(&album_art),
                "Track {} should share identical consensus artwork",
                idx + 1
            );
            assert_eq!(
                res.all_candidates.first().map(|c| c.id.as_str()),
                res.best_candidate.as_ref().map(|c| c.id.as_str())
            );
        }

        // Alternative candidates must remain intact
        let ids5: Vec<&str> = results[4].all_candidates.iter().map(|c| c.id.as_str()).collect();
        let ids6: Vec<&str> = results[5].all_candidates.iter().map(|c| c.id.as_str()).collect();
        assert_eq!(ids5, vec!["ram-5", "comp-5"]);
        assert_eq!(ids6, vec!["ram-6", "single-6", "alt-6"]);
    }

    #[tokio::test]
    async fn mixed_artist_folder_without_consensus_stays_untouched() {
        let folder = r"C:\Library\Road Trip Mix";
        let items = [
            ("Artist A", "Song 1", "Album Alpha", "art1"),
            ("Artist B", "Song 2", "Album Beta", "art2"),
            ("Artist C", "Song 3", "Album Gamma", "art3"),
            ("Artist D", "Song 4", "Album Delta", "art4"),
            ("Artist E", "Song 5", "Album Epsilon", "art5"),
            ("Artist F", "Song 6", "Album Zeta", "art6"),
        ];

        let inputs: Vec<LookupTrackInput> = items
            .iter()
            .enumerate()
            .map(|(i, (a, t, _, _))| {
                make_input(
                    &format!("m-{}", i),
                    &format!(r"{}\0{} - {} - {}.mp3", folder, i + 1, a, t),
                    t,
                    a,
                    "",
                )
            })
            .collect();

        let mut results: Vec<TrackLookupResult> = items
            .iter()
            .enumerate()
            .map(|(i, (a, t, alb, tag))| {
                let c = make_candidate(
                    &format!("mix-{}", i),
                    "iTunes",
                    t,
                    a,
                    alb,
                    "2020",
                    Some(&format!("https://example.com/{}.jpg", i)),
                    0.93,
                    false,
                );
                let mut enr = c.metadata.clone();
                enr.artwork = Some(make_artwork(tag));
                TrackLookupResult {
                    track_id: inputs[i].id.clone(),
                    best_candidate: Some(c.clone()),
                    all_candidates: vec![c],
                    enriched_metadata: Some(enr),
                    error_message: None,
                }
            })
            .collect();

        let changed =
            apply_album_consensus(&inputs, &mut results, &AutoTagOptions::default(), false).await;
        assert!(changed.is_empty());

        for (i, (_, _, alb, tag)) in items.iter().enumerate() {
            assert_eq!(
                results[i].enriched_metadata.as_ref().map(|m| m.album.as_str()),
                Some(*alb)
            );
            assert_eq!(
                results[i]
                    .enriched_metadata
                    .as_ref()
                    .and_then(|m| m.artwork.as_ref()),
                Some(&make_artwork(tag))
            );
        }
    }

    #[tokio::test]
    async fn folder_name_breaks_tie_in_consensus() {
        let folder = r"C:\Library\Daft Punk - Discovery (2001) [FLAC]";
        let disc_art = make_artwork("discovery");
        let hits_art = make_artwork("hits");

        let inputs: Vec<LookupTrackInput> = (0..4)
            .map(|i| {
                make_input(
                    &format!("d-{}", i),
                    &format!(r"{}\0{} - Track {}.flac", folder, i + 1, i + 1),
                    &format!("Track {}", i + 1),
                    "Daft Punk",
                    "",
                )
            })
            .collect();

        let mut results = Vec::new();
        for i in 0..2 {
            let disc = make_candidate(
                &format!("disc-{}", i),
                "iTunes",
                &format!("Track {}", i + 1),
                "Daft Punk",
                "Discovery",
                "2001",
                Some("https://example.com/discovery.jpg"),
                0.92,
                false,
            );
            let mut enr = disc.metadata.clone();
            enr.artwork = Some(disc_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(disc.clone()),
                all_candidates: vec![disc],
                enriched_metadata: Some(enr),
                error_message: None,
            });
        }
        for i in 2..4 {
            let hits = make_candidate(
                &format!("hits-{}", i),
                "iTunes",
                &format!("Track {}", i + 1),
                "Daft Punk",
                "Musique Vol. 1",
                "2006",
                Some("https://example.com/hits.jpg"),
                0.91,
                true,
            );
            let disc = make_candidate(
                &format!("disc-{}", i),
                "iTunes",
                &format!("Track {}", i + 1),
                "Daft Punk",
                "Discovery",
                "2001",
                Some("https://example.com/discovery.jpg"),
                0.88,
                false,
            );
            let mut enr = hits.metadata.clone();
            enr.artwork = Some(hits_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(hits.clone()),
                all_candidates: vec![hits, disc],
                enriched_metadata: Some(enr),
                error_message: None,
            });
        }

        let changed =
            apply_album_consensus(&inputs, &mut results, &AutoTagOptions::default(), false).await;
        assert_eq!(changed.len(), 2);

        for res in &results {
            assert_eq!(
                res.best_candidate.as_ref().map(|c| c.metadata.album.as_str()),
                Some("Discovery")
            );
            assert_eq!(
                res.enriched_metadata.as_ref().and_then(|m| m.artwork.as_ref()),
                Some(&disc_art)
            );
        }
    }

    #[tokio::test]
    async fn archival_live_volume_and_anniversary_deluxe_consensus() {
        // 1. Archival live volume tokens & scoring
        assert_eq!(extract_volume_disc_tokens("Live Trax, Vol. 75"), vec!["vol:75"]);
        assert_eq!(
            extract_volume_disc_tokens("Live Trax, Vol. 75 (Disc 2)"),
            vec!["disc:2", "vol:75"]
        );
        assert!(!are_album_editions_compatible("Live Trax, Vol. 75", "Live Trax, Vol. 74"));

        let q_live = ParsedTrackQuery {
            artist: "Dave Matthews Band".into(),
            title: "Seek Up".into(),
            album_hint: "Live Trax, Vol. 75".into(),
            folder_album_hint: "Live Trax, Vol. 75".into(),
            track_number_hint: "1".into(),
            disc_number_hint: String::new(),
        };
        let c75 = make_candidate("v75", "iTunes", "Seek Up", "Dave Matthews Band", "Live Trax, Vol. 75", "2025", None, 0.0, false);
        let c74 = make_candidate("v74", "iTunes", "Seek Up", "Dave Matthews Band", "Live Trax, Vol. 74", "2024", None, 0.0, false);
        assert!(score_candidate(&c75, &q_live, 480.0) > score_candidate(&c74, &q_live, 480.0) + 0.25);

        // 2. Anniversary Digital Deluxe edition consensus
        let deluxe_album = "Fever (XXV Anniversary Edition Digital Deluxe)";
        let standard_album = "Fever";
        assert_ne!(album_consensus_key(deluxe_album), album_consensus_key(standard_album));

        let deluxe_art = make_artwork("deluxe-cover");
        let standard_art = make_artwork("standard-cover");
        let folder = r"C:\Library\Kylie Minogue - Fever (XXV Anniversary Edition Digital Deluxe) (2026) [FLAC]";
        let titles = ["More More More", "Love at First Sight", "Can't Get You Out of My Head", "Fever", "In Your Eyes"];

        let inputs: Vec<LookupTrackInput> = titles
            .iter()
            .enumerate()
            .map(|(i, t)| make_input(&format!("k-{}", i), &format!(r"{}\0{} - {}.flac", folder, i + 1, t), t, "Kylie Minogue", deluxe_album))
            .collect();

        let mut results = Vec::new();
        for i in 0..3 {
            let d = make_candidate(&format!("del-{}", i), "iTunes", titles[i], "Kylie Minogue", deluxe_album, "2026", Some("https://example.com/del.jpg"), 0.95, false);
            let s = make_candidate(&format!("std-{}", i), "iTunes", titles[i], "Kylie Minogue", standard_album, "2001", Some("https://example.com/std.jpg"), 0.85, false);
            let mut enr = d.metadata.clone();
            enr.artwork = Some(deluxe_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(d.clone()),
                all_candidates: vec![d, s],
                enriched_metadata: Some(enr),
                error_message: None,
            });
        }
        for i in 3..5 {
            let s = make_candidate(&format!("std-{}", i), "iTunes", titles[i], "Kylie Minogue", standard_album, "2001", Some("https://example.com/std.jpg"), 0.92, false);
            let d = make_candidate(&format!("del-{}", i), "iTunes", titles[i], "Kylie Minogue", deluxe_album, "2026", Some("https://example.com/del.jpg"), 0.88, false);
            let mut enr = s.metadata.clone();
            enr.artwork = Some(standard_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(s.clone()),
                all_candidates: vec![s, d],
                enriched_metadata: Some(enr),
                error_message: None,
            });
        }

        let changed = apply_album_consensus(&inputs, &mut results, &AutoTagOptions::default(), false).await;
        assert_eq!(changed.len(), 2);
        for res in &results {
            assert_eq!(res.best_candidate.as_ref().map(|c| c.metadata.album.as_str()), Some(deluxe_album));
            assert_eq!(res.enriched_metadata.as_ref().and_then(|m| m.artwork.as_ref()), Some(&deluxe_art));
            assert!(res.all_candidates.iter().any(|c| c.metadata.album == standard_album));
        }
    }

    #[tokio::test]
    async fn multi_disc_subfolders_unify_in_album_consensus_and_flat_filenames_extract_disc() {
        let base = r"C:\Library\Pink Floyd - The Wall (1979)";
        let expected_key = base.replace('\\', "/").to_lowercase();
        for p in [
            format!(r"{}\CD1\01 - In the Flesh?.flac", base),
            format!(r"{}\CD01\02 - The Thin Ice.flac", base),
            format!(r"{}\Disc 2\01 - Hey You.flac", base),
            format!(r"{}\Disk 2\02 - Comfortably Numb.flac", base),
            format!(r"{}\Side A\01 - Track A.flac", base),
            format!(r"{}\Side B\01 - Track B.flac", base),
        ] {
            assert_eq!(album_group_key(&p), expected_key, "failed for {}", p);
        }

        // Distinct Live Trax volumes must NOT merge
        assert_ne!(
            album_group_key(r"C:\Library\Dave Matthews Band - Live Trax, Vol. 75\01 - Seek Up.flac"),
            album_group_key(r"C:\Library\Dave Matthews Band - Live Trax, Vol. 74\01 - Seek Up.flac")
        );

        let (d1, t1, _, title1) = parse_filename_with_disc("1-01 - In the Flesh?");
        assert_eq!((d1.as_str(), t1.as_str(), title1.as_str()), ("1", "1", "In the Flesh?"));
        let (d2, t2, _, title2) = parse_filename_with_disc("Disc 2 - 03 - Comfortably Numb");
        assert_eq!((d2.as_str(), t2.as_str(), title2.as_str()), ("2", "3", "Comfortably Numb"));

        let wall_art = make_artwork("wall-cover");
        let comp_art = make_artwork("comp-cover");
        let inputs = vec![
            make_input("w-1", &format!(r"{}\CD1\01 - In the Flesh?.flac", base), "In the Flesh?", "Pink Floyd", ""),
            make_input("w-2", &format!(r"{}\CD1\02 - The Thin Ice.flac", base), "The Thin Ice", "Pink Floyd", ""),
            make_input("w-3", &format!(r"{}\CD2\01 - Hey You.flac", base), "Hey You", "Pink Floyd", ""),
            make_input("w-4", &format!(r"{}\CD2\02 - Comfortably Numb.flac", base), "Comfortably Numb", "Pink Floyd", ""),
        ];

        let mut results = Vec::new();
        for i in 0..3 {
            let c = make_candidate(&format!("wall-{}", i), "iTunes", &inputs[i].current.title, "Pink Floyd", "The Wall", "1979", Some("https://example.com/wall.jpg"), 0.95, false);
            let mut enr = c.metadata.clone();
            enr.artwork = Some(wall_art.clone());
            results.push(TrackLookupResult {
                track_id: inputs[i].id.clone(),
                best_candidate: Some(c.clone()),
                all_candidates: vec![c],
                enriched_metadata: Some(enr),
                error_message: None,
            });
        }
        let drift = make_candidate("comp-3", "iTunes", "Comfortably Numb", "Pink Floyd", "Echoes: Best Of", "2001", Some("https://example.com/comp.jpg"), 0.91, true);
        let wall3 = make_candidate("wall-3", "iTunes", "Comfortably Numb", "Pink Floyd", "The Wall", "1979", Some("https://example.com/wall.jpg"), 0.87, false);
        let mut enr3 = drift.metadata.clone();
        enr3.artwork = Some(comp_art);
        results.push(TrackLookupResult {
            track_id: inputs[3].id.clone(),
            best_candidate: Some(drift.clone()),
            all_candidates: vec![drift, wall3],
            enriched_metadata: Some(enr3),
            error_message: None,
        });

        let changed = apply_album_consensus(&inputs, &mut results, &AutoTagOptions::default(), false).await;
        assert!(!changed.is_empty());
        for res in &results {
            assert_eq!(res.best_candidate.as_ref().map(|c| c.metadata.album.as_str()), Some("The Wall"));
            assert_eq!(res.enriched_metadata.as_ref().and_then(|m| m.artwork.as_ref()), Some(&wall_art));
        }
    }

    #[tokio::test]
    async fn lookup_cache_stores_only_valid_2xx_non_error_parsed_responses_and_retries_429_5xx() {
        #[derive(Debug, Deserialize, PartialEq)]
        struct SampleResp {
            data: Vec<String>,
        }

        // 1. API error detection (Deezer HTTP 200 quota error, AcoustID error, invalid JSON)
        assert!(response_has_api_error(
            r#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#
        ));
        assert!(response_has_api_error(
            r#"{"status":"error","error":{"code":4,"message":"invalid key"}}"#
        ));
        assert!(response_has_api_error("<html>502 Bad Gateway</html>"));
        assert!(!response_has_api_error(r#"{"data":["ok"]}"#));
        assert!(!response_has_api_error(r#"{"error":null,"data":[]}"#));

        // 2. Retry policy: 2 retries on 429/5xx honoring Retry-After; no retry on 404 or past limit
        assert_eq!(
            retry_delay_for_status(429, Some("2"), 0, 2),
            Some(Duration::from_secs_f64(2.0))
        );
        assert_eq!(
            retry_delay_for_status(429, Some("99"), 0, 2),
            Some(Duration::from_secs_f64(5.0))
        );
        assert_eq!(
            retry_delay_for_status(503, None, 0, 2),
            Some(Duration::from_secs_f64(0.6))
        );
        assert_eq!(
            retry_delay_for_status(503, None, 1, 2),
            Some(Duration::from_secs_f64(1.2))
        );
        assert_eq!(retry_delay_for_status(503, None, 2, 2), None);
        assert_eq!(retry_delay_for_status(404, None, 0, 2), None);

        // 3. Cache write gating: never cache errors or unparseable payloads; cache valid parsed JSON
        let dir = std::env::temp_dir().join(format!("tagcraft-cache-gate-{}", uuid::Uuid::new_v4()));
        let cache = crate::cache::LookupCache::new(
            dir.clone(),
            3600,
            100,
            crate::cache::DEFAULT_MAX_BYTES,
        );
        let key = crate::cache::make_key("deezer", "track-search", &["quota-test"]);

        // Deezer HTTP 200 quota error -> must return None and leave cache empty
        let err_res = fetch_cached_json_with::<SampleResp, _, _>(&cache, &key, false, || async {
            Some(r#"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#.into())
        })
        .await;
        assert!(err_res.is_none());
        assert!(cache.get(&key).is_none());

        // Invalid / wrong schema JSON -> must return None and leave cache empty
        let bad_res = fetch_cached_json_with::<SampleResp, _, _>(&cache, &key, false, || async {
            Some(r#"{"unexpected":true}"#.into())
        })
        .await;
        assert!(bad_res.is_none());
        assert!(cache.get(&key).is_none());

        // Valid JSON -> must decode, write to cache, and hit cache on second call
        let ok_res = fetch_cached_json_with::<SampleResp, _, _>(&cache, &key, false, || async {
            Some(r#"{"data":["One More Time"]}"#.into())
        })
        .await;
        assert_eq!(
            ok_res,
            Some(SampleResp {
                data: vec!["One More Time".into()]
            })
        );
        assert!(cache.get(&key).is_some());

        let cached_hit = fetch_cached_json_with::<SampleResp, _, _>(&cache, &key, false, || async {
            panic!("should have returned cached payload without re-fetching")
        })
        .await;
        assert_eq!(
            cached_hit,
            Some(SampleResp {
                data: vec!["One More Time".into()]
            })
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn artwork_cache_drops_least_recently_used_covers_over_the_limit() {
        let art = |size: usize| ArtworkPayload {
            data_url: "x".repeat(size),
            mime_type: "image/jpeg".into(),
            width: 1,
            height: 1,
            byte_size: size,
            content_hash: String::new(),
        };
        let mut cache = ArtworkCache::new(100);
        cache.insert("a", art(40));
        cache.insert("b", art(40));
        assert!(cache.get("a").is_some());
        cache.insert("c", art(40));
        assert!(cache.get("b").is_none(), "b was used least recently");
        assert!(cache.get("a").is_some() && cache.get("c").is_some());
        cache.insert("a", art(50));
        assert_eq!(cache.bytes, 90, "replacing a cover must not count it twice");
        cache.insert("huge", art(500));
        assert!(cache.bytes <= 100);
    }
}
