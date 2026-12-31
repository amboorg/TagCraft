use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ArtworkPayload {
    /// Base64 data URL (e.g. "data:image/jpeg;base64,...")
    pub data_url: String,
    pub mime_type: String,
    pub width: u32,
    pub height: u32,
    pub byte_size: usize,
    pub content_hash: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct AudioMetadata {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: String,
    pub year: String,
    pub genre: String,
    pub track_number: String,
    pub track_total: String,
    pub disc_number: String,
    pub disc_total: String,
    pub bpm: String,
    pub comment: String,
    pub composer: String,
    pub isrc: String,
    #[serde(default)]
    pub label: String,
    #[serde(default)]
    pub catalog_number: String,
    /// Plain text or LRC with `[mm:ss.xx]` timestamps
    #[serde(default)]
    pub lyrics: String,
    pub artwork: Option<ArtworkPayload>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioProperties {
    pub duration: f64,
    pub bitrate_kbps: u32,
    pub sample_rate_hz: u32,
    pub channels: u8,
    pub file_size_bytes: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoadedTrack {
    pub id: String,
    pub path: String,
    pub file_name: String,
    pub file_base_name: String,
    pub parent_folder: String,
    pub format: String,
    pub properties: AudioProperties,
    pub metadata: AudioMetadata,
}

/// One portion of an import: every requested path is in one of the two lists
#[derive(Debug, Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LoadedTracks {
    pub tracks: Vec<LoadedTrack>,
    pub failed: Vec<LoadFailure>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LoadFailure {
    pub path: String,
    pub error: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SearchCandidate {
    pub id: String,
    pub source: String, // "iTunes" | "Deezer" | "MusicBrainz"
    pub metadata: AudioMetadata,
    pub artwork_url: Option<String>,
    pub thumbnail_url: Option<String>,
    pub duration: Option<f64>,
    pub score: f64,
    pub release_id: Option<String>,
    pub is_compilation: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CoverArtOption {
    pub id: String,
    pub source: String,
    pub title: String,
    pub subtitle: String,
    pub thumbnail_url: String,
    pub full_res_url: String,
}

fn default_search_mode() -> String {
    "albumFirst".into()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AutoTagOptions {
    #[serde(default = "default_search_mode")]
    pub search_mode: String,
    pub overwrite_existing_tags: bool,
    pub fetch_artwork: bool,
    pub use_itunes: bool,
    pub use_deezer: bool,
    pub use_musicbrainz_fallback: bool,
    #[serde(default)]
    pub use_discogs: bool,
    #[serde(default)]
    pub use_acoustid: bool,
    #[serde(default)]
    pub discogs_token: String,
    #[serde(default)]
    pub acoustid_api_key: String,
    #[serde(default)]
    pub bypass_cache: bool,
    pub minimum_confidence: f64,
    pub max_concurrency: usize,
}

impl Default for AutoTagOptions {
    fn default() -> Self {
        Self {
            search_mode: default_search_mode(),
            overwrite_existing_tags: true,
            fetch_artwork: true,
            use_itunes: true,
            use_deezer: true,
            use_musicbrainz_fallback: true,
            use_discogs: false,
            use_acoustid: false,
            discogs_token: String::new(),
            acoustid_api_key: String::new(),
            bypass_cache: false,
            minimum_confidence: 0.48,
            max_concurrency: 10,
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoredCredentials {
    #[serde(default)]
    pub discogs_token: String,
    #[serde(default)]
    pub acoustid_api_key: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FpcalcStatus {
    pub available: bool,
    pub path: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct AppUpdateInfo {
    pub version: String,
    pub release_url: String,
    pub download_url: String,
    pub notes: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheckResult {
    pub status: String, // "available" | "upToDate" | "rateLimited" | "error"
    pub current_version: String,
    pub update: Option<AppUpdateInfo>,
    pub message: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AlbumReleaseTrack {
    pub track_number: u32,
    pub disc_number: u32,
    pub title: String,
    pub artist: String,
    pub duration: Option<f64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct AlbumRelease {
    pub id: String,
    pub source: String,
    pub title: String,
    pub artist: String,
    pub year: String,
    pub genre: String,
    pub label: String,
    pub catalog_number: String,
    pub artwork_url: Option<String>,
    pub thumbnail_url: Option<String>,
    pub tracks: Vec<AlbumReleaseTrack>,
    pub is_compilation: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LookupTrackInput {
    pub id: String,
    pub path: String,
    pub file_base_name: String,
    pub duration: f64,
    pub current: AudioMetadata,
    pub custom_query: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackLookupResult {
    pub track_id: String,
    pub best_candidate: Option<SearchCandidate>,
    pub all_candidates: Vec<SearchCandidate>,
    pub enriched_metadata: Option<AudioMetadata>,
    pub error_message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveTrackInput {
    pub id: String,
    pub path: String,
    pub metadata: AudioMetadata,
    /// Only these fields are written, everything else in the file is preserved
    pub modified_fields: Vec<TagField>,
}

/// Mirrors the keys of `AudioMetadata` in `types.ts`
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TagField {
    Title,
    Artist,
    Album,
    AlbumArtist,
    Year,
    Genre,
    TrackNumber,
    TrackTotal,
    DiscNumber,
    DiscTotal,
    Bpm,
    Comment,
    Composer,
    Isrc,
    Label,
    CatalogNumber,
    Lyrics,
    Artwork,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveTrackOutcome {
    pub id: String,
    pub ok: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RenameTrackInput {
    pub id: String,
    pub path: String,
    pub new_file_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RenameTrackOutcome {
    pub id: String,
    pub new_path: String,
    pub new_file_name: String,
    pub ok: bool,
    pub error: Option<String>,
}
