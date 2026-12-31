//! Lyrics from LRCLIB and `.lrc` files, the counterpart of `LyricsProvider.swift`,
//! `LrcLibProvider.swift` and `LyricsSidecar.swift`.

use std::collections::{HashSet, VecDeque};
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use once_cell::sync::Lazy;
use regex::Regex;
use reqwest::{Client, Url};
use serde::{Deserialize, Serialize};

use crate::cache::{self, LookupCache};
use crate::file_ops;
use crate::lookup;
use crate::models::LookupTrackInput;

pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

// MARK: - Provider interface

#[derive(Debug, Clone, PartialEq)]
pub struct LyricsQuery {
    pub title: String,
    /// Several artists are joined with "; " like everywhere in the app
    pub artist: String,
    pub album: String,
    /// Whole seconds; `None` when unknown or outside of what lyrics services accept
    pub duration: Option<u32>,
}

impl LyricsQuery {
    pub fn new(title: &str, artist: &str, album: &str, duration: f64) -> Self {
        let seconds = duration.round();
        Self {
            title: title.trim().into(),
            artist: artist.trim().into(),
            album: album.trim().into(),
            duration: (1.0..=3600.0).contains(&seconds).then_some(seconds as u32),
        }
    }

    /// Tags first, the file name when they are empty
    pub fn from_track(input: &LookupTrackInput) -> Self {
        let parsed = lookup::extract_query(input);
        Self::new(&parsed.title, &parsed.artist, &input.current.album, input.duration)
    }

    fn primary_artist(&self) -> &str {
        self.artist.split(';').map(str::trim).find(|a| !a.is_empty()).unwrap_or(&self.artist)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LyricsCandidate {
    pub id: String,
    pub source: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub duration: Option<f64>,
    pub instrumental: bool,
    pub synced: Option<String>,
    pub plain: Option<String>,
}

impl LyricsCandidate {
    /// Cleans both texts. Some entries hold text without a single timestamp in the synced field.
    fn cleaned(mut self) -> Self {
        let synced = self.synced.as_deref().and_then(normalized);
        self.plain = self
            .plain
            .as_deref()
            .and_then(normalized)
            .or_else(|| synced.as_deref().and_then(|s| normalized(&plain_text(s))));
        self.synced = synced.filter(|s| has_timestamps(s));
        self
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum LyricsError {
    RateLimited,
    TimedOut,
    Service(String),
}

impl std::fmt::Display for LyricsError {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        match self {
            Self::RateLimited => write!(f, "Too many requests, try again later"),
            Self::TimedOut => write!(f, "The request timed out"),
            Self::Service(details) => write!(f, "Lyrics service error: {details}"),
        }
    }
}

/// A source of lyrics. `find` asks several of them one after another.
pub trait LyricsProvider: Send + Sync {
    /// The entry for exactly this recording; `None` when the service does not have it
    fn exact_match<'a>(&'a self, query: &'a LyricsQuery) -> BoxFuture<'a, Result<Option<LyricsCandidate>, LyricsError>>;
    /// Everything similar, in the order of the service
    fn search<'a>(&'a self, query: &'a LyricsQuery) -> BoxFuture<'a, Result<Vec<LyricsCandidate>, LyricsError>>;
}

// MARK: - LRC text

static TIMESTAMP_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]").unwrap());
static HEADER_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^\s*\[[A-Za-z#]+:.*\]\s*$").unwrap());

/// "\n" line ends and no blank lines around the text; `None` when nothing is left
pub fn normalized(text: &str) -> Option<String> {
    let unified = text.replace("\r\n", "\n").replace('\r', "\n");
    let trimmed = unified.trim_matches(|c: char| c == '\u{FEFF}' || c.is_whitespace());
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

pub fn has_timestamps(text: &str) -> bool {
    TIMESTAMP_RE.is_match(text)
}

/// Text without timestamps and without header lines such as `[ar:Artist]`
pub fn plain_text(text: &str) -> String {
    text.split('\n')
        .filter(|line| !HEADER_RE.is_match(line))
        .map(|line| TIMESTAMP_RE.replace_all(line, "").trim().to_string())
        .collect::<Vec<_>>()
        .join("\n")
}

// MARK: - Choosing lyrics

#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LyricsPreference {
    PreferSynced,
    SyncedOnly,
    PlainOnly,
}

#[derive(Debug, Clone, PartialEq)]
pub enum LyricsResult {
    NotFound,
    Instrumental,
    Plain(String),
    Synced(String),
}

impl LyricsResult {
    fn new(candidate: &LyricsCandidate, preference: LyricsPreference) -> Self {
        if candidate.instrumental {
            return Self::Instrumental;
        }
        match (&candidate.synced, &candidate.plain) {
            (Some(text), _) if preference != LyricsPreference::PlainOnly => Self::Synced(text.clone()),
            (_, Some(text)) if preference != LyricsPreference::SyncedOnly => Self::Plain(text.clone()),
            _ => Self::NotFound,
        }
    }

    fn rank(&self) -> u8 {
        match self {
            Self::NotFound => 0,
            Self::Instrumental => 1,
            Self::Plain(_) => 2,
            Self::Synced(_) => 3,
        }
    }
}

#[derive(Debug, PartialEq)]
pub struct LyricsMatch {
    pub result: LyricsResult,
    pub selected_id: Option<String>,
    pub candidates: Vec<LyricsCandidate>,
}

const DURATION_TOLERANCE: f64 = 3.0;

fn is_same(a: &str, b: &str) -> bool {
    let (x, y) = (lookup::normalize_for_match(a), lookup::normalize_for_match(b));
    // Titles such as "???" have nothing left after normalisation
    if x.is_empty() || y.is_empty() { a.to_lowercase() == b.to_lowercase() } else { x == y }
}

fn is_same_artist(a: &str, b: &str) -> bool {
    if b.is_empty() || is_same(a, b) {
        return true;
    }
    let (x, y) = (lookup::normalize_for_match(a), lookup::normalize_for_match(b));
    !x.is_empty() && !y.is_empty() && (x.contains(&y) || y.contains(&x))
}

/// The same length (±3 s) counts most, then synced before plain lyrics, then the title. Without
/// the same length the title and artist have to match, and only the text without times is used.
pub fn best_match(
    candidates: &[LyricsCandidate],
    query: &LyricsQuery,
    preference: LyricsPreference,
) -> Option<(String, LyricsResult)> {
    let mut best: Option<((bool, u8, bool), f64, &LyricsCandidate, LyricsResult)> = None;
    for candidate in candidates {
        let difference = match (query.duration, candidate.duration) {
            (Some(wanted), Some(duration)) => (duration - f64::from(wanted)).abs(),
            _ => f64::INFINITY,
        };
        let same_length = difference <= DURATION_TOLERANCE;
        let same_title = is_same(&candidate.title, &query.title);
        if !same_length && !(same_title && is_same_artist(&candidate.artist, &query.artist)) {
            continue;
        }
        let result = if same_length || query.duration.is_none() {
            LyricsResult::new(candidate, preference)
        } else {
            LyricsResult::new(&LyricsCandidate { synced: None, ..candidate.clone() }, preference)
        };
        if result.rank() == 0 {
            continue;
        }
        let score = (same_length, result.rank(), same_title);
        let is_better = best
            .as_ref()
            .map_or(true, |(s, d, ..)| score > *s || (score == *s && difference < *d));
        if is_better {
            best = Some((score, difference, candidate, result));
        }
    }
    best.map(|(_, _, candidate, result)| (candidate.id.clone(), result))
}

pub async fn find(
    providers: &[Arc<dyn LyricsProvider>],
    query: &LyricsQuery,
    preference: LyricsPreference,
) -> Result<LyricsMatch, LyricsError> {
    let mut candidates: Vec<LyricsCandidate> = Vec::new();
    let mut failure = None;
    if query.title.is_empty() {
        return Ok(LyricsMatch { result: LyricsResult::NotFound, selected_id: None, candidates });
    }
    for provider in providers {
        if !query.artist.is_empty() {
            match provider.exact_match(query).await {
                Ok(Some(exact)) => {
                    let result = LyricsResult::new(&exact, preference);
                    let id = exact.id.clone();
                    candidates.push(exact);
                    if result != LyricsResult::NotFound {
                        return Ok(LyricsMatch { result, selected_id: Some(id), candidates });
                    }
                }
                Ok(None) => {}
                Err(e) => {
                    failure = failure.or(Some(e));
                    continue;
                }
            }
        }
        match provider.search(query).await {
            Ok(found) => {
                let best = best_match(&found, query, preference);
                let known: HashSet<String> = candidates.iter().map(|c| c.id.clone()).collect();
                candidates.extend(found.into_iter().filter(|c| !known.contains(&c.id)));
                if let Some((id, result)) = best {
                    return Ok(LyricsMatch { result, selected_id: Some(id), candidates });
                }
            }
            Err(e) => failure = failure.or(Some(e)),
        }
    }
    match failure {
        Some(error) => Err(error),
        None => Ok(LyricsMatch { result: LyricsResult::NotFound, selected_id: None, candidates }),
    }
}

pub async fn alternatives(
    providers: &[Arc<dyn LyricsProvider>],
    query: &LyricsQuery,
) -> Result<Vec<LyricsCandidate>, LyricsError> {
    let mut all = Vec::new();
    for provider in providers {
        all.extend(provider.search(query).await?);
    }
    Ok(all)
}

// MARK: - LRCLIB (https://lrclib.net/docs)

/// LRCLIB asks for "name version (homepage)"
const USER_AGENT: &str = concat!("TagCraft/", env!("CARGO_PKG_VERSION"), " (https://github.com/amboorg/TagCraft)");
const PROVIDER_NAME: &str = "LRCLIB";
const MAX_ATTEMPTS: u32 = 3;
/// Lyrics are added all the time, so "not found" is remembered for a shorter time than lyrics
const NOT_FOUND_LIFETIME_SECS: u64 = 24 * 3600;
/// Longer pauses are reported as an error instead of keeping the user waiting
const LONGEST_PAUSE: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Default)]
pub struct HttpResponse {
    pub status: u16,
    pub retry_after: Option<String>,
    pub body: String,
}

pub type Transport = Arc<dyn Fn(Url) -> BoxFuture<'static, Result<HttpResponse, LyricsError>> + Send + Sync>;

/// Keeps requests below the limit of a service and pauses all of them after "429 Too Many Requests"
pub struct RequestGate {
    limit: usize,
    window: Duration,
    state: std::sync::Mutex<(VecDeque<Instant>, Option<Instant>)>,
}

impl RequestGate {
    pub fn new(limit: usize, window: Duration) -> Self {
        Self { limit: limit.max(1), window, state: Default::default() }
    }

    async fn wait_turn(&self) -> Result<(), LyricsError> {
        loop {
            let wait = {
                let mut state = self.state.lock().unwrap();
                let (recent, blocked_until) = &mut *state;
                let now = Instant::now();
                let pause = blocked_until.map_or(Duration::ZERO, |t| t.saturating_duration_since(now));
                if pause > LONGEST_PAUSE {
                    return Err(LyricsError::RateLimited);
                }
                while recent.front().is_some_and(|t| now.duration_since(*t) >= self.window) {
                    recent.pop_front();
                }
                let full = match recent.front() {
                    Some(oldest) if recent.len() >= self.limit => {
                        (*oldest + self.window).saturating_duration_since(now)
                    }
                    _ => Duration::ZERO,
                };
                let wait = pause.max(full);
                if wait.is_zero() {
                    recent.push_back(now);
                    return Ok(());
                }
                wait
            };
            tokio::time::sleep(wait + Duration::from_millis(1)).await;
        }
    }

    fn block(&self, pause: Duration) {
        let until = Instant::now() + pause;
        let blocked = &mut self.state.lock().unwrap().1;
        *blocked = Some(blocked.map_or(until, |old| old.max(until)));
    }
}

/// `Retry-After` holds seconds or a date
fn retry_delay(header: Option<&str>, now: SystemTime) -> Option<Duration> {
    let text = header?.trim();
    if let Ok(seconds) = text.parse::<f64>() {
        // A year is longer than any pause that makes sense and keeps `Instant` from overflowing
        return (seconds >= 0.0).then(|| Duration::from_secs_f64(seconds.min(31_536_000.0)));
    }
    let date = parse_http_date(text)?;
    let now = now.duration_since(UNIX_EPOCH).ok()?;
    Some(Duration::from_secs(date.min(now.as_secs() + 31_536_000)).saturating_sub(now))
}

/// "Wed, 21 Oct 2015 07:28:00 GMT" as seconds since 1970
fn parse_http_date(text: &str) -> Option<u64> {
    const MONTHS: [&str; 12] =
        ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    let parts: Vec<&str> = text.split_whitespace().collect();
    let [_, day, month, year, time, "GMT"] = parts[..] else { return None };
    let day: i64 = day.parse().ok().filter(|d| (1..=31).contains(d))?;
    let month = MONTHS.iter().position(|m| *m == month)? as i64 + 1;
    let year: i64 = year.parse().ok().filter(|y| (1970..=9999).contains(y))?;
    let time: Vec<i64> = time.split(':').map(|t| t.parse().ok()).collect::<Option<_>>()?;
    let [h, m, s] = time[..] else { return None };
    // Days since 1970-01-01 in the Gregorian calendar, with the year starting in March
    let (y, shifted) = if month > 2 { (year, month - 3) } else { (year - 1, month + 9) };
    let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * shifted + 2) / 5 + day - 1 - 719_468;
    u64::try_from(days * 86400 + h * 3600 + m * 60 + s).ok()
}

/// Only the fields that are used: a full answer is several times bigger
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    id: i64,
    track_name: Option<String>,
    artist_name: Option<String>,
    album_name: Option<String>,
    duration: Option<f64>,
    instrumental: Option<bool>,
    plain_lyrics: Option<String>,
    synced_lyrics: Option<String>,
}

impl From<Record> for LyricsCandidate {
    fn from(r: Record) -> Self {
        Self {
            id: format!("{PROVIDER_NAME}-{}", r.id),
            source: PROVIDER_NAME.into(),
            title: r.track_name.unwrap_or_default(),
            artist: r.artist_name.unwrap_or_default(),
            album: r.album_name.unwrap_or_default(),
            duration: r.duration,
            instrumental: r.instrumental.unwrap_or(false),
            synced: r.synced_lyrics,
            plain: r.plain_lyrics,
        }
        .cleaned()
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CachedAnswer {
    fetched_at: u64,
    records: Vec<Record>,
}

pub struct LrcLibProvider<'c> {
    transport: Transport,
    cache: &'c LookupCache,
    gate: Arc<RequestGate>,
}

static CLIENT: Lazy<Client> = Lazy::new(|| {
    Client::builder()
        .timeout(Duration::from_secs(20))
        .user_agent(USER_AGENT)
        .build()
        .expect("Failed to create HTTP client")
});

/// LRCLIB allows about 90 requests per minute
static LRCLIB_GATE: Lazy<Arc<RequestGate>> =
    Lazy::new(|| Arc::new(RequestGate::new(85, Duration::from_secs(60))));

fn request_error(error: reqwest::Error) -> LyricsError {
    if error.is_timeout() {
        LyricsError::TimedOut
    } else {
        LyricsError::Service(error.without_url().to_string())
    }
}

async fn send(url: Url) -> Result<HttpResponse, LyricsError> {
    let response = CLIENT.get(url).send().await.map_err(request_error)?;
    let status = response.status().as_u16();
    let retry_after = response
        .headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|v| v.to_str().ok())
        .map(str::to_string);
    let body = response.text().await.map_err(request_error)?;
    Ok(HttpResponse { status, retry_after, body })
}

/// All sources that are asked, in this order
pub fn providers() -> Vec<Arc<dyn LyricsProvider>> {
    vec![Arc::new(LrcLibProvider {
        transport: Arc::new(|url| Box::pin(send(url))),
        cache: cache::shared(),
        gate: LRCLIB_GATE.clone(),
    })]
}

impl LrcLibProvider<'_> {
    async fn records(
        &self,
        endpoint: &str,
        params: &[(&str, String)],
        decode: fn(&str) -> serde_json::Result<Vec<Record>>,
    ) -> Result<Vec<Record>, LyricsError> {
        let parts: Vec<String> = params.iter().map(|(k, v)| format!("{k}={v}")).collect();
        let parts: Vec<&str> = parts.iter().map(String::as_str).collect();
        let key = cache::make_key(PROVIDER_NAME, endpoint, &parts);
        let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
        if let Some(cached) = self.cache.get(&key).and_then(|s| serde_json::from_str::<CachedAnswer>(&s).ok()) {
            if !cached.records.is_empty() || now.saturating_sub(cached.fetched_at) < NOT_FOUND_LIFETIME_SECS {
                return Ok(cached.records);
            }
        }

        let url = Url::parse_with_params(&format!("https://lrclib.net/api/{endpoint}"), params)
            .map_err(|e| LyricsError::Service(e.to_string()))?;
        let response = self.request(url).await?;
        let records = match response.status {
            200..=299 => decode(&response.body).map_err(|_| LyricsError::Service("invalid answer".into()))?,
            404 => Vec::new(),
            status => return Err(LyricsError::Service(format!("HTTP {status}"))),
        };
        let answer = CachedAnswer { fetched_at: now, records };
        if let Ok(json) = serde_json::to_string(&answer) {
            self.cache.set(&key, &json);
        }
        Ok(answer.records)
    }

    async fn request(&self, url: Url) -> Result<HttpResponse, LyricsError> {
        for attempt in 1..=MAX_ATTEMPTS {
            self.gate.wait_turn().await?;
            let response = (self.transport)(url.clone()).await?;
            match response.status {
                429 => {
                    let pause = retry_delay(response.retry_after.as_deref(), SystemTime::now());
                    self.gate.block(pause.unwrap_or(Duration::from_secs(5) * attempt));
                }
                500..=599 if attempt < MAX_ATTEMPTS => {
                    tokio::time::sleep(Duration::from_millis(600) * attempt).await;
                }
                _ => return Ok(response),
            }
        }
        Err(LyricsError::RateLimited)
    }
}

impl LyricsProvider for LrcLibProvider<'_> {
    fn exact_match<'a>(&'a self, query: &'a LyricsQuery) -> BoxFuture<'a, Result<Option<LyricsCandidate>, LyricsError>> {
        Box::pin(async move {
            let mut params = vec![("track_name", query.title.clone()), ("artist_name", query.artist.clone())];
            if !query.album.is_empty() {
                params.push(("album_name", query.album.clone()));
            }
            if let Some(duration) = query.duration {
                params.push(("duration", duration.to_string()));
            }
            let records = self.records("get", &params, |s| serde_json::from_str(s).map(|r| vec![r])).await?;
            Ok(records.into_iter().next().map(Into::into))
        })
    }

    fn search<'a>(&'a self, query: &'a LyricsQuery) -> BoxFuture<'a, Result<Vec<LyricsCandidate>, LyricsError>> {
        Box::pin(async move {
            let mut params = vec![("track_name", query.title.clone())];
            if !query.artist.is_empty() {
                params.push(("artist_name", query.primary_artist().to_string()));
            }
            let records = self.records("search", &params, |s| serde_json::from_str(s)).await?;
            Ok(records.into_iter().map(Into::into).collect())
        })
    }
}

// MARK: - .lrc files

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum SidecarOutcome {
    Saved,
    Skipped,
}

/// `<track>.lrc` next to the audio file
pub fn sidecar_path(audio: &Path) -> PathBuf {
    audio.with_extension("lrc")
}

/// UTF-8 without a byte order mark. An existing file is only replaced with `overwrite`.
pub fn write_sidecar(lyrics: &str, audio: &Path, overwrite: bool) -> Result<SidecarOutcome, String> {
    let Some(text) = normalized(lyrics) else {
        return Ok(SidecarOutcome::Skipped);
    };
    let saved = file_ops::write_file(&sidecar_path(audio), format!("{text}\n").as_bytes(), overwrite)
        .map_err(|e| format!("Failed to write to disk: {e}"))?;
    Ok(if saved { SidecarOutcome::Saved } else { SidecarOutcome::Skipped })
}

// MARK: - Requests of the UI

#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LyricsOptions {
    pub to_tags: bool,
    pub to_sidecar: bool,
    pub preference: LyricsPreference,
    pub overwrite: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum LyricsStatus {
    Searching,
    Synced,
    Plain,
    Instrumental,
    NotFound,
    Skipped,
    Failed,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LyricsTrackResult {
    pub track_id: String,
    pub status: LyricsStatus,
    pub text: Option<String>,
    pub candidates: Vec<LyricsCandidate>,
    pub selected_id: Option<String>,
    /// Whether the tags / the `.lrc` file may take the text
    pub wants_tags: bool,
    pub wants_sidecar: bool,
    pub error: Option<String>,
}

/// Checks one track. `started` is called with the first state once a request is needed.
pub async fn fetch_for_track(
    providers: &[Arc<dyn LyricsProvider>],
    input: &LookupTrackInput,
    options: LyricsOptions,
    started: impl FnOnce(LyricsTrackResult),
) -> LyricsTrackResult {
    let has_sidecar = sidecar_path(Path::new(&input.path)).exists();
    let mut result = LyricsTrackResult {
        track_id: input.id.clone(),
        status: LyricsStatus::Skipped,
        text: None,
        candidates: Vec::new(),
        selected_id: None,
        wants_tags: options.to_tags && (options.overwrite || input.current.lyrics.is_empty()),
        wants_sidecar: options.to_sidecar && (options.overwrite || !has_sidecar),
        error: None,
    };
    if !result.wants_tags && !result.wants_sidecar {
        return result;
    }
    result.status = LyricsStatus::Searching;
    started(result.clone());

    match find(providers, &LyricsQuery::from_track(input), options.preference).await {
        Ok(found) => {
            (result.status, result.text) = match found.result {
                LyricsResult::Synced(text) => (LyricsStatus::Synced, Some(text)),
                LyricsResult::Plain(text) => (LyricsStatus::Plain, Some(text)),
                LyricsResult::Instrumental => (LyricsStatus::Instrumental, None),
                LyricsResult::NotFound => (LyricsStatus::NotFound, None),
            };
            result.candidates = found.candidates;
            result.selected_id = found.selected_id;
        }
        Err(error) => {
            result.status = LyricsStatus::Failed;
            result.error = Some(error.to_string());
        }
    }
    result
}

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LyricsFileInput {
    pub id: String,
    pub path: String,
    pub text: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LyricsFileOutcome {
    pub id: String,
    pub outcome: Option<SidecarOutcome>,
    pub error: Option<String>,
}

/// One after another: "song.mp3" and "song.flac" share one "song.lrc"
pub fn save_files(inputs: Vec<LyricsFileInput>, overwrite: bool) -> Vec<LyricsFileOutcome> {
    inputs
        .into_iter()
        .map(|input| match write_sidecar(&input.text, Path::new(&input.path), overwrite) {
            Ok(outcome) => LyricsFileOutcome { id: input.id, outcome: Some(outcome), error: None },
            Err(error) => LyricsFileOutcome { id: input.id, outcome: None, error: Some(error) },
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::AudioMetadata;
    use serde_json::{json, Value};
    use std::fs;
    use std::sync::Mutex;
    use uuid::Uuid;

    const PREFER: LyricsPreference = LyricsPreference::PreferSynced;

    struct TempFolder(PathBuf);
    impl TempFolder {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("tagcraft-lyrics-{}", Uuid::new_v4()));
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }
    impl Drop for TempFolder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    /// Answers in order; the last answer is repeated
    struct FakeServer {
        requests: Arc<Mutex<Vec<Url>>>,
        providers: Vec<Arc<dyn LyricsProvider>>,
        _folder: TempFolder,
    }

    impl FakeServer {
        fn new(answers: Vec<Result<HttpResponse, LyricsError>>) -> Self {
            let folder = TempFolder::new();
            // The provider needs a cache that lives long enough, as the shared one does
            let cache: &'static LookupCache = Box::leak(Box::new(LookupCache::new(
                folder.0.clone(),
                3600,
                1000,
                10_000_000,
            )));
            let requests = Arc::new(Mutex::new(Vec::new()));
            let log = requests.clone();
            let answers = Arc::new(Mutex::new(VecDeque::from(answers)));
            let transport: Transport = Arc::new(move |url| {
                log.lock().unwrap().push(url);
                let mut answers = answers.lock().unwrap();
                let answer = if answers.len() > 1 { answers.pop_front() } else { answers.front().cloned() };
                Box::pin(async move { answer.unwrap() })
            });
            let gate = Arc::new(RequestGate::new(1000, Duration::from_secs(1)));
            Self {
                requests,
                providers: vec![Arc::new(LrcLibProvider { transport, cache, gate })],
                _folder: folder,
            }
        }

        async fn find(&self, query: &LyricsQuery) -> Result<LyricsMatch, LyricsError> {
            find(&self.providers, query, PREFER).await
        }

        fn paths(&self) -> Vec<String> {
            self.requests.lock().unwrap().iter().map(|u| u.path().to_string()).collect()
        }

        fn params(&self, index: usize) -> Vec<(String, String)> {
            self.requests.lock().unwrap()[index].query_pairs().into_owned().collect()
        }
    }

    fn ok(body: Value) -> Result<HttpResponse, LyricsError> {
        Ok(HttpResponse { status: 200, body: body.to_string(), ..Default::default() })
    }

    fn status(status: u16, retry_after: Option<&str>) -> Result<HttpResponse, LyricsError> {
        Ok(HttpResponse { status, retry_after: retry_after.map(Into::into), ..Default::default() })
    }

    fn record(id: i64, duration: f64, synced: Option<&str>, plain: Option<&str>) -> Value {
        json!({
            "id": id, "name": "Song", "trackName": "Song", "artistName": "Artist", "albumName": "Album",
            "duration": duration, "instrumental": false, "hasWordSync": false,
            "plainLyrics": plain, "syncedLyrics": synced
        })
    }

    fn query(duration: f64) -> LyricsQuery {
        LyricsQuery::new("Song", "Artist", "Album", duration)
    }

    fn candidate(id: &str, duration: f64, synced: Option<&str>, plain: Option<&str>) -> LyricsCandidate {
        LyricsCandidate {
            id: id.into(),
            source: "Test".into(),
            title: "Song".into(),
            artist: "Artist".into(),
            album: String::new(),
            duration: Some(duration),
            instrumental: false,
            synced: synced.map(Into::into),
            plain: plain.map(Into::into),
        }
        .cleaned()
    }

    fn synced(text: &str) -> LyricsResult {
        LyricsResult::Synced(text.into())
    }

    fn plain(text: &str) -> LyricsResult {
        LyricsResult::Plain(text.into())
    }

    #[test]
    fn user_agent_names_the_app_and_its_homepage() {
        let version = env!("CARGO_PKG_VERSION");
        assert_eq!(USER_AGENT, format!("TagCraft/{version} (https://github.com/amboorg/TagCraft)"));
    }

    #[tokio::test]
    async fn exact_request_has_all_parameters() {
        let server = FakeServer::new(vec![ok(record(1, 216.0, Some("[00:01.00]Hi"), Some("Hi")))]);
        let query = LyricsQuery::new(" Rock & Roll + 1", "Кино; Other", "A=B?", 215.6);
        assert_eq!(server.find(&query).await.unwrap().result, synced("[00:01.00]Hi"));
        assert_eq!(server.paths(), ["/api/get"]);
        let expected = [
            ("track_name", "Rock & Roll + 1"), ("artist_name", "Кино; Other"), ("album_name", "A=B?"), ("duration", "216"),
        ];
        assert_eq!(server.params(0), expected.map(|(k, v)| (k.to_string(), v.to_string())));
    }

    #[test]
    fn duration_is_rounded_and_omitted_outside_of_the_accepted_range() {
        for (value, expected) in [
            (0.5, Some(1)), (200.49, Some(200)), (3600.4, Some(3600)), (0.0, None), (0.4, None),
            (3600.6, None), (-5.0, None), (f64::NAN, None), (f64::INFINITY, None),
        ] {
            assert_eq!(query(value).duration, expected, "{value}");
        }
    }

    #[tokio::test]
    async fn not_found_falls_back_to_search() {
        let server = FakeServer::new(vec![
            status(404, None),
            ok(json!([
                record(1, 300.0, Some("[00:01.00]No"), None),
                record(2, 201.0, Some("[00:01.00]Yes"), None)
            ])),
        ]);
        let found = server.find(&query(200.0)).await.unwrap();
        assert_eq!(found.result, synced("[00:01.00]Yes"));
        assert_eq!(found.selected_id.as_deref(), Some("LRCLIB-2"));
        assert_eq!(found.candidates.len(), 2);
        assert_eq!(server.paths(), ["/api/get", "/api/search"]);
        let expected = [("track_name", "Song"), ("artist_name", "Artist")];
        assert_eq!(server.params(1), expected.map(|(k, v)| (k.to_string(), v.to_string())));
    }

    #[tokio::test]
    async fn instrumental_has_no_text() {
        let mut answer = record(1, 200.0, None, Some(""));
        answer["instrumental"] = json!(true);
        let found = FakeServer::new(vec![ok(answer)]).find(&query(200.0)).await.unwrap();
        assert_eq!(found.result, LyricsResult::Instrumental);
    }

    #[tokio::test]
    async fn too_many_requests_waits_for_retry_after() {
        let server = FakeServer::new(vec![status(429, Some("0.3")), ok(record(1, 200.0, None, Some("Text")))]);
        let start = Instant::now();
        assert_eq!(server.find(&query(200.0)).await.unwrap().result, plain("Text"));
        assert!(start.elapsed() >= Duration::from_millis(300));
    }

    #[tokio::test]
    async fn long_retry_after_is_reported_and_blocks_further_requests() {
        let server = FakeServer::new(vec![status(429, Some("3600"))]);
        for _ in 0..2 {
            assert_eq!(server.find(&query(200.0)).await, Err(LyricsError::RateLimited));
        }
        assert_eq!(server.paths().len(), 1);
    }

    #[test]
    fn retry_after_can_be_a_date() {
        let now = UNIX_EPOCH + Duration::from_secs(1_445_412_420); // Wed, 21 Oct 2015 07:27:00 GMT
        let delay = |text| retry_delay(Some(text), now).map(|d| d.as_secs());
        assert_eq!(delay("Wed, 21 Oct 2015 07:28:00 GMT"), Some(60));
        assert_eq!(delay("Wed, 21 Oct 2015 07:00:00 GMT"), Some(0));
        assert_eq!(delay(" 7 "), Some(7));
        for text in ["soon", "-1", "NaN", ""] {
            assert_eq!(delay(text), None, "{text}");
        }
        assert_eq!(parse_http_date("Thu, 01 Jan 1970 00:00:00 GMT"), Some(0));
        assert_eq!(parse_http_date("Thu, 29 Feb 2024 12:00:00 GMT"), Some(1_709_208_000));
    }

    #[tokio::test]
    async fn timeouts_and_server_errors_are_not_cached() {
        let server = FakeServer::new(vec![
            Err(LyricsError::TimedOut),
            status(500, None),
            status(502, None),
            status(500, None),
            ok(record(1, 200.0, None, Some("Text"))),
        ]);
        assert_eq!(server.find(&query(200.0)).await, Err(LyricsError::TimedOut));
        assert_eq!(server.find(&query(200.0)).await, Err(LyricsError::Service("HTTP 500".into())));
        assert_eq!(server.find(&query(200.0)).await.unwrap().result, plain("Text"));
    }

    #[tokio::test]
    async fn answers_are_cached_including_not_found() {
        let server = FakeServer::new(vec![
            status(404, None), ok(json!([])), ok(record(1, 100.0, None, Some("Text"))),
        ]);
        for _ in 0..2 {
            assert_eq!(server.find(&query(200.0)).await.unwrap().result, LyricsResult::NotFound);
        }
        for _ in 0..2 {
            assert_eq!(server.find(&query(100.0)).await.unwrap().result, plain("Text"));
        }
        assert_eq!(server.paths().len(), 3);
    }

    #[test]
    fn same_length_then_synced_then_plain() {
        let far = candidate("far", 210.0, Some("[00:01.00]a"), None);
        let text = candidate("plain", 200.0, None, Some("b"));
        let timed = candidate("synced", 203.0, Some("[00:01.00]c"), None);
        let too_far = candidate("4 seconds", 204.0, Some("[00:01.00]d"), None);
        let best = |list: &[&LyricsCandidate], preference| {
            let list: Vec<LyricsCandidate> = list.iter().map(|c| (*c).clone()).collect();
            best_match(&list, &query(200.0), preference)
        };
        let id = |found: Option<(String, LyricsResult)>| found.map(|(id, _)| id).unwrap_or_default();

        assert_eq!(id(best(&[&far, &text, &too_far, &timed], PREFER)), "synced");
        assert_eq!(id(best(&[&far, &too_far, &text], PREFER)), "plain");
        assert_eq!(id(best(&[&timed, &text], LyricsPreference::PlainOnly)), "plain");
        // Timestamps of another recording are wrong, its words may be used
        assert_eq!(best(&[&text, &far], LyricsPreference::SyncedOnly), None);
        assert_eq!(best(&[&far], PREFER), Some(("far".into(), plain("a"))));
        let other = LyricsCandidate { title: "Different".into(), ..far.clone() };
        assert_eq!(best(&[&other], PREFER), None);
        assert_eq!(best(&[], PREFER), None);
    }

    #[test]
    fn preference_decides_which_text_is_used() {
        use LyricsPreference::*;
        let both = candidate("1", 200.0, Some("[00:01.00]s"), Some("p"));
        assert_eq!(LyricsResult::new(&both, PreferSynced), synced("[00:01.00]s"));
        assert_eq!(LyricsResult::new(&both, SyncedOnly), synced("[00:01.00]s"));
        assert_eq!(LyricsResult::new(&both, PlainOnly), plain("p"));
        let empty = candidate("2", 200.0, Some("  \n"), Some(""));
        assert_eq!(LyricsResult::new(&empty, PreferSynced), LyricsResult::NotFound);
        let words = candidate("3", 200.0, Some("words"), None);
        assert_eq!(LyricsResult::new(&words, PreferSynced), plain("words"));
        assert_eq!(LyricsResult::new(&words, SyncedOnly), LyricsResult::NotFound);
        let timed = candidate("4", 200.0, Some("[ar:X]\r\n[00:01.00] one\r\n[00:02.00][00:03.00]two"), None);
        assert_eq!(LyricsResult::new(&timed, PlainOnly), plain("one\ntwo"));
    }

    #[test]
    fn sidecar_path_and_content() {
        let folder = TempFolder::new();
        let audio = folder.0.join("01. Кино - Группа крови (feat. X).v2.flac");
        let target = folder.0.join("01. Кино - Группа крови (feat. X).v2.lrc");
        assert_eq!(sidecar_path(&audio), target);
        let text = "[00:01.00]Привет\r\n[00:02.00]мир\n\n";
        assert_eq!(write_sidecar(text, &audio, false), Ok(SidecarOutcome::Saved));
        assert_eq!(fs::read(&target).unwrap(), "[00:01.00]Привет\n[00:02.00]мир\n".as_bytes());
    }

    #[test]
    fn sidecar_is_only_replaced_with_overwrite() {
        let folder = TempFolder::new();
        let audio = folder.0.join("song.mp3");
        let target = folder.0.join("song.lrc");
        fs::write(&target, "mine").unwrap();
        for (text, overwrite, outcome, content) in [
            ("new", false, SidecarOutcome::Skipped, "mine"),
            (" \n", true, SidecarOutcome::Skipped, "mine"),
            ("new", true, SidecarOutcome::Saved, "new\n"),
        ] {
            assert_eq!(write_sidecar(text, &audio, overwrite), Ok(outcome));
            assert_eq!(fs::read_to_string(&target).unwrap(), content);
        }
        assert_eq!(fs::read_dir(&folder.0).unwrap().count(), 1, "a temporary file was left behind");
    }

    #[tokio::test]
    async fn tracks_with_lyrics_are_skipped_without_overwrite() {
        let folder = TempFolder::new();
        fs::write(folder.0.join("b.lrc"), "mine").unwrap();
        let server = FakeServer::new(vec![ok(record(1, 200.0, Some("[00:01.00]New"), None))]);
        let track = |name: &str, lyrics: &str| LookupTrackInput {
            id: name.into(),
            path: folder.0.join(name).to_string_lossy().into_owned(),
            file_base_name: name.into(),
            duration: 200.0,
            current: AudioMetadata {
                title: "Song".into(),
                artist: "Artist".into(),
                lyrics: lyrics.into(),
                ..Default::default()
            },
            custom_query: None,
        };
        let run = |input: LookupTrackInput, overwrite| {
            let providers = server.providers.clone();
            let options = LyricsOptions { to_tags: true, to_sidecar: true, preference: PREFER, overwrite };
            async move {
                let result = fetch_for_track(&providers, &input, options, |_| {}).await;
                (result.status, result.wants_tags, result.wants_sidecar)
            }
        };
        assert_eq!(run(track("a.mp3", "Mine"), false).await, (LyricsStatus::Synced, false, true));
        assert_eq!(run(track("b.mp3", ""), false).await, (LyricsStatus::Synced, true, false));
        assert_eq!(run(track("b.mp3", "Mine"), false).await, (LyricsStatus::Skipped, false, false));
        assert_eq!(run(track("b.mp3", "Mine"), true).await, (LyricsStatus::Synced, true, true));
    }
}
