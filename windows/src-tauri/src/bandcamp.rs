//! Tags from a Bandcamp link: the counterpart of `BandcampImport.swift`. Only the JSON-LD of the
//! page is read, never its HTML.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::{Client, Url};
use serde::Serialize;
use serde_json::Value;

use crate::lookup;
use crate::models::{AlbumReleaseTrack, AudioMetadata, LookupTrackInput};
use crate::providers;

const MAX_PAGE_SIZE: usize = 8 * 1024 * 1024;
/// Bandcamp pages are asked for like a browser does
const USER_AGENT: &str = concat!(
    "Mozilla/5.0 (compatible; TagCraft/",
    env!("CARGO_PKG_VERSION"),
    "; +https://github.com/amboorg/TagCraft)"
);

#[derive(Debug, Clone, PartialEq)]
pub enum BandcampError {
    InvalidUrl,
    NoRelease,
    TimedOut,
    Service(String),
}

impl std::fmt::Display for BandcampError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            Self::InvalidUrl => write!(f, "Enter a link to a Bandcamp album or track"),
            Self::NoRelease => write!(f, "No album or track data found on this page"),
            Self::TimedOut => write!(f, "The request timed out"),
            Self::Service(details) => write!(f, "The page could not be loaded: {details}"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Track {
    /// 0 when the page does not tell
    pub number: u32,
    pub title: String,
    /// Empty when it is the artist of the release
    pub artist: String,
    pub duration: Option<f64>,
    /// Fields the page does not have stay empty, so they do not replace anything
    pub metadata: AudioMetadata,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Release {
    pub page_url: String,
    pub album: String,
    pub artist: String,
    pub year: String,
    pub genre: String,
    pub image_url: Option<String>,
    /// The file the artist uploaded
    pub original_image_url: Option<String>,
    pub tracks: Vec<Track>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BandcampImport {
    pub release: Release,
    /// Track id to the index of its track in the release
    pub matches: HashMap<String, usize>,
}

/// An `http(s)` address; custom domains are allowed. "https://" is added when it is missing.
pub fn page_url(text: &str) -> Option<Url> {
    let text = text.trim();
    if text.is_empty() || text.chars().any(char::is_whitespace) {
        return None;
    }
    let text = if text.contains("://") { text.to_string() } else { format!("https://{text}") };
    let url = Url::parse(&text).ok()?;
    let host = url.host_str()?;
    (matches!(url.scheme(), "http" | "https") && (host.contains('.') || host == "localhost")).then_some(url)
}

static JSON_LD_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"(?is)<script[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#).unwrap()
});
static YEAR_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\b(?:19|20)\d{2}\b").unwrap());
static IMAGE_SIZE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"_\d+\.(jpg|jpeg|png)$").unwrap());
static HOURS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(\d+(?:\.\d+)?)H").unwrap());
static MINUTES_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(\d+(?:\.\d+)?)M").unwrap());
static SECONDS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(\d+(?:\.\d+)?)S").unwrap());

pub fn parse(html: &str, page: &Url) -> Result<Release, BandcampError> {
    for block in JSON_LD_RE.captures_iter(html) {
        let Ok(json) = serde_json::from_str::<Value>(&block[1]) else { continue };
        let mut found = Vec::new();
        objects(&json, &mut found);
        if let Some(release) = found.into_iter().find_map(|o| release(o, page)) {
            return Ok(release);
        }
    }
    Err(BandcampError::NoRelease)
}

fn objects<'a>(json: &'a Value, found: &mut Vec<&'a Value>) {
    match json {
        Value::Array(list) => list.iter().for_each(|v| objects(v, found)),
        Value::Object(_) => {
            found.push(json);
            objects(&json["@graph"], found);
        }
        _ => {}
    }
}

fn text(value: &Value) -> String {
    value.as_str().unwrap_or_default().trim().to_string()
}

fn strings(value: &Value) -> Vec<&str> {
    match value {
        Value::String(one) => vec![one],
        Value::Array(list) => list.iter().filter_map(Value::as_str).collect(),
        _ => Vec::new(),
    }
}

fn artist_name(value: &Value) -> String {
    match value {
        Value::Array(list) => {
            list.iter().map(artist_name).filter(|a| !a.is_empty()).collect::<Vec<_>>().join("; ")
        }
        Value::Object(_) => text(&value["name"]),
        _ => text(value),
    }
}

/// Bandcamp writes "P00H03M35S"; the standard form is "PT3M35S"
fn duration(value: &Value) -> Option<f64> {
    let text = value.as_str().filter(|t| t.starts_with('P'))?;
    let number = |re: &Regex| re.captures(text).and_then(|c| c[1].parse::<f64>().ok()).unwrap_or(0.0);
    let seconds = number(&HOURS_RE) * 3600.0 + number(&MINUTES_RE) * 60.0 + number(&SECONDS_RE);
    (seconds > 0.0).then_some(seconds)
}

fn release(object: &Value, page: &Url) -> Option<Release> {
    let types = strings(&object["@type"]);
    let is_album = types.contains(&"MusicAlbum");
    if !is_album && !types.contains(&"MusicRecording") {
        return None;
    }
    let name = text(&object["name"]);
    if name.is_empty() {
        return None;
    }
    let artist = artist_name(&object["byArtist"]);
    let track = |number: u32, title: String, own: String, duration: Option<f64>| Track {
        number,
        title,
        artist: if own == artist { String::new() } else { own },
        duration,
        metadata: AudioMetadata::default(),
    };

    let mut tracks = Vec::new();
    if is_album {
        let list = object["track"]["itemListElement"].as_array().cloned().unwrap_or_default();
        for (index, element) in list.iter().enumerate() {
            let item = if element["item"].is_object() { &element["item"] } else { element };
            let title = text(&item["name"]);
            if title.is_empty() {
                continue;
            }
            let number = element["position"].as_u64().and_then(|n| u32::try_from(n).ok()).unwrap_or(index as u32 + 1);
            tracks.push(track(number, title, artist_name(&item["byArtist"]), duration(&item["duration"])));
        }
        if tracks.is_empty() {
            return None;
        }
    } else {
        tracks.push(track(0, name.clone(), String::new(), duration(&object["duration"])));
    }

    let keywords: Vec<&str> = match &object["keywords"] {
        Value::String(list) => list.split(',').collect(),
        other => strings(other),
    };
    let mut genre = keywords.into_iter().map(str::trim).find(|k| !k.is_empty()).unwrap_or_default().chars();
    let genre = genre.next().map(|first| first.to_uppercase().chain(genre).collect()).unwrap_or_default();
    let year = YEAR_RE.find(&text(&object["datePublished"])).map(|m| m.as_str().to_string()).unwrap_or_default();
    let image_url = strings(&object["image"])
        .first()
        .filter(|u| Url::parse(u).is_ok_and(|u| matches!(u.scheme(), "http" | "https")))
        .map(|u| u.to_string());
    // Bandcamp ends image names with a size; "_0" is the file the artist uploaded
    let original_image_url = image_url
        .as_ref()
        .filter(|u| Url::parse(u).is_ok_and(|u| u.host_str().is_some_and(|h| h.ends_with("bcbits.com"))))
        .map(|u| IMAGE_SIZE_RE.replace(u, "_0.$1").into_owned())
        .filter(|original| Some(original) != image_url.as_ref());

    let mut release = Release {
        page_url: page.to_string(),
        album: if is_album { name } else { text(&object["inAlbum"]["name"]) },
        artist,
        year,
        genre,
        image_url,
        original_image_url,
        tracks,
    };
    let total = release.tracks.len();
    for index in 0..total {
        release.tracks[index].metadata = metadata(&release, index);
    }
    Some(release)
}

fn metadata(release: &Release, index: usize) -> AudioMetadata {
    let track = &release.tracks[index];
    let numbered = track.number > 0;
    AudioMetadata {
        title: track.title.clone(),
        artist: if track.artist.is_empty() { release.artist.clone() } else { track.artist.clone() },
        album: release.album.clone(),
        album_artist: if release.album.is_empty() { String::new() } else { release.artist.clone() },
        year: release.year.clone(),
        genre: release.genre.clone(),
        track_number: if numbered { track.number.to_string() } else { String::new() },
        track_total: if numbered && release.tracks.len() > 1 { release.tracks.len().to_string() } else { String::new() },
        ..Default::default()
    }
}

/// Which track of the release belongs to which file: by title, track number and duration
pub fn match_tracks(release: &Release, inputs: &[LookupTrackInput]) -> HashMap<String, usize> {
    // A single file and a single track: the link says they belong together
    if inputs.len() == 1 && release.tracks.len() == 1 {
        return HashMap::from([(inputs[0].id.clone(), 0)]);
    }
    let mut pairs = Vec::new();
    for (file, input) in inputs.iter().enumerate() {
        let query = lookup::extract_query(input);
        for (index, track) in release.tracks.iter().enumerate() {
            let other = AlbumReleaseTrack {
                track_number: track.number,
                disc_number: 1,
                title: track.title.clone(),
                artist: String::new(),
                duration: track.duration,
            };
            let score = providers::pair_match_score(
                &query.title,
                query.track_number_hint.parse().ok().filter(|_| track.number > 0),
                None,
                false,
                input.duration,
                &other,
                release.tracks.len() == inputs.len(),
            );
            if score >= 0.58 {
                pairs.push((file, index, score));
            }
        }
    }
    pairs.sort_by(|a, b| b.2.total_cmp(&a.2));
    let mut result = HashMap::new();
    let mut used = HashSet::new();
    for (file, index, _) in pairs {
        let id = &inputs[file].id;
        if !result.contains_key(id) && used.insert(index) {
            result.insert(id.clone(), index);
        }
    }
    result
}

static CLIENT: Lazy<Client> = Lazy::new(|| {
    Client::builder()
        .timeout(Duration::from_secs(20))
        .user_agent(USER_AGENT)
        .build()
        .expect("Failed to create HTTP client")
});

async fn fetch(url: Url) -> Result<String, BandcampError> {
    let failed = |error: reqwest::Error| {
        if error.is_timeout() {
            BandcampError::TimedOut
        } else {
            BandcampError::Service(error.without_url().to_string())
        }
    };
    let mut response = CLIENT.get(url).send().await.map_err(failed)?;
    if !response.status().is_success() {
        return Err(BandcampError::Service(format!("HTTP {}", response.status().as_u16())));
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(failed)? {
        if body.len() + chunk.len() > MAX_PAGE_SIZE {
            return Err(BandcampError::NoRelease);
        }
        body.extend_from_slice(&chunk);
    }
    Ok(String::from_utf8_lossy(&body).into_owned())
}

pub async fn load(link: &str, inputs: &[LookupTrackInput]) -> Result<BandcampImport, BandcampError> {
    let url = page_url(link).ok_or(BandcampError::InvalidUrl)?;
    let release = parse(&fetch(url.clone()).await?, &url)?;
    let matches = match_tracks(&release, inputs);
    Ok(BandcampImport { release, matches })
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALBUM: &str = r#"{"@type": "MusicAlbum", "name": "Record", "byArtist": {"@type": "MusicGroup", "name": "Artist"},
     "datePublished": "04 Mar 2011 00:00:00 GMT", "keywords": ["electronic", "ambient"],
     "image": "https://f4.bcbits.com/img/a123_10.jpg",
     "track": {"@type": "ItemList", "itemListElement": [
       {"@type": "ListItem", "position": 1, "item": {"name": "Key", "duration": "P00H01M05S"}},
       {"@type": "ListItem", "position": 2, "item": {"name": "Door", "duration": "P00H01M51S"}},
       {"@type": "ListItem", "position": 3, "item": {"name": "Guest", "duration": "P00H03M00S",
         "byArtist": {"name": "Someone"}}}]}}"#;

    fn page(json: &str) -> String {
        format!("<html><head><script type=\"application/ld+json\">\n{json}\n</script></head><body></body></html>")
    }

    fn url() -> Url {
        page_url("https://artist.bandcamp.com/album/record").unwrap()
    }

    fn input(name: &str, duration: f64, title: &str) -> LookupTrackInput {
        LookupTrackInput {
            id: name.into(),
            path: format!("/none/{name}.mp3"),
            file_base_name: name.into(),
            duration,
            current: AudioMetadata { title: title.into(), ..Default::default() },
            custom_query: None,
        }
    }

    #[test]
    fn album() {
        let release = parse(&page(ALBUM), &url()).unwrap();
        assert_eq!((release.album.as_str(), release.artist.as_str()), ("Record", "Artist"));
        assert_eq!((release.year.as_str(), release.genre.as_str()), ("2011", "Electronic"));
        assert_eq!(release.original_image_url.as_deref(), Some("https://f4.bcbits.com/img/a123_0.jpg"));
        assert_eq!(release.tracks.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["Key", "Door", "Guest"]);
        assert_eq!(release.tracks.iter().filter_map(|t| t.duration).collect::<Vec<_>>(), [65.0, 111.0, 180.0]);
        let guest = &release.tracks[2].metadata;
        assert_eq!(
            [&guest.artist, &guest.album_artist, &guest.track_number, &guest.track_total],
            ["Someone", "Artist", "3", "3"]
        );
    }

    #[test]
    fn single() {
        let json = r#"{"@type": "MusicRecording", "name": "Sweden", "duration": "PT3M35S",
            "byArtist": {"name": "C418"}, "keywords": "ambient, game",
            "image": ["https://example.org/a.png"], "datePublished": "2011-03-04"}"#;
        let release = parse(&page(json), &url()).unwrap();
        assert_eq!((release.album.as_str(), release.year.as_str(), release.genre.as_str()), ("", "2011", "Ambient"));
        assert_eq!(release.original_image_url, None);
        assert_eq!(release.tracks[0].duration, Some(215.0));
        let tags = &release.tracks[0].metadata;
        assert_eq!([&tags.title, &tags.artist, &tags.track_number, &tags.album_artist], ["Sweden", "C418", "", ""]);
        // A single file takes a single track whatever it is called
        assert_eq!(match_tracks(&release, &[input("unrelated", 10.0, "")]), HashMap::from([("unrelated".into(), 0)]));
    }

    #[test]
    fn page_without_release_data() {
        for html in [
            "<html><body>Nothing</body></html>".to_string(),
            page(r#"{"@type": "Organization", "name": "X"}"#),
            page("not json"),
            page(r#"{"@type": "MusicAlbum", "name": "Empty"}"#),
        ] {
            assert_eq!(parse(&html, &url()), Err(BandcampError::NoRelease));
        }
    }

    #[test]
    fn addresses() {
        assert_eq!(
            page_url(" artist.bandcamp.com/track/a ").unwrap().as_str(),
            "https://artist.bandcamp.com/track/a"
        );
        assert!(page_url("https://music.example.org/album/x").is_some());
        for bad in ["", "ftp://a.com/x", "file:///etc/hosts", "just words", "word"] {
            assert!(page_url(bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn files_are_matched_by_title_number_and_duration() {
        let release = parse(&page(ALBUM), &url()).unwrap();
        let inputs = [input("02 Door", 111.0, ""), input("01 Key", 65.0, ""), input("zzz", 500.0, "Unrelated")];
        let matches = match_tracks(&release, &inputs);
        assert_eq!(matches, HashMap::from([("02 Door".into(), 1), ("01 Key".into(), 0)]));
    }
}
