use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Component, Path, PathBuf};

use once_cell::sync::Lazy;
use regex::{Captures, NoExpand, Regex, RegexBuilder};
use serde::{Deserialize, Serialize};

use crate::audio;
use crate::file_ops;
use crate::models::{AudioMetadata, AudioProperties, TagField};

// MARK: - Field Helpers

fn tag_field_label(field: TagField) -> &'static str {
    match field {
        TagField::Title => "Title",
        TagField::Artist => "Artist",
        TagField::Album => "Album",
        TagField::AlbumArtist => "Album Artist",
        TagField::Year => "Year",
        TagField::Genre => "Genre",
        TagField::TrackNumber => "Track",
        TagField::TrackTotal => "Total Tracks",
        TagField::DiscNumber => "Disc",
        TagField::DiscTotal => "Total Discs",
        TagField::Bpm => "BPM",
        TagField::Comment => "Comment",
        TagField::Composer => "Composer",
        TagField::Isrc => "ISRC",
        TagField::Label => "Label",
        TagField::CatalogNumber => "Catalog #",
        TagField::Lyrics => "Lyrics",
        TagField::Artwork => "Artwork",
    }
}

fn get_field_value(meta: &AudioMetadata, field: TagField) -> &str {
    match field {
        TagField::Title => &meta.title,
        TagField::Artist => &meta.artist,
        TagField::Album => &meta.album,
        TagField::AlbumArtist => &meta.album_artist,
        TagField::Year => &meta.year,
        TagField::Genre => &meta.genre,
        TagField::TrackNumber => &meta.track_number,
        TagField::TrackTotal => &meta.track_total,
        TagField::DiscNumber => &meta.disc_number,
        TagField::DiscTotal => &meta.disc_total,
        TagField::Bpm => &meta.bpm,
        TagField::Comment => &meta.comment,
        TagField::Composer => &meta.composer,
        TagField::Isrc => &meta.isrc,
        TagField::Label => &meta.label,
        TagField::CatalogNumber => &meta.catalog_number,
        TagField::Lyrics => &meta.lyrics,
        TagField::Artwork => "",
    }
}

fn set_field_value(meta: &mut AudioMetadata, field: TagField, value: String) {
    match field {
        TagField::Title => meta.title = value,
        TagField::Artist => meta.artist = value,
        TagField::Album => meta.album = value,
        TagField::AlbumArtist => meta.album_artist = value,
        TagField::Year => meta.year = value,
        TagField::Genre => meta.genre = value,
        TagField::TrackNumber => meta.track_number = value,
        TagField::TrackTotal => meta.track_total = value,
        TagField::DiscNumber => meta.disc_number = value,
        TagField::DiscTotal => meta.disc_total = value,
        TagField::Bpm => meta.bpm = value,
        TagField::Comment => meta.comment = value,
        TagField::Composer => meta.composer = value,
        TagField::Isrc => meta.isrc = value,
        TagField::Label => meta.label = value,
        TagField::CatalogNumber => meta.catalog_number = value,
        TagField::Lyrics => meta.lyrics = value,
        TagField::Artwork => {}
    }
}

// MARK: - 1. Tags from Filename / Path

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FilenamePlaceholder {
    Track,
    Disc,
    Artist,
    AlbumArtist,
    Album,
    Title,
    Year,
    Genre,
    Ignore,
}

impl FilenamePlaceholder {
    fn from_token(token: &str) -> Option<Self> {
        match token.to_ascii_lowercase().as_str() {
            "%track%" => Some(Self::Track),
            "%disc%" => Some(Self::Disc),
            "%artist%" => Some(Self::Artist),
            "%albumartist%" => Some(Self::AlbumArtist),
            "%album%" => Some(Self::Album),
            "%title%" => Some(Self::Title),
            "%year%" => Some(Self::Year),
            "%genre%" => Some(Self::Genre),
            "%ignore%" => Some(Self::Ignore),
            _ => None,
        }
    }

    fn tag_field(self) -> Option<TagField> {
        match self {
            Self::Track => Some(TagField::TrackNumber),
            Self::Disc => Some(TagField::DiscNumber),
            Self::Artist => Some(TagField::Artist),
            Self::AlbumArtist => Some(TagField::AlbumArtist),
            Self::Album => Some(TagField::Album),
            Self::Title => Some(TagField::Title),
            Self::Year => Some(TagField::Year),
            Self::Genre => Some(TagField::Genre),
            Self::Ignore => None,
        }
    }

    fn is_numeric(self) -> bool {
        matches!(self, Self::Track | Self::Disc)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FilenameParseTrackInput {
    pub id: String,
    pub path: String,
    pub file_name: String,
    pub current: AudioMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FilenameFieldChange {
    pub field: TagField,
    pub field_label: String,
    pub parsed_value: String,
    pub current_value: String,
    pub will_apply: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FilenameParsePreviewItem {
    pub id: String,
    pub file_name: String,
    pub relative_display_path: String,
    pub matched: bool,
    pub changes: Vec<FilenameFieldChange>,
    pub has_applicable_changes: bool,
    pub resulting_metadata: AudioMetadata,
}

static PARSE_TOKEN_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)%(track|disc|artist|albumartist|album|title|year|genre|ignore)%").unwrap()
});

struct CompiledSegment {
    regex: Regex,
    placeholders: Vec<FilenamePlaceholder>,
}

struct CompiledPattern {
    segments: Vec<CompiledSegment>,
}

fn compile_filename_pattern(pattern: &str) -> Option<CompiledPattern> {
    let normalized = pattern.replace('\\', "/");
    let trimmed = normalized.trim();
    if trimmed.is_empty() {
        return None;
    }

    let raw_segments: Vec<&str> = trimmed.split('/').filter(|s| !s.is_empty()).collect();
    if raw_segments.is_empty() {
        return None;
    }

    let mut segments = Vec::with_capacity(raw_segments.len());
    let mut has_capturable = false;

    for seg in raw_segments {
        let mut regex_str = String::from("^");
        let mut placeholders = Vec::new();
        let mut cursor = 0;
        let matches: Vec<_> = PARSE_TOKEN_RE.find_iter(seg).collect();

        for (idx, m) in matches.iter().enumerate() {
            if m.start() > cursor {
                regex_str.push_str(&regex::escape(&seg[cursor..m.start()]));
            }
            let placeholder = FilenamePlaceholder::from_token(m.as_str())
                .unwrap_or(FilenamePlaceholder::Ignore);
            let is_at_end = idx + 1 == matches.len() && m.end() == seg.len();

            match placeholder {
                FilenamePlaceholder::Track => regex_str.push_str(r"(\d{1,3})"),
                FilenamePlaceholder::Disc => regex_str.push_str(r"(\d{1,2})"),
                FilenamePlaceholder::Year => regex_str.push_str(r"((?:19|20)\d{2}|\d{4})"),
                FilenamePlaceholder::Artist
                | FilenamePlaceholder::AlbumArtist
                | FilenamePlaceholder::Album
                | FilenamePlaceholder::Title
                | FilenamePlaceholder::Genre
                | FilenamePlaceholder::Ignore => {
                    regex_str.push_str(if is_at_end { "(.+)" } else { "(.+?)" });
                }
            }

            if placeholder != FilenamePlaceholder::Ignore {
                has_capturable = true;
            }
            placeholders.push(placeholder);
            cursor = m.end();
        }

        if cursor < seg.len() {
            regex_str.push_str(&regex::escape(&seg[cursor..]));
        }
        regex_str.push('$');

        let regex = RegexBuilder::new(&regex_str)
            .case_insensitive(placeholders.is_empty())
            .build()
            .ok()?;

        segments.push(CompiledSegment {
            regex,
            placeholders,
        });
    }

    if !has_capturable {
        return None;
    }

    Some(CompiledPattern { segments })
}

pub fn path_components_without_extension(raw_path: &str) -> Vec<String> {
    let normalized = raw_path.replace('\\', "/");
    let mut parts: Vec<String> = normalized
        .split('/')
        .filter(|s| !s.is_empty())
        .map(|s| s.to_string())
        .collect();

    if let Some(first) = parts.first() {
        let bytes = first.as_bytes();
        if bytes.len() == 2 && bytes[1] == b':' {
            parts.remove(0);
        }
    }

    let Some(last) = parts.pop() else {
        return Vec::new();
    };
    let stem = match last.rfind('.') {
        Some(dot) if dot > 0 => last[..dot].to_string(),
        _ => last,
    };
    parts.push(stem);
    parts
}

pub fn parse_path_with_pattern(path: &str, pattern: &str) -> (bool, Vec<(TagField, String)>) {
    let Some(compiled) = compile_filename_pattern(pattern) else {
        return (false, Vec::new());
    };
    let components = path_components_without_extension(path);
    let needed = compiled.segments.len();
    if components.len() < needed {
        return (false, Vec::new());
    }

    let aligned = &components[components.len() - needed..];
    let mut extracted: Vec<(TagField, String)> = Vec::new();

    for (seg_idx, compiled_seg) in compiled.segments.iter().enumerate() {
        let value = &aligned[seg_idx];
        let Some(caps) = compiled_seg.regex.captures(value) else {
            return (false, Vec::new());
        };

        for (p_idx, placeholder) in compiled_seg.placeholders.iter().enumerate() {
            let Some(field) = placeholder.tag_field() else {
                continue;
            };
            let Some(m) = caps.get(p_idx + 1) else {
                continue;
            };
            let mut captured = m.as_str().trim().to_string();
            if placeholder.is_numeric() {
                if let Ok(n) = captured.parse::<u32>() {
                    if n > 0 {
                        captured = n.to_string();
                    }
                }
            }
            if !captured.is_empty() {
                if let Some(existing) = extracted.iter_mut().find(|(f, _)| *f == field) {
                    existing.1 = captured;
                } else {
                    extracted.push((field, captured));
                }
            }
        }
    }

    (true, extracted)
}

pub fn preview_filename_to_tags(
    tracks: &[FilenameParseTrackInput],
    pattern: &str,
    overwrite_existing: bool,
) -> Vec<FilenameParsePreviewItem> {
    let seg_count = pattern
        .replace('\\', "/")
        .split('/')
        .filter(|s| !s.is_empty())
        .count()
        .max(1);

    let field_order = [
        TagField::DiscNumber,
        TagField::TrackNumber,
        TagField::Artist,
        TagField::AlbumArtist,
        TagField::Album,
        TagField::Title,
        TagField::Year,
        TagField::Genre,
    ];

    tracks
        .iter()
        .map(|track| {
            let (matched, parsed_pairs) = parse_path_with_pattern(&track.path, pattern);
            let parts = path_components_without_extension(&track.path);
            let start = parts.len().saturating_sub(seg_count);
            let display_path = if parts.is_empty() {
                track.file_name.clone()
            } else {
                parts[start..].join("/")
            };

            let mut next_meta = track.current.clone();
            let mut changes = Vec::new();

            if matched {
                for field in field_order {
                    if let Some((_, parsed)) = parsed_pairs.iter().find(|(f, _)| *f == field) {
                        let current = get_field_value(&track.current, field).to_string();
                        let should_write =
                            (overwrite_existing || current.trim().is_empty()) && *parsed != current;
                        if should_write {
                            set_field_value(&mut next_meta, field, parsed.clone());
                        }
                        changes.push(FilenameFieldChange {
                            field,
                            field_label: tag_field_label(field).to_string(),
                            parsed_value: parsed.clone(),
                            current_value: current,
                            will_apply: should_write,
                        });
                    }
                }
            }

            let has_applicable_changes = changes.iter().any(|c| c.will_apply);
            FilenameParsePreviewItem {
                id: track.id.clone(),
                file_name: track.file_name.clone(),
                relative_display_path: display_path,
                matched,
                changes,
                has_applicable_changes,
                resulting_metadata: next_meta,
            }
        })
        .collect()
}

// MARK: - 2. Batch Find & Replace + Transform

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BatchTextFieldScope {
    AllText,
    Title,
    Artist,
    Album,
    AlbumArtist,
    Genre,
    Comment,
}

impl BatchTextFieldScope {
    fn fields(self) -> &'static [TagField] {
        match self {
            Self::AllText => &[
                TagField::Title,
                TagField::Artist,
                TagField::Album,
                TagField::AlbumArtist,
                TagField::Genre,
                TagField::Comment,
            ],
            Self::Title => &[TagField::Title],
            Self::Artist => &[TagField::Artist],
            Self::Album => &[TagField::Album],
            Self::AlbumArtist => &[TagField::AlbumArtist],
            Self::Genre => &[TagField::Genre],
            Self::Comment => &[TagField::Comment],
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BatchTextTransform {
    None,
    TitleCase,
    SentenceCase,
    Uppercase,
    Lowercase,
    TrimCollapse,
    SwapArtistTitle,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchFindReplaceOptions {
    pub scope: BatchTextFieldScope,
    pub find: String,
    pub replace: String,
    pub case_sensitive: bool,
    pub use_regex: bool,
    pub whole_word: bool,
    pub transform: BatchTextTransform,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchTextTrackInput {
    pub id: String,
    pub file_name: String,
    pub current: AudioMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct BatchFieldDiff {
    pub field: TagField,
    pub field_label: String,
    pub before: String,
    pub after: String,
    pub match_count: usize,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchTrackDiff {
    pub id: String,
    pub file_name: String,
    pub field_diffs: Vec<BatchFieldDiff>,
    pub resulting_metadata: AudioMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchFindReplacePreview {
    pub regex_error: Option<String>,
    pub total_matches: usize,
    pub affected_tracks: Vec<BatchTrackDiff>,
}

static MULTI_SPACE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s+").unwrap());
static COMBINING_MARK_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^\p{M}$").unwrap());

/// Accent stored as a separate character (decomposed Unicode, common in macOS file names)
fn is_combining_mark(ch: char) -> bool {
    !ch.is_ascii() && COMBINING_MARK_RE.is_match(ch.encode_utf8(&mut [0; 4]))
}

pub fn to_title_case(input: &str) -> String {
    let chars: Vec<char> = input.chars().collect();
    if chars.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(input.len());
    let mut start_of_word = true;

    for i in 0..chars.len() {
        let ch = chars[i];
        if is_combining_mark(ch) {
            out.push(ch);
        } else if ch.is_alphabetic() {
            if i > 0 && chars[i - 1].is_numeric() {
                // "2nd", "80s" and "2Pac" are all right as they are
                out.push(ch);
            } else if start_of_word {
                for u in ch.to_uppercase() {
                    out.push(u);
                }
            } else {
                for l in ch.to_lowercase() {
                    out.push(l);
                }
            }
            start_of_word = false;
        } else if (ch == '\'' || ch == '\u{2019}')
            && i > 0
            && i + 1 < chars.len()
            && (chars[i - 1].is_alphabetic() || is_combining_mark(chars[i - 1]))
            && chars[i + 1].is_alphabetic()
        {
            out.push(ch);
        } else {
            out.push(ch);
            start_of_word = true;
        }
    }
    out
}

pub fn to_sentence_case(input: &str) -> String {
    let lowered = input.to_lowercase();
    let mut out = String::with_capacity(lowered.len());
    let mut capitalize_next = true;
    let mut saw_sentence_punct = false;

    for ch in lowered.chars() {
        if ch.is_alphabetic() {
            if capitalize_next {
                for u in ch.to_uppercase() {
                    out.push(u);
                }
                capitalize_next = false;
            } else {
                out.push(ch);
            }
            saw_sentence_punct = false;
        } else {
            out.push(ch);
            if ch == '.' || ch == '!' || ch == '?' {
                saw_sentence_punct = true;
            } else if saw_sentence_punct && ch.is_whitespace() {
                capitalize_next = true;
                saw_sentence_punct = false;
            } else if !ch.is_whitespace() {
                saw_sentence_punct = false;
            }
        }
    }
    out
}

pub fn apply_text_transform(transform: BatchTextTransform, input: &str) -> String {
    match transform {
        BatchTextTransform::None | BatchTextTransform::SwapArtistTitle => input.to_string(),
        BatchTextTransform::Uppercase => input.to_uppercase(),
        BatchTextTransform::Lowercase => input.to_lowercase(),
        BatchTextTransform::TrimCollapse => {
            MULTI_SPACE_RE.replace_all(input, " ").trim().to_string()
        }
        BatchTextTransform::TitleCase => to_title_case(input),
        BatchTextTransform::SentenceCase => to_sentence_case(input),
    }
}

fn compile_find_regex(options: &BatchFindReplaceOptions) -> Result<Option<Regex>, String> {
    if options.find.is_empty() {
        return Ok(None);
    }

    let pattern = if options.use_regex {
        if options.whole_word {
            format!(r"\b(?:{})\b", options.find)
        } else {
            options.find.clone()
        }
    } else {
        let escaped = regex::escape(&options.find);
        if options.whole_word {
            let starts_word = options
                .find
                .chars()
                .next()
                .map(|c| c.is_alphanumeric() || c == '_')
                .unwrap_or(false);
            let ends_word = options
                .find
                .chars()
                .last()
                .map(|c| c.is_alphanumeric() || c == '_')
                .unwrap_or(false);
            format!(
                "{}{}{}",
                if starts_word { r"\b" } else { "" },
                escaped,
                if ends_word { r"\b" } else { "" }
            )
        } else {
            escaped
        }
    };

    RegexBuilder::new(&pattern)
        .case_insensitive(!options.case_sensitive)
        .build()
        .map(Some)
        .map_err(|e| e.to_string())
}

/// Expands `$0`, `$1`, `${1}` and `\$` the same way as the macOS version. The longest number that is
/// an existing group counts, so with one group `$100` is group 1 followed by "00". A `$` that does
/// not name a group stays as typed.
pub fn expand_template(template: &str, captures: &Captures) -> String {
    let chars: Vec<char> = template.chars().collect();
    let digit = |i: usize| chars.get(i).and_then(|c| c.to_digit(10)).map(|d| d as usize);
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '\\' && i + 1 < chars.len() {
            out.push(chars[i + 1]);
            i += 2;
            continue;
        }
        if chars[i] == '$' {
            let braced = chars.get(i + 1) == Some(&'{');
            let mut end = i + 1 + usize::from(braced);
            let mut group = None;
            while let Some(d) = digit(end) {
                let next = group.unwrap_or(0) * 10 + d;
                if next >= captures.len() {
                    break;
                }
                group = Some(next);
                end += 1;
            }
            let closed = !braced || chars.get(end) == Some(&'}');
            if let (Some(group), true) = (group, closed) {
                out.push_str(captures.get(group).map_or("", |m| m.as_str()));
                i = end + usize::from(braced);
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

pub fn preview_batch_find_replace(
    tracks: &[BatchTextTrackInput],
    options: &BatchFindReplaceOptions,
) -> BatchFindReplacePreview {
    let compiled_regex = match compile_find_regex(options) {
        Ok(re) => re,
        Err(err) => {
            return BatchFindReplacePreview {
                regex_error: Some(err),
                total_matches: 0,
                affected_tracks: Vec::new(),
            };
        }
    };

    let mut affected_tracks = Vec::new();
    let mut total_matches = 0usize;

    for track in tracks {
        let mut next = track.current.clone();
        let mut field_matches: HashMap<&'static str, usize> = HashMap::new();
        let mut track_matches = 0usize;

        if let Some(ref re) = compiled_regex {
            for &field in options.scope.fields() {
                let current = get_field_value(&next, field).to_string();
                let count = re.find_iter(&current).count();
                if count > 0 {
                    let replaced = if options.use_regex {
                        re.replace_all(&current, |c: &Captures| expand_template(&options.replace, c))
                            .into_owned()
                    } else {
                        re.replace_all(&current, NoExpand(options.replace.as_str()))
                            .into_owned()
                    };
                    set_field_value(&mut next, field, replaced);
                    *field_matches.entry(tag_field_label(field)).or_insert(0) += count;
                    track_matches += count;
                }
            }
        }

        if options.transform == BatchTextTransform::SwapArtistTitle {
            std::mem::swap(&mut next.artist, &mut next.title);
        } else if options.transform != BatchTextTransform::None {
            for &field in options.scope.fields() {
                let current = get_field_value(&next, field);
                let transformed = apply_text_transform(options.transform, current);
                set_field_value(&mut next, field, transformed);
            }
        }

        let mut inspected: Vec<TagField> = options.scope.fields().to_vec();
        if options.transform == BatchTextTransform::SwapArtistTitle {
            for f in [TagField::Artist, TagField::Title] {
                if !inspected.contains(&f) {
                    inspected.push(f);
                }
            }
        }

        let mut diffs = Vec::new();
        for field in inspected {
            let before = get_field_value(&track.current, field);
            let after = get_field_value(&next, field);
            if before != after {
                let label = tag_field_label(field);
                let mc = field_matches.get(label).copied().unwrap_or(1);
                diffs.push(BatchFieldDiff {
                    field,
                    field_label: label.to_string(),
                    before: before.to_string(),
                    after: after.to_string(),
                    match_count: mc,
                });
            }
        }

        if compiled_regex.is_none() {
            track_matches = diffs.len();
        }
        total_matches += track_matches;

        if !diffs.is_empty() {
            affected_tracks.push(BatchTrackDiff {
                id: track.id.clone(),
                file_name: track.file_name.clone(),
                field_diffs: diffs,
                resulting_metadata: next,
            });
        }
    }

    BatchFindReplacePreview {
        regex_error: None,
        total_matches,
        affected_tracks,
    }
}

// MARK: - 3. Organize Files into Folders

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OrganizeMode {
    Move,
    Copy,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CollisionPolicy {
    Suffix,
    Skip,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrganizeTrackInput {
    pub id: String,
    pub path: String,
    pub file_base_name: String,
    pub current: AudioMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrganizeRequest {
    pub tracks: Vec<OrganizeTrackInput>,
    pub destination_root: String,
    pub template: String,
    pub mode: OrganizeMode,
    pub collision_policy: CollisionPolicy,
    pub remove_empty_source_folders: bool,
    /// Folders the user opened: they are never removed
    #[serde(default)]
    pub opened_folders: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct OrganizePreviewItem {
    pub id: String,
    pub source_path: String,
    pub destination_path: String,
    pub relative_destination: String,
    /// "ready" | "unchanged" | "collisionSuffix" | "collisionSkip" | "invalid"
    pub status: String,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrganizeExecutionOutcome {
    pub id: String,
    pub source_path: String,
    pub destination_path: String,
    pub new_file_name: String,
    pub new_file_base_name: String,
    pub new_parent_folder: String,
    pub status: String,
    pub ok: bool,
    pub moved_or_copied: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OrganizeExecutionSummary {
    pub outcomes: Vec<OrganizeExecutionOutcome>,
    pub succeeded_count: usize,
    pub skipped_count: usize,
    pub failed_count: usize,
    pub removed_empty_folders: usize,
}

static ORGANIZE_TOKEN_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r"(?i)%(albumartist|artist|album|year|genre|disc|track|title)%").unwrap()
});
static DOUBLE_DASH_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s*-\s*-\s*").unwrap());
static LEADING_DASH_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"^\s*[\-–—]+\s*").unwrap());
static TRAILING_DASH_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s*[\-–—]+\s*$").unwrap());

fn is_windows_reserved_name(name: &str) -> bool {
    matches!(
        name.to_ascii_uppercase().as_str(),
        "CON"
            | "PRN"
            | "AUX"
            | "NUL"
            | "COM1"
            | "COM2"
            | "COM3"
            | "COM4"
            | "COM5"
            | "COM6"
            | "COM7"
            | "COM8"
            | "COM9"
            | "LPT1"
            | "LPT2"
            | "LPT3"
            | "LPT4"
            | "LPT5"
            | "LPT6"
            | "LPT7"
            | "LPT8"
            | "LPT9"
    )
}

pub fn sanitize_path_component(raw: &str) -> String {
    let no_traversal = raw.replace("..", " ");
    let mut filtered = String::with_capacity(no_traversal.len());
    for ch in no_traversal.chars() {
        let code = ch as u32;
        if code < 0x20
            || code == 0x7F
            || matches!(ch, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|')
        {
            filtered.push(' ');
        } else {
            filtered.push(ch);
        }
    }

    let step1 = DOUBLE_DASH_RE.replace_all(&filtered, " - ");
    let step2 = LEADING_DASH_RE.replace_all(&step1, "");
    let step3 = TRAILING_DASH_RE.replace_all(&step2, "");
    let step4 = MULTI_SPACE_RE.replace_all(&step3, " ");

    let mut cleaned = step4.trim().to_string();
    while cleaned.ends_with('.') || cleaned.ends_with(' ') {
        cleaned.pop();
    }
    while cleaned.starts_with('.') {
        cleaned.remove(0);
    }
    cleaned = cleaned.trim().to_string();

    if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
        return String::new();
    }

    escape_reserved_name(&cleaned)
}

/// Windows reserves these names with any extension: `CON.live` is as unusable as `CON`
fn escape_reserved_name(name: &str) -> String {
    let stem = name.split('.').next().unwrap_or_default();
    if is_windows_reserved_name(stem.trim_end()) {
        format!("{stem}_{}", &name[stem.len()..])
    } else {
        name.to_string()
    }
}

/// Last check of a complete file name for "Rename Files from Tags"
pub fn safe_file_name(name: &str) -> String {
    let single_line: String = name
        .chars()
        .map(|c| if c.is_control() || matches!(c, '/' | '\\') { ' ' } else { c })
        .collect();
    escape_reserved_name(single_line.trim())
}

fn organize_token_value(token: &str, track: &OrganizeTrackInput) -> String {
    let meta = &track.current;
    let artist = meta.artist.trim();
    let album_artist = meta.album_artist.trim();
    let album = meta.album.trim();
    let title = meta.title.trim();
    let year = audio::extract_year(&meta.year);
    let genre = meta.genre.trim();
    let disc_raw = meta.disc_number.trim();
    let track_raw = meta.track_number.trim();

    match token.to_ascii_lowercase().as_str() {
        "%albumartist%" => {
            if !album_artist.is_empty() {
                album_artist.to_string()
            } else if !artist.is_empty() {
                artist.to_string()
            } else {
                "Unknown Artist".to_string()
            }
        }
        "%artist%" => {
            if artist.is_empty() {
                "Unknown Artist".to_string()
            } else {
                artist.to_string()
            }
        }
        "%album%" => {
            if album.is_empty() {
                "Unknown Album".to_string()
            } else {
                album.to_string()
            }
        }
        "%title%" => {
            if title.is_empty() {
                track.file_base_name.clone()
            } else {
                title.to_string()
            }
        }
        "%year%" => year,
        "%genre%" => genre.to_string(),
        "%disc%" => match disc_raw.parse::<u32>() {
            Ok(d) if d > 0 => d.to_string(),
            _ => disc_raw.to_string(),
        },
        "%track%" => match track_raw.parse::<u32>() {
            Ok(t) if t > 0 => format!("{:02}", t),
            _ => track_raw.to_string(),
        },
        _ => String::new(),
    }
}

pub fn proposed_relative_components(track: &OrganizeTrackInput, template: &str) -> Vec<String> {
    let normalized = template.replace('\\', "/");
    let raw_segments: Vec<&str> = normalized
        .trim()
        .split('/')
        .filter(|s| !s.is_empty())
        .collect();

    let mut resolved = Vec::new();
    for (idx, seg) in raw_segments.iter().enumerate() {
        let is_file_segment = idx + 1 == raw_segments.len();
        let trimmed_seg = seg.trim();
        if trimmed_seg == "." || trimmed_seg == ".." {
            continue;
        }

        let mut expanded = String::new();
        let mut cursor = 0;
        for m in ORGANIZE_TOKEN_RE.find_iter(seg) {
            if m.start() > cursor {
                expanded.push_str(&seg[cursor..m.start()]);
            }
            let val = organize_token_value(m.as_str(), track)
                .replace('/', " ")
                .replace('\\', " ")
                .replace("..", " ");
            expanded.push_str(&val);
            cursor = m.end();
        }
        if cursor < seg.len() {
            expanded.push_str(&seg[cursor..]);
        }

        let clean_seg = sanitize_path_component(&expanded);
        if !clean_seg.is_empty() {
            resolved.push(clean_seg);
        } else if is_file_segment {
            let fallback = sanitize_path_component(&track.file_base_name);
            resolved.push(if fallback.is_empty() {
                "Untitled".to_string()
            } else {
                fallback
            });
        }
    }

    if resolved.is_empty() {
        let fallback = sanitize_path_component(&track.file_base_name);
        resolved.push(if fallback.is_empty() {
            "Untitled".to_string()
        } else {
            fallback
        });
    }

    if let Some(ext) = Path::new(&track.path)
        .extension()
        .map(|s| s.to_string_lossy().to_string())
        .filter(|s| !s.is_empty())
    {
        if let Some(last) = resolved.last_mut() {
            last.push('.');
            last.push_str(&ext);
        }
    }

    resolved
}

fn normalize_lexical(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for comp in path.components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

pub fn is_path_inside_root(candidate: &Path, root: &Path) -> bool {
    let norm_root = normalize_lexical(root);
    let norm_cand = normalize_lexical(candidate);
    let root_comps: Vec<_> = norm_root.components().collect();
    let cand_comps: Vec<_> = norm_cand.components().collect();
    cand_comps.len() > root_comps.len() && cand_comps[..root_comps.len()] == root_comps[..]
}

fn path_key(path: &Path) -> String {
    normalize_lexical(path)
        .to_string_lossy()
        .replace('\\', "/")
        .to_lowercase()
}

pub fn preview_organize_files(
    tracks: &[OrganizeTrackInput],
    destination_root: &str,
    template: &str,
    collision_policy: CollisionPolicy,
) -> Vec<OrganizePreviewItem> {
    let root_path = normalize_lexical(Path::new(destination_root));
    let mut claimed: HashSet<String> = HashSet::new();
    let mut items = Vec::with_capacity(tracks.len());

    for track in tracks {
        let src_path = normalize_lexical(Path::new(&track.path));
        let src_key = path_key(&src_path);
        let rel_comps = proposed_relative_components(track, template);

        let mut dest_path = root_path.clone();
        for c in &rel_comps {
            dest_path.push(c);
        }
        dest_path = normalize_lexical(&dest_path);

        if !is_path_inside_root(&dest_path, &root_path) {
            items.push(OrganizePreviewItem {
                id: track.id.clone(),
                source_path: track.path.clone(),
                destination_path: track.path.clone(),
                relative_destination: rel_comps.join("/"),
                status: "invalid".into(),
                error: Some("Destination escapes root folder".into()),
            });
            continue;
        }

        let initial_key = path_key(&dest_path);
        let is_case_rename = dest_path.file_name() != src_path.file_name()
            && file_ops::is_case_rename(&src_path, &dest_path);
        if initial_key == src_key && !is_case_rename {
            claimed.insert(initial_key);
            items.push(OrganizePreviewItem {
                id: track.id.clone(),
                source_path: track.path.clone(),
                destination_path: dest_path.to_string_lossy().to_string(),
                relative_destination: rel_comps.join("/"),
                status: "unchanged".into(),
                error: None,
            });
            continue;
        }

        let collides_disk = dest_path.exists() && !is_case_rename;
        let collides_batch = claimed.contains(&initial_key);

        if collides_disk || collides_batch {
            match collision_policy {
                CollisionPolicy::Skip => {
                    items.push(OrganizePreviewItem {
                        id: track.id.clone(),
                        source_path: track.path.clone(),
                        destination_path: dest_path.to_string_lossy().to_string(),
                        relative_destination: rel_comps.join("/"),
                        status: "collisionSkip".into(),
                        error: None,
                    });
                }
                CollisionPolicy::Suffix => {
                    let parent = dest_path.parent().unwrap_or(&root_path);
                    let stem = dest_path
                        .file_stem()
                        .map(|s| s.to_string_lossy().to_string())
                        .unwrap_or_default();
                    let ext = dest_path
                        .extension()
                        .map(|s| s.to_string_lossy().to_string())
                        .unwrap_or_default();
                    let mut suffix = 2usize;
                    let mut keeps_name;
                    let resolved_dest = loop {
                        let candidate_name = if ext.is_empty() {
                            format!("{} ({})", stem, suffix)
                        } else {
                            format!("{} ({}).{}", stem, suffix, ext)
                        };
                        let candidate = normalize_lexical(&parent.join(candidate_name));
                        let cand_key = path_key(&candidate);
                        // The file already has the suffix from an earlier run
                        keeps_name = cand_key == src_key;
                        if keeps_name || (!claimed.contains(&cand_key) && !candidate.exists()) {
                            claimed.insert(cand_key);
                            break candidate;
                        }
                        suffix += 1;
                    };

                    let mut updated_rel = rel_comps;
                    if let (Some(last), Some(fname)) =
                        (updated_rel.last_mut(), resolved_dest.file_name())
                    {
                        *last = fname.to_string_lossy().to_string();
                    }

                    items.push(OrganizePreviewItem {
                        id: track.id.clone(),
                        source_path: track.path.clone(),
                        destination_path: resolved_dest.to_string_lossy().to_string(),
                        relative_destination: updated_rel.join("/"),
                        status: if keeps_name { "unchanged" } else { "collisionSuffix" }.into(),
                        error: None,
                    });
                }
            }
        } else {
            claimed.insert(initial_key);
            items.push(OrganizePreviewItem {
                id: track.id.clone(),
                source_path: track.path.clone(),
                destination_path: dest_path.to_string_lossy().to_string(),
                relative_destination: rel_comps.join("/"),
                status: "ready".into(),
                error: None,
            });
        }
    }

    items
}

pub fn execute_organize_files(request: &OrganizeRequest) -> OrganizeExecutionSummary {
    let plan = preview_organize_files(
        &request.tracks,
        &request.destination_root,
        &request.template,
        request.collision_policy,
    );

    let mut outcomes = Vec::with_capacity(plan.len());
    let mut succeeded = 0usize;
    let mut skipped = 0usize;
    let mut failed = 0usize;
    let mut source_parents: HashSet<PathBuf> = HashSet::new();

    for item in plan {
        let src = Path::new(&item.source_path);
        let dest = Path::new(&item.destination_path);

        if item.status == "unchanged" || item.status == "collisionSkip" {
            skipped += 1;
            outcomes.push(make_outcome(&item, src, true, false, None));
            continue;
        }
        if item.status == "invalid" {
            failed += 1;
            outcomes.push(make_outcome(&item, src, false, false, item.error.clone()));
            continue;
        }

        let is_case_rename = file_ops::is_case_rename(src, dest);
        if is_case_rename && request.mode == OrganizeMode::Copy {
            // Copying a file onto itself would destroy it
            skipped += 1;
            outcomes.push(make_outcome(&item, src, true, false, None));
            continue;
        }

        // Runtime guard: never silently overwrite an existing file
        if dest.exists() && !is_case_rename {
            if request.collision_policy == CollisionPolicy::Skip {
                skipped += 1;
                let mut skipped_item = item.clone();
                skipped_item.status = "collisionSkip".into();
                outcomes.push(make_outcome(&skipped_item, src, true, false, None));
                continue;
            }
            failed += 1;
            outcomes.push(make_outcome(
                &item,
                src,
                false,
                false,
                Some("Destination file already exists".into()),
            ));
            continue;
        }

        let op_result: Result<(), String> = (|| {
            if let Some(parent) = dest.parent() {
                fs::create_dir_all(parent).map_err(|e| e.to_string())?;
            }
            match request.mode {
                OrganizeMode::Move => {
                    file_ops::move_file(src, dest).map_err(|e| e.to_string())?;
                    if let Some(parent) = src.parent() {
                        source_parents.insert(normalize_lexical(parent));
                    }
                }
                OrganizeMode::Copy => {
                    file_ops::copy_file(src, dest).map_err(|e| e.to_string())?;
                }
            }
            Ok(())
        })();

        match op_result {
            Ok(()) => {
                succeeded += 1;
                outcomes.push(make_outcome(&item, dest, true, true, None));
            }
            Err(err) => {
                failed += 1;
                outcomes.push(make_outcome(&item, src, false, false, Some(err)));
            }
        }
    }

    let removed_empty_folders =
        if request.mode == OrganizeMode::Move && request.remove_empty_source_folders {
            let opened: Vec<PathBuf> = request.opened_folders.iter().map(PathBuf::from).collect();
            prune_empty_directories(&source_parents, Path::new(&request.destination_root), &opened)
        } else {
            0
        };

    OrganizeExecutionSummary {
        outcomes,
        succeeded_count: succeeded,
        skipped_count: skipped,
        failed_count: failed,
        removed_empty_folders,
    }
}

fn make_outcome(
    item: &OrganizePreviewItem,
    effective_path: &Path,
    ok: bool,
    moved_or_copied: bool,
    error: Option<String>,
) -> OrganizeExecutionOutcome {
    let new_file_name = effective_path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let new_file_base_name = effective_path
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let new_parent_folder = effective_path
        .parent()
        .and_then(|p| p.file_name())
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();

    OrganizeExecutionOutcome {
        id: item.id.clone(),
        source_path: item.source_path.clone(),
        destination_path: effective_path.to_string_lossy().to_string(),
        new_file_name,
        new_file_base_name,
        new_parent_folder,
        status: item.status.clone(),
        ok,
        moved_or_copied,
        error,
    }
}

/// Removes source folders without user files. Inside a folder that the user opened, parents that
/// became empty go too; the opened folder itself, everything above it and the destination stay.
pub fn prune_empty_directories(
    directories: &HashSet<PathBuf>,
    destination_root: &Path,
    opened_folders: &[PathBuf],
) -> usize {
    let mut protected: HashSet<String> = opened_folders.iter().map(|p| path_key(p)).collect();
    protected.insert(path_key(destination_root));
    let mut sorted: Vec<&PathBuf> = directories.iter().collect();
    sorted.sort_by_key(|d| std::cmp::Reverse(d.components().count()));

    let mut removed = 0usize;
    for start_dir in sorted {
        let start_dir = normalize_lexical(start_dir);
        let is_inside_opened = opened_folders.iter().any(|root| {
            Path::new(&path_key(&start_dir)).starts_with(path_key(root))
        });
        for folder in start_dir.ancestors() {
            if folder.parent().is_none()
                || protected.contains(&path_key(folder))
                || !file_ops::remove_empty_folder(folder)
            {
                break;
            }
            removed += 1;
            if !is_inside_opened {
                break;
            }
        }
    }
    removed
}

// MARK: - 3b. Rename Folders In-Place

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderRenameTrackInput {
    pub id: String,
    pub path: String,
    pub current: AudioMetadata,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderRenameRequest {
    /// All loaded tracks: they name the folders and move with them
    pub tracks: Vec<FolderRenameTrackInput>,
    /// Tracks whose folders are renamed; `None` means all of them
    #[serde(default)]
    pub selected_ids: Option<Vec<String>>,
    pub template: String,
    pub collision_policy: CollisionPolicy,
    #[serde(default)]
    pub opened_folders: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FolderRenamePreviewItem {
    pub folder_path: String,
    pub parent_path: String,
    pub old_name: String,
    pub new_name: String,
    pub destination_path: String,
    /// Loaded tracks inside the folder, subfolders included
    pub track_count: usize,
    /// "ready" | "unchanged" | "collisionSuffix" | "collisionSkip" | "protected" | "mixedAlbums"
    /// | "emptyName" | "missing"
    pub status: String,
}

impl FolderRenamePreviewItem {
    fn will_rename(&self) -> bool {
        self.status == "ready" || self.status == "collisionSuffix"
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderRenameOutcome {
    pub folder_path: String,
    pub destination_path: String,
    pub old_name: String,
    pub status: String,
    pub ok: bool,
    pub renamed: bool,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RelocatedTrack {
    pub id: String,
    pub path: String,
    pub parent_folder: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderRenameSummary {
    pub outcomes: Vec<FolderRenameOutcome>,
    pub renamed_count: usize,
    pub skipped_count: usize,
    pub failed_count: usize,
    /// Every loaded track that moved with its folder
    pub tracks: Vec<RelocatedTrack>,
    pub opened_folders: Vec<String>,
}

/// Longest folder name in UTF-8 bytes, leaving room for a " (2)" suffix within the 255 of the file system
const MAX_FOLDER_NAME_BYTES: usize = 240;

static FOLDER_TOKEN_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"(?i)%(albumartist|artist|album|year|genre|disc)%").unwrap());
static EMPTY_BRACKETS_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"[\(\[\{]\s*(?:\x01[\s\-–—_,.]*)+[\)\]\}]").unwrap());

/// The distinct non-empty values, most frequent first; letter case does not make a difference
fn ranked<'a>(values: impl Iterator<Item = &'a str>) -> Vec<(String, usize)> {
    let mut found: Vec<(String, usize)> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    for value in values.map(str::trim).filter(|v| !v.is_empty()) {
        let at = *index.entry(value.to_lowercase()).or_insert_with(|| {
            found.push((value.to_string(), 0));
            found.len() - 1
        });
        found[at].1 += 1;
    }
    // Stable sort: the first value wins a tie
    found.sort_by_key(|(_, count)| std::cmp::Reverse(*count));
    found
}

fn majority(values: &[(String, usize)]) -> Option<&str> {
    let total: usize = values.iter().map(|(_, count)| count).sum();
    let (first, count) = values.first()?;
    (values.len() == 1 || count * 2 > total).then_some(first.as_str())
}

/// `None` when the template needs an album and the folder holds several without a main one
fn folder_token_values(
    tracks: &[&FolderRenameTrackInput],
    template: &str,
) -> Option<HashMap<&'static str, String>> {
    let field = |get: fn(&AudioMetadata) -> &str| ranked(tracks.iter().map(|t| get(&t.current)));
    let artists = field(|m| &m.artist);
    let album_artists = field(|m| &m.album_artist);
    let albums = field(|m| &m.album);
    if albums.len() > 1 && majority(&albums).is_none() && template.to_lowercase().contains("%album%") {
        return None;
    }

    let artist = match artists.as_slice() {
        [] => "Unknown Artist".to_string(),
        [(only, _)] => only.clone(),
        _ => "Various Artists".to_string(),
    };
    let album_artist = match album_artists.as_slice() {
        [(only, count)] if artists.is_empty() || count * 2 > tracks.len() => only.clone(),
        [_, _, ..] if artists.is_empty() => "Various Artists".to_string(),
        _ => artist.clone(),
    };
    let album = majority(&albums)
        .map(str::to_string)
        .or_else(|| albums.first().map(|a| a.0.clone()))
        .unwrap_or_else(|| "Unknown Album".to_string());

    let years: Vec<String> = tracks.iter().map(|t| audio::extract_year(&t.current.year)).collect();
    let discs: Vec<String> = tracks
        .iter()
        .map(|t| {
            let raw = t.current.disc_number.trim();
            match raw.parse::<u32>() {
                Ok(number) if number > 0 => number.to_string(),
                _ => raw.to_string(),
            }
        })
        .collect();
    let discs = ranked(discs.iter().map(String::as_str));
    let disc = match discs.as_slice() {
        [(only, _)] => only.clone(),
        _ => String::new(),
    };
    let main = |values: Vec<(String, usize)>| majority(&values).unwrap_or_default().to_string();

    Some(HashMap::from([
        ("%albumartist%", album_artist),
        ("%artist%", artist),
        ("%album%", album),
        ("%year%", main(ranked(years.iter().map(String::as_str)))),
        ("%genre%", main(field(|m| &m.genre))),
        ("%disc%", disc),
    ]))
}

/// One safe path component: separators in the template or in tags never create another folder
fn folder_name(template: &str, values: &HashMap<&'static str, String>) -> String {
    let expanded = FOLDER_TOKEN_RE.replace_all(template, |captures: &Captures| {
        let token = captures[0].to_ascii_lowercase();
        let raw = values.get(token.as_str()).map(String::as_str).unwrap_or_default();
        let value: String = raw.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
        match value.trim() {
            "" => "\u{1}".to_string(),
            trimmed => trimmed.to_string(),
        }
    });
    // Brackets that only held empty tags go with them; brackets inside a tag stay
    let cleaned = EMPTY_BRACKETS_RE.replace_all(&expanded, "").replace('\u{1}', "");

    let mut name = sanitize_path_component(&cleaned);
    if name.len() > MAX_FOLDER_NAME_BYTES {
        let mut end = MAX_FOLDER_NAME_BYTES;
        while !name.is_char_boundary(end) {
            end -= 1;
        }
        name = sanitize_path_component(&name[..end]);
    }
    name
}

fn is_same_entry(a: &Path, b: &Path) -> bool {
    a == b || (path_key(a) == path_key(b) && same_file::is_same_file(a, b).unwrap_or(false))
}

fn home_directory() -> Option<PathBuf> {
    std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
        .filter(|home| !home.is_empty())
        .map(PathBuf::from)
}

/// Drives, the home folder and everything above it, and the standard folders of the user
pub fn is_protected_folder(folder: &Path, home: Option<&Path>) -> bool {
    let folder = normalize_lexical(folder);
    if folder.parent().is_none() {
        return true;
    }
    let names: Vec<String> = folder
        .components()
        .filter_map(|c| match c {
            Component::Normal(name) => Some(name.to_string_lossy().to_lowercase()),
            _ => None,
        })
        .collect();
    let system = if cfg!(windows) {
        names.len() == 1
            && matches!(
                names[0].as_str(),
                "windows" | "program files" | "program files (x86)" | "programdata" | "users"
            )
    } else {
        // "/Users", "/Volumes" and every "/Volumes/<disk>"
        names.len() < 2 || (names.len() == 2 && names[0] == "volumes")
    };
    if system {
        return true;
    }

    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(own), Some(Ok(parent))) =
            (folder.symlink_metadata(), folder.parent().map(Path::symlink_metadata))
        {
            if own.dev() != parent.dev() {
                return true;
            }
        }
    }

    let Some(home) = home else {
        return false;
    };
    let home = normalize_lexical(home);
    let standard = [
        "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "OneDrive", "Pictures",
        "Public", "Videos",
    ];
    home.ancestors()
        .map(Path::to_path_buf)
        .chain(standard.iter().map(|name| home.join(name)))
        .any(|protected| {
            path_key(&protected) == path_key(&folder)
                || same_file::is_same_file(&protected, &folder).unwrap_or(false)
        })
}

pub fn preview_folder_renames(request: &FolderRenameRequest) -> Vec<FolderRenamePreviewItem> {
    preview_folder_renames_in(request, home_directory().as_deref())
}

/// One item per folder that holds a selected track. The name comes from all loaded tracks lying
/// directly in that folder.
fn preview_folder_renames_in(
    request: &FolderRenameRequest,
    home: Option<&Path>,
) -> Vec<FolderRenamePreviewItem> {
    let selected: Option<HashSet<&str>> = request
        .selected_ids
        .as_ref()
        .map(|ids| ids.iter().map(String::as_str).collect());
    let parents: Vec<PathBuf> = request
        .tracks
        .iter()
        .map(|t| {
            let path = normalize_lexical(Path::new(&t.path));
            path.parent().map(Path::to_path_buf).unwrap_or(path)
        })
        .collect();

    let mut folders: Vec<PathBuf> = Vec::new();
    let mut folder_index: HashMap<String, Vec<usize>> = HashMap::new();
    let find = |folders: &[PathBuf], index: &HashMap<String, Vec<usize>>, path: &Path| {
        index
            .get(&path_key(path))?
            .iter()
            .copied()
            .find(|&i| is_same_entry(&folders[i], path))
    };
    for (track, parent) in request.tracks.iter().zip(&parents) {
        if selected.as_ref().is_some_and(|ids| !ids.contains(track.id.as_str())) {
            continue;
        }
        if find(&folders, &folder_index, parent).is_none() {
            folder_index.entry(path_key(parent)).or_default().push(folders.len());
            folders.push(parent.clone());
        }
    }

    // Every loaded track counts for its own folder and for the listed folders above it
    let mut direct: Vec<Vec<&FolderRenameTrackInput>> = vec![Vec::new(); folders.len()];
    let mut counts = vec![0usize; folders.len()];
    let mut cache: HashMap<&Path, Vec<(usize, bool)>> = HashMap::new();
    for (track, parent) in request.tracks.iter().zip(&parents) {
        let hits = cache.entry(parent.as_path()).or_insert_with(|| {
            parent
                .ancestors()
                .filter_map(|a| find(&folders, &folder_index, a).map(|i| (i, a == parent.as_path())))
                .collect()
        });
        for &(index, is_parent) in hits.iter() {
            counts[index] += 1;
            if is_parent {
                direct[index].push(track);
            }
        }
    }

    let mut claimed: HashSet<String> = HashSet::new();
    let mut items = Vec::with_capacity(folders.len());
    for (number, folder) in folders.iter().enumerate() {
        let old_name = folder
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        let parent = folder.parent().unwrap_or(folder);
        let item = |status: &str, new_name: Option<&str>| FolderRenamePreviewItem {
            folder_path: folder.to_string_lossy().into_owned(),
            parent_path: parent.to_string_lossy().into_owned(),
            old_name: old_name.clone(),
            new_name: new_name.unwrap_or(&old_name).to_string(),
            destination_path: new_name
                .map(|n| parent.join(n))
                .unwrap_or_else(|| folder.clone())
                .to_string_lossy()
                .into_owned(),
            track_count: counts[number],
            status: status.to_string(),
        };

        if is_protected_folder(folder, home) {
            items.push(item("protected", None));
            continue;
        }
        if !folder.is_dir() {
            items.push(item("missing", None));
            continue;
        }
        let Some(values) = folder_token_values(&direct[number], &request.template) else {
            items.push(item("mixedAlbums", None));
            continue;
        };
        let name = folder_name(&request.template, &values);
        if name.is_empty() {
            items.push(item("emptyName", None));
            continue;
        }

        let is_free = |claimed: &HashSet<String>, component: &str| {
            let candidate = parent.join(component);
            !claimed.contains(&path_key(&candidate))
                && (is_same_entry(&candidate, folder) || candidate.symlink_metadata().is_err())
        };
        if name == old_name {
            claimed.insert(path_key(folder));
            items.push(item("unchanged", None));
        } else if is_free(&claimed, &name) {
            claimed.insert(path_key(&parent.join(&name)));
            items.push(item("ready", Some(&name)));
        } else if request.collision_policy == CollisionPolicy::Skip {
            items.push(item("collisionSkip", Some(&name)));
        } else {
            let mut suffix = 2usize;
            let resolved = loop {
                let candidate = format!("{name} ({suffix})");
                if candidate == old_name || is_free(&claimed, &candidate) {
                    break candidate;
                }
                suffix += 1;
            };
            claimed.insert(path_key(&parent.join(&resolved)));
            if resolved == old_name {
                items.push(item("unchanged", None));
            } else {
                items.push(item("collisionSuffix", Some(&resolved)));
            }
        }
    }
    items
}

fn rename_folder(src: &Path, dest: &Path) -> std::io::Result<()> {
    if !file_ops::is_case_rename(src, dest) {
        // Unix would silently replace an empty folder
        if dest.symlink_metadata().is_ok() {
            return Err(std::io::ErrorKind::AlreadyExists.into());
        }
        return file_ops::rename(src, dest);
    }
    // Only the letter case differs: go through another name in the same parent
    let id = uuid::Uuid::new_v4().simple().to_string();
    let temp = src.with_file_name(format!("tagcraft-rename-{}", &id[..8]));
    file_ops::rename(src, &temp)?;
    file_ops::rename(&temp, dest).inspect_err(|_| {
        let _ = file_ops::rename(&temp, src);
    })
}

/// Windows keeps the working folder of a process open, and "Open with" sets it to the album folder
fn leave_folders(folders: &[&str]) {
    if !cfg!(windows) {
        return;
    }
    let Ok(current) = std::env::current_dir() else {
        return;
    };
    let current = PathBuf::from(path_key(&current));
    if folders.iter().any(|f| current.starts_with(path_key(Path::new(f)))) {
        let _ = std::env::set_current_dir(std::env::temp_dir());
    }
}

pub fn execute_folder_renames(request: &FolderRenameRequest) -> FolderRenameSummary {
    execute_folder_renames_in(request, home_directory().as_deref())
}

fn execute_folder_renames_in(
    request: &FolderRenameRequest,
    home: Option<&Path>,
) -> FolderRenameSummary {
    let plan = preview_folder_renames_in(request, home);

    // Which renames carry which path; decided while the old folders still exist
    let paths: Vec<PathBuf> = request
        .tracks
        .iter()
        .map(|t| t.path.as_str())
        .chain(request.opened_folders.iter().map(String::as_str))
        .map(|p| normalize_lexical(Path::new(p)))
        .collect();
    let mut carried_by: Vec<Vec<usize>> = vec![Vec::new(); paths.len()];
    let mut known: HashMap<(usize, PathBuf), bool> = HashMap::new();
    for (plan_index, item) in plan.iter().enumerate().filter(|(_, i)| i.will_rename()) {
        let folder = Path::new(&item.folder_path);
        let depth = folder.components().count();
        for (index, path) in paths.iter().enumerate() {
            let count = path.components().count();
            // A track is inside a folder; an opened folder may be that folder itself
            if count < depth || (index < request.tracks.len() && count == depth) {
                continue;
            }
            let prefix: PathBuf = path.components().take(depth).collect();
            let matches = *known
                .entry((plan_index, prefix))
                .or_insert_with_key(|(_, prefix)| is_same_entry(prefix, folder));
            if matches {
                carried_by[index].push(plan_index);
            }
        }
    }

    // Deepest folders first, so renaming a parent never breaks the path of a child
    let mut order: Vec<usize> = (0..plan.len()).collect();
    order.sort_by_key(|&i| std::cmp::Reverse(Path::new(&plan[i].folder_path).components().count()));

    let renaming: Vec<&str> = plan
        .iter()
        .filter(|i| i.will_rename())
        .map(|i| i.folder_path.as_str())
        .collect();
    leave_folders(&renaming);

    let mut outcomes = Vec::with_capacity(plan.len());
    let mut succeeded: HashSet<usize> = HashSet::new();
    let mut skipped = 0usize;
    let mut failed = 0usize;
    for index in order {
        let item = &plan[index];
        let outcome = |ok: bool, renamed: bool, error: Option<String>| FolderRenameOutcome {
            folder_path: item.folder_path.clone(),
            destination_path: item.destination_path.clone(),
            old_name: item.old_name.clone(),
            status: item.status.clone(),
            ok,
            renamed,
            error,
        };
        if !item.will_rename() {
            skipped += 1;
            outcomes.push(outcome(true, false, None));
            continue;
        }
        match rename_folder(Path::new(&item.folder_path), Path::new(&item.destination_path)) {
            Ok(()) => {
                succeeded.insert(index);
                outcomes.push(outcome(true, true, None));
            }
            Err(e) => {
                failed += 1;
                let error = if e.kind() == std::io::ErrorKind::AlreadyExists {
                    "A folder or file with this name already exists".to_string()
                } else {
                    format!("Could not rename the folder: {e}")
                };
                outcomes.push(outcome(false, false, Some(error)));
            }
        }
    }

    let relocated: Vec<Option<PathBuf>> = paths
        .iter()
        .zip(&carried_by)
        .map(|(path, carried)| {
            let mut parts: Vec<_> = path.components().map(|c| c.as_os_str().to_owned()).collect();
            let mut changed = false;
            for &plan_index in carried.iter().filter(|i| succeeded.contains(i)) {
                let item = &plan[plan_index];
                let depth = Path::new(&item.folder_path).components().count();
                parts[depth - 1] = item.new_name.clone().into();
                changed = true;
            }
            changed.then(|| parts.iter().collect())
        })
        .collect();

    let tracks = request
        .tracks
        .iter()
        .zip(&relocated)
        .filter_map(|(track, path)| {
            let path = path.as_ref()?;
            Some(RelocatedTrack {
                id: track.id.clone(),
                path: path.to_string_lossy().into_owned(),
                parent_folder: path
                    .parent()
                    .and_then(Path::file_name)
                    .map(|n| n.to_string_lossy().into_owned())
                    .unwrap_or_default(),
            })
        })
        .collect();
    let opened_folders = request
        .opened_folders
        .iter()
        .zip(&relocated[request.tracks.len()..])
        .map(|(old, new)| {
            new.as_ref()
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|| old.clone())
        })
        .collect();

    FolderRenameSummary {
        outcomes,
        renamed_count: succeeded.len(),
        skipped_count: skipped,
        failed_count: failed,
        tracks,
        opened_folders,
    }
}

// MARK: - 4. Export Tracklist

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TracklistExportFormat {
    Csv,
    M3u8,
    Txt,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ExportTrackInput {
    pub path: String,
    pub file_name: String,
    pub file_base_name: String,
    pub format: String,
    pub properties: AudioProperties,
    pub metadata: AudioMetadata,
}

pub fn escape_csv_field(field: &str) -> String {
    if field.contains(',') || field.contains('"') || field.contains('\n') || field.contains('\r') {
        format!("\"{}\"", field.replace('"', "\"\""))
    } else {
        field.to_string()
    }
}

/// The export may only create a file of its own type, so it can never replace a track
pub fn check_export_path(path: &Path, format: TracklistExportFormat) -> Result<(), String> {
    let extension = match format {
        TracklistExportFormat::Csv => "csv",
        TracklistExportFormat::M3u8 => "m3u8",
        TracklistExportFormat::Txt => "txt",
    };
    if path.is_absolute() && path.extension().is_some_and(|e| e.eq_ignore_ascii_case(extension)) {
        return Ok(());
    }
    Err(format!("The file name must end with .{extension}"))
}

/// File content of an export. Excel needs the BOM to recognise UTF-8.
pub fn export_file_content(tracks: &[ExportTrackInput], format: TracklistExportFormat) -> String {
    let bom = if format == TracklistExportFormat::Csv { "\u{FEFF}" } else { "" };
    format!("{bom}{}", export_tracklist(tracks, format))
}

/// M3U8 and TXT hold one entry per line, so a line break inside a tag must not start a new one
fn single_line(text: &str) -> String {
    text.split(['\r', '\n']).map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ")
}

fn format_duration_mmss(duration: f64) -> String {
    if !duration.is_finite() || duration <= 0.0 {
        return String::new();
    }
    let total = duration.round() as u64;
    format!("{}:{:02}", total / 60, total % 60)
}

pub fn format_bitrate_sample_rate(bitrate_kbps: u32, sample_rate_hz: u32) -> String {
    let mut parts = Vec::new();
    if bitrate_kbps > 0 {
        parts.push(format!("{} kbps", bitrate_kbps));
    }
    if sample_rate_hz > 0 {
        let khz = sample_rate_hz as f64 / 1000.0;
        if (khz - khz.round()).abs() < 1e-6 {
            parts.push(format!("{} kHz", khz.round() as u32));
        } else {
            parts.push(format!("{:.1} kHz", khz));
        }
    }
    parts.join(" / ")
}

pub fn export_tracklist(tracks: &[ExportTrackInput], format: TracklistExportFormat) -> String {
    match format {
        TracklistExportFormat::Csv => export_csv(tracks),
        TracklistExportFormat::M3u8 => export_m3u8(tracks),
        TracklistExportFormat::Txt => export_txt(tracks),
    }
}

pub fn export_csv(tracks: &[ExportTrackInput]) -> String {
    let headers = [
        "Track",
        "Disc",
        "Artist",
        "Album Artist",
        "Title",
        "Album",
        "Year",
        "Genre",
        "Duration",
        "Format",
        "Bitrate/Sample Rate",
        "Filename",
    ];
    let mut lines = Vec::with_capacity(tracks.len() + 1);
    lines.push(
        headers
            .iter()
            .map(|h| escape_csv_field(h))
            .collect::<Vec<_>>()
            .join(","),
    );

    for track in tracks {
        let m = &track.metadata;
        let track_col = if !m.track_number.is_empty() && !m.track_total.is_empty() {
            format!("{}/{}", m.track_number, m.track_total)
        } else {
            m.track_number.clone()
        };
        let disc_col = if !m.disc_number.is_empty() && !m.disc_total.is_empty() {
            format!("{}/{}", m.disc_number, m.disc_total)
        } else {
            m.disc_number.clone()
        };
        let duration_col = format_duration_mmss(track.properties.duration);
        let tech_col = format_bitrate_sample_rate(
            track.properties.bitrate_kbps,
            track.properties.sample_rate_hz,
        );

        let row = [
            track_col.as_str(),
            disc_col.as_str(),
            m.artist.as_str(),
            m.album_artist.as_str(),
            m.title.as_str(),
            m.album.as_str(),
            m.year.as_str(),
            m.genre.as_str(),
            duration_col.as_str(),
            track.format.as_str(),
            tech_col.as_str(),
            track.file_name.as_str(),
        ];
        lines.push(
            row.iter()
                .map(|c| escape_csv_field(c))
                .collect::<Vec<_>>()
                .join(","),
        );
    }

    format!("{}\r\n", lines.join("\r\n"))
}

pub fn export_m3u8(tracks: &[ExportTrackInput]) -> String {
    let mut lines = Vec::with_capacity(tracks.len() * 2 + 1);
    lines.push("#EXTM3U".to_string());
    for track in tracks {
        let secs: i64 = if track.properties.duration.is_finite() && track.properties.duration > 0.0
        {
            track.properties.duration.round() as i64
        } else {
            -1
        };
        let artist = track.metadata.artist.trim();
        let title_raw = track.metadata.title.trim();
        let title = if title_raw.is_empty() {
            track.file_base_name.as_str()
        } else {
            title_raw
        };
        let label = if artist.is_empty() {
            title.to_string()
        } else {
            format!("{} - {}", artist, title)
        };
        lines.push(format!("#EXTINF:{},{}", secs, single_line(&label)));
        lines.push(track.path.clone());
    }
    format!("{}\n", lines.join("\n"))
}

pub fn export_txt(tracks: &[ExportTrackInput]) -> String {
    let mut lines = Vec::with_capacity(tracks.len());
    for (idx, track) in tracks.iter().enumerate() {
        let num = match track.metadata.track_number.trim().parse::<u32>() {
            Ok(n) if n > 0 => format!("{:02}", n),
            _ => format!("{:02}", idx + 1),
        };
        let artist = track.metadata.artist.trim();
        let title_raw = track.metadata.title.trim();
        let title = if title_raw.is_empty() {
            track.file_base_name.as_str()
        } else {
            title_raw
        };
        if artist.is_empty() {
            lines.push(format!("{}. {}", num, single_line(title)));
        } else {
            lines.push(format!("{}. {} - {}", num, single_line(artist), single_line(title)));
        }
    }
    if lines.is_empty() {
        String::new()
    } else {
        format!("{}\n", lines.join("\n"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn meta(title: &str, artist: &str, album: &str) -> AudioMetadata {
        AudioMetadata {
            title: title.into(),
            artist: artist.into(),
            album: album.into(),
            ..AudioMetadata::default()
        }
    }

    #[test]
    fn parse_filename_and_nested_folders_posix_and_windows() {
        let (matched, fields) = parse_path_with_pattern(
            "/Music/Pink Floyd/1973 - The Dark Side of the Moon/1-04 - Time.flac",
            "%artist%/%year% - %album%/%disc%-%track% - %title%",
        );
        assert!(matched);
        let map: HashMap<_, _> = fields.into_iter().collect();
        assert_eq!(map.get(&TagField::Artist).map(String::as_str), Some("Pink Floyd"));
        assert_eq!(map.get(&TagField::Year).map(String::as_str), Some("1973"));
        assert_eq!(
            map.get(&TagField::Album).map(String::as_str),
            Some("The Dark Side of the Moon")
        );
        assert_eq!(map.get(&TagField::DiscNumber).map(String::as_str), Some("1"));
        assert_eq!(map.get(&TagField::TrackNumber).map(String::as_str), Some("4"));
        assert_eq!(map.get(&TagField::Title).map(String::as_str), Some("Time"));

        let (w_matched, w_fields) = parse_path_with_pattern(
            r"C:\Library\Electronic\Daft Punk\02 - Aerodynamic.mp3",
            r"%genre%\%albumartist%\%track% - %title%",
        );
        assert!(w_matched);
        let wmap: HashMap<_, _> = w_fields.into_iter().collect();
        assert_eq!(wmap.get(&TagField::Genre).map(String::as_str), Some("Electronic"));
        assert_eq!(wmap.get(&TagField::AlbumArtist).map(String::as_str), Some("Daft Punk"));
        assert_eq!(wmap.get(&TagField::TrackNumber).map(String::as_str), Some("2"));
        assert_eq!(wmap.get(&TagField::Title).map(String::as_str), Some("Aerodynamic"));
    }

    #[test]
    fn parse_filename_supports_ignore_and_handles_mismatches() {
        let (matched, fields) = parse_path_with_pattern(
            "/Drops/WEB-2024 - Boards of Canada - Roygbiv.flac",
            "%ignore% - %artist% - %title%",
        );
        assert!(matched);
        assert_eq!(fields.len(), 2);

        let (no_match, empty_fields) = parse_path_with_pattern(
            "/Drops/SingleTrackWithoutDash.mp3",
            "%track% - %artist% - %title%",
        );
        assert!(!no_match);
        assert!(empty_fields.is_empty());

        // Overwrite false keeps existing non-empty fields
        let input = vec![FilenameParseTrackInput {
            id: "1".into(),
            path: "/Music/03 - Radiohead - Subterranean Homesick Alien.flac".into(),
            file_name: "03 - Radiohead - Subterranean Homesick Alien.flac".into(),
            current: meta("Existing Title", "", ""),
        }];
        let keep = preview_filename_to_tags(&input, "%track% - %artist% - %title%", false);
        assert!(keep[0].matched);
        assert_eq!(keep[0].resulting_metadata.title, "Existing Title");
        assert_eq!(keep[0].resulting_metadata.artist, "Radiohead");
        assert_eq!(keep[0].resulting_metadata.track_number, "3");

        let overwrite = preview_filename_to_tags(&input, "%track% - %artist% - %title%", true);
        assert_eq!(
            overwrite[0].resulting_metadata.title,
            "Subterranean Homesick Alien"
        );
    }

    #[test]
    fn find_replace_plain_regex_invalid_and_transforms() {
        let tracks = vec![BatchTextTrackInput {
            id: "t1".into(),
            file_name: "a.mp3".into(),
            current: AudioMetadata {
                title: "Feat. Guest (featuring someone)".into(),
                artist: "Main Artist".into(),
                album: "Dark Side (2011 Remaster)".into(),
                ..AudioMetadata::default()
            },
        }];

        // Plain whole-word replace, literal $1 NOT expanded
        let plain = preview_batch_find_replace(
            &tracks,
            &BatchFindReplaceOptions {
                scope: BatchTextFieldScope::Title,
                find: "feat".into(),
                replace: "$1ft".into(),
                case_sensitive: false,
                use_regex: false,
                whole_word: true,
                transform: BatchTextTransform::None,
            },
        );
        assert!(plain.regex_error.is_none());
        assert_eq!(plain.total_matches, 1);
        assert_eq!(
            plain.affected_tracks[0].resulting_metadata.title,
            "$1ft. Guest (featuring someone)"
        );
        assert_eq!(
            plain.affected_tracks[0].resulting_metadata.artist,
            "Main Artist"
        );

        // Regex capture group replacement ($1)
        let rx = preview_batch_find_replace(
            &tracks,
            &BatchFindReplaceOptions {
                scope: BatchTextFieldScope::Album,
                find: r"\((\d{4}) Remaster\)".into(),
                replace: "[$1]".into(),
                case_sensitive: false,
                use_regex: true,
                whole_word: false,
                transform: BatchTextTransform::None,
            },
        );
        assert!(rx.regex_error.is_none());
        assert_eq!(rx.total_matches, 1);
        assert_eq!(
            rx.affected_tracks[0].resulting_metadata.album,
            "Dark Side [2011]"
        );

        // Invalid regex returns error cleanly without panic
        let bad = preview_batch_find_replace(
            &tracks,
            &BatchFindReplaceOptions {
                scope: BatchTextFieldScope::AllText,
                find: "(unclosed[group".into(),
                replace: "x".into(),
                case_sensitive: false,
                use_regex: true,
                whole_word: false,
                transform: BatchTextTransform::None,
            },
        );
        assert!(bad.regex_error.is_some());
        assert!(bad.affected_tracks.is_empty());

        // Transforms
        assert_eq!(
            apply_text_transform(BatchTextTransform::TitleCase, "don't stop believing (live)"),
            "Don't Stop Believing (Live)"
        );
        assert_eq!(
            apply_text_transform(BatchTextTransform::TitleCase, "привет мир"),
            "Привет Мир"
        );
        assert_eq!(
            apply_text_transform(BatchTextTransform::SentenceCase, "HELLO WORLD. HOW ARE YOU?"),
            "Hello world. How are you?"
        );
        assert_eq!(
            apply_text_transform(BatchTextTransform::Uppercase, "daft punk"),
            "DAFT PUNK"
        );
        assert_eq!(
            apply_text_transform(BatchTextTransform::Lowercase, "DAFT PUNK"),
            "daft punk"
        );
        assert_eq!(
            apply_text_transform(BatchTextTransform::TrimCollapse, "  Hello   world \t test  "),
            "Hello world test"
        );

        // Swap Artist <-> Title
        let swap = preview_batch_find_replace(
            &[BatchTextTrackInput {
                id: "s1".into(),
                file_name: "s.mp3".into(),
                current: meta("Daft Punk", "Harder Better", ""),
            }],
            &BatchFindReplaceOptions {
                scope: BatchTextFieldScope::Title,
                find: String::new(),
                replace: String::new(),
                case_sensitive: false,
                use_regex: false,
                whole_word: false,
                transform: BatchTextTransform::SwapArtistTitle,
            },
        );
        assert_eq!(swap.affected_tracks[0].resulting_metadata.artist, "Daft Punk");
        assert_eq!(swap.affected_tracks[0].resulting_metadata.title, "Harder Better");
    }

    #[test]
    fn organize_sanitization_traversal_collisions_and_empty_prune() {
        assert_eq!(sanitize_path_component(r#"AC/DC: "Live" *?<>|..."#), "AC DC Live");
        assert_eq!(sanitize_path_component("CON"), "CON_");
        assert_eq!(sanitize_path_component(".."), "");
        assert_eq!(sanitize_path_component("  Album...  "), "Album");

        // Fallback to Unknown Artist / Unknown Album
        let untagged = OrganizeTrackInput {
            id: "u1".into(),
            path: "/inbox/song.flac".into(),
            file_base_name: "song".into(),
            current: AudioMetadata::default(),
        };
        assert_eq!(
            proposed_relative_components(&untagged, "%albumartist%/%year% - %album%/%track% - %title%"),
            vec!["Unknown Artist", "Unknown Album", "song.flac"]
        );

        // Traversal protection
        let evil = OrganizeTrackInput {
            id: "e1".into(),
            path: "/inbox/evil.mp3".into(),
            file_base_name: "evil".into(),
            current: meta("../../etc/passwd", "../Outside", r"..\..\Hack"),
        };
        let preview = preview_organize_files(
            &[evil],
            "/tmp/music_root",
            "../../%artist%/%album%/%title%",
            CollisionPolicy::Suffix,
        );
        assert_eq!(preview.len(), 1);
        assert!(is_path_inside_root(
            Path::new(&preview[0].destination_path),
            Path::new("/tmp/music_root")
        ));
        assert!(!preview[0].destination_path.contains(".."));

        // Real filesystem move + batch collision + empty folder pruning
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let temp_base = std::env::temp_dir().join(format!("tagcraft_org_test_{}", nonce));
        let src_dir = temp_base.join("Inbox").join("SubFolder");
        let keep_dir = temp_base.join("InboxKeep");
        let dest_root = temp_base.join("Library");
        fs::create_dir_all(&src_dir).unwrap();
        fs::create_dir_all(&keep_dir).unwrap();
        fs::create_dir_all(&dest_root).unwrap();

        let file_a = src_dir.join("a.flac");
        let file_b = src_dir.join("b.flac");
        let file_c = keep_dir.join("c.flac");
        let extra = keep_dir.join("notes.txt");
        fs::write(&file_a, b"audio-a").unwrap();
        fs::write(&file_b, b"audio-b").unwrap();
        fs::write(&file_c, b"audio-c").unwrap();
        fs::write(&extra, b"keep").unwrap();

        let make_org = |id: &str, p: &Path, title: &str, track: &str| OrganizeTrackInput {
            id: id.into(),
            path: p.to_string_lossy().to_string(),
            file_base_name: p.file_stem().unwrap().to_string_lossy().to_string(),
            current: AudioMetadata {
                title: title.into(),
                artist: "Artist".into(),
                album: "Debut".into(),
                year: "2020".into(),
                track_number: track.into(),
                ..AudioMetadata::default()
            },
        };
        let tracks = vec![
            make_org("a", &file_a, "Intro", "1"),
            make_org("b", &file_b, "Intro", "1"),
            make_org("c", &file_c, "Outro", "2"),
        ];

        // Skip policy flags second identical destination
        let skip_plan = preview_organize_files(
            &tracks[..2],
            &dest_root.to_string_lossy(),
            "%artist%/%year% - %album%/%track% - %title%",
            CollisionPolicy::Skip,
        );
        assert_eq!(skip_plan[0].status, "ready");
        assert_eq!(skip_plan[1].status, "collisionSkip");

        // Suffix policy + move + remove empty source folders
        let summary = execute_organize_files(&OrganizeRequest {
            tracks,
            destination_root: dest_root.to_string_lossy().to_string(),
            template: "%artist%/%year% - %album%/%track% - %title%".into(),
            mode: OrganizeMode::Move,
            collision_policy: CollisionPolicy::Suffix,
            remove_empty_source_folders: true,
            opened_folders: vec![],
        });
        assert_eq!(summary.succeeded_count, 3);
        assert_eq!(summary.failed_count, 0);
        assert!(dest_root.join("Artist/2020 - Debut/01 - Intro.flac").exists());
        assert!(dest_root.join("Artist/2020 - Debut/01 - Intro (2).flac").exists());
        assert!(dest_root.join("Artist/2020 - Debut/02 - Outro.flac").exists());
        assert!(!src_dir.exists());
        assert!(keep_dir.exists());
        assert!(extra.exists());

        let _ = fs::remove_dir_all(&temp_base);
    }

    #[test]
    fn export_csv_m3u8_txt() {
        let tracks = vec![
            ExportTrackInput {
                path: "/Music/01 - Air.flac".into(),
                file_name: "01 - Air.flac".into(),
                file_base_name: "01 - Air".into(),
                format: "FLAC".into(),
                properties: AudioProperties {
                    duration: 320.0,
                    bitrate_kbps: 1024,
                    sample_rate_hz: 44100,
                    channels: 2,
                    file_size_bytes: 0,
                },
                metadata: AudioMetadata {
                    title: "Hello, \"World\"".into(),
                    artist: "Daft Punk".into(),
                    album: "Discovery".into(),
                    album_artist: "Daft Punk".into(),
                    year: "2001".into(),
                    genre: "Electronic".into(),
                    track_number: "1".into(),
                    track_total: "14".into(),
                    disc_number: "1".into(),
                    disc_total: "1".into(),
                    ..AudioMetadata::default()
                },
            },
            ExportTrackInput {
                path: "/Music/02 - Track Two.mp3".into(),
                file_name: "02 - Track Two.mp3".into(),
                file_base_name: "02 - Track Two".into(),
                format: "MP3".into(),
                properties: AudioProperties {
                    duration: 258.0,
                    bitrate_kbps: 320,
                    sample_rate_hz: 48000,
                    channels: 2,
                    file_size_bytes: 0,
                },
                metadata: AudioMetadata {
                    title: "Nightcall".into(),
                    album: "OutRun".into(),
                    ..AudioMetadata::default()
                },
            },
        ];

        // CSV (RFC 4180)
        let csv = export_csv(&tracks);
        assert!(csv.contains("\r\n"));
        let rows: Vec<&str> = csv.split("\r\n").filter(|s| !s.is_empty()).collect();
        assert_eq!(rows.len(), 3);
        assert_eq!(
            rows[0],
            "Track,Disc,Artist,Album Artist,Title,Album,Year,Genre,Duration,Format,Bitrate/Sample Rate,Filename"
        );
        assert!(rows[1].contains("\"Hello, \"\"World\"\"\""));
        assert!(rows[1].contains("5:20,FLAC,1024 kbps / 44.1 kHz,01 - Air.flac"));
        assert!(rows[2].contains("4:18,MP3,320 kbps / 48 kHz,02 - Track Two.mp3"));

        // M3U8
        let m3u = export_m3u8(&tracks);
        let m3u_lines: Vec<&str> = m3u.lines().collect();
        assert_eq!(m3u_lines[0], "#EXTM3U");
        assert_eq!(m3u_lines[1], "#EXTINF:320,Daft Punk - Hello, \"World\"");
        assert_eq!(m3u_lines[2], "/Music/01 - Air.flac");
        assert_eq!(m3u_lines[3], "#EXTINF:258,Nightcall");
        assert_eq!(m3u_lines[4], "/Music/02 - Track Two.mp3");

        // TXT
        let txt = export_txt(&tracks);
        let txt_lines: Vec<&str> = txt.lines().collect();
        assert_eq!(txt_lines[0], "01. Daft Punk - Hello, \"World\"");
        assert_eq!(txt_lines[1], "02. Nightcall");
    }

    fn organize(files: &[&Path], titles: &[&str], root: &Path, opened: Vec<String>) -> OrganizeExecutionSummary {
        let tracks = files
            .iter()
            .zip(titles)
            .map(|(file, title)| OrganizeTrackInput {
                id: title.to_string(),
                path: file.to_string_lossy().into(),
                file_base_name: file.file_stem().unwrap().to_string_lossy().into(),
                current: meta(title, "", ""),
            })
            .collect();
        execute_organize_files(&OrganizeRequest {
            tracks,
            destination_root: root.to_string_lossy().into(),
            template: "%title%".into(),
            mode: OrganizeMode::Move,
            collision_policy: CollisionPolicy::Suffix,
            remove_empty_source_folders: true,
            opened_folders: opened,
        })
    }

    #[test]
    fn organize_handles_case_rename_rerun_and_opened_folder() {
        let base = std::env::temp_dir().join(format!("tagcraft-v142-{}", uuid::Uuid::new_v4()));
        let make = |name: &str| {
            let path = base.join(name);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(&path, name).unwrap();
            path
        };
        let names = |folder: &str| -> Vec<String> {
            let mut names: Vec<String> = fs::read_dir(base.join(folder))
                .unwrap()
                .map(|e| e.unwrap().file_name().to_string_lossy().into())
                .collect();
            names.sort();
            names
        };

        let track = make("case/track.flac");
        let summary = organize(&[&track], &["Track"], &base.join("case"), vec![]);
        assert_eq!(summary.failed_count, 0);
        assert_eq!(names("case"), ["Track.flac"]);

        let (a, b) = (make("again/Song.flac"), make("again/Song (2).flac"));
        let summary = organize(&[&a, &b], &["Song", "Song"], &base.join("again"), vec![]);
        assert_eq!((summary.failed_count, summary.skipped_count), (0, 2));
        assert_eq!(names("again"), ["Song (2).flac", "Song.flac"]);

        let deep = make("opened/Artist/Album/x.flac");
        let opened = vec![base.join("opened").to_string_lossy().into()];
        assert_eq!(organize(&[&deep], &["x"], &base.join("dest"), opened).removed_empty_folders, 2);
        assert!(base.join("opened").exists());

        // Without an opened folder only the folder of the file itself goes
        let single = make("parent/folder/y.flac");
        assert_eq!(organize(&[&single], &["y"], &base.join("dest"), vec![]).removed_empty_folders, 1);
        assert!(base.join("parent").exists());
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn regex_template_names_case_and_export_details() {
        for (find, text, template, expected) in [
            (r"(\d+)", "12 x", "$1abc", "12abc x"),
            (r"(\w+) (\w+)", "a b", "$1_$2", "a_b"),
            (r"(\d+)", "12", "$100", "1200"),
            (r"\d+", "12", "$100", "$100"),
            (r"(\d+)", "12", r"\$5", "$5"),
            (r"(\d+)", "12", "${1}0 $0", "120 12"),
        ] {
            let re = Regex::new(find).unwrap();
            assert_eq!(re.replace_all(text, |c: &Captures| expand_template(template, c)), expected, "{template}");
        }
        for (input, expected) in [
            ("2nd of the 80s", "2nd Of The 80s"),
            ("don't STOP", "Don't Stop"),
            ("bjo\u{308}rk", "Bjo\u{308}rk"),
            ("вои\u{306}на", "Вои\u{306}на"),
        ] {
            assert_eq!(to_title_case(input), expected);
        }
        assert_eq!(sanitize_path_component("CON.live"), "CON_.live");
        assert_eq!(safe_file_name("CON.flac"), "CON_.flac");
        assert_eq!(safe_file_name("a\nb.flac"), "a b.flac");
        assert_eq!(single_line("a\r\nb"), "a b");
        assert!(export_file_content(&[], TracklistExportFormat::Csv).starts_with('\u{FEFF}'));
    }
}

#[cfg(test)]
mod folder_tests {
    use super::*;

    struct Tree(PathBuf);

    impl Tree {
        fn new() -> Self {
            let path = std::env::temp_dir().join(format!("tagcraft-folders-{}", uuid::Uuid::new_v4()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn path(&self, name: &str) -> PathBuf {
            name.split('/').fold(self.0.clone(), |path, part| path.join(part))
        }

        fn file(&self, name: &str) -> String {
            let path = self.path(name);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(&path, name).unwrap();
            path.to_string_lossy().into_owned()
        }

        /// `tags`: artist, album, album artist, year
        fn track(&self, name: &str, tags: [&str; 4]) -> FolderRenameTrackInput {
            FolderRenameTrackInput {
                id: name.to_string(),
                path: self.file(name),
                current: AudioMetadata {
                    artist: tags[0].into(),
                    album: tags[1].into(),
                    album_artist: tags[2].into(),
                    year: tags[3].into(),
                    ..Default::default()
                },
            }
        }

        fn names(&self, folder: &str) -> Vec<String> {
            let path = if folder.is_empty() { self.0.clone() } else { self.path(folder) };
            let mut names: Vec<String> = fs::read_dir(path)
                .unwrap()
                .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
                .collect();
            names.sort();
            names
        }
    }

    impl Drop for Tree {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn request(tracks: &[FolderRenameTrackInput], template: &str) -> FolderRenameRequest {
        FolderRenameRequest {
            tracks: tracks.to_vec(),
            selected_ids: None,
            template: template.into(),
            collision_policy: CollisionPolicy::Suffix,
            opened_folders: Vec::new(),
        }
    }

    fn preview(tracks: &[FolderRenameTrackInput], template: &str) -> Vec<FolderRenamePreviewItem> {
        preview_folder_renames(&request(tracks, template))
    }

    fn first_name(tracks: &[FolderRenameTrackInput], template: &str) -> String {
        preview(tracks, template)[0].new_name.clone()
    }

    #[test]
    fn one_rename_per_folder_keeps_sidecars_and_relocates_every_track() {
        let tree = Tree::new();
        let tracks: Vec<_> = (1..=3)
            .map(|n| tree.track(&format!("old/0{n}.flac"), ["Band", "Record", "", "1999-05-01"]))
            .collect();
        for name in ["old/cover.jpg", "old/01.lrc", "old/rip.log", "old/Scans/back.png"] {
            tree.file(name);
        }
        let mut wanted = request(&tracks, "%albumartist% - %album% (%year%)");
        // Only one track is selected: its whole folder moves, and all loaded tracks with it
        wanted.selected_ids = Some(vec![tracks[1].id.clone()]);
        wanted.opened_folders = vec![tree.path("old").to_string_lossy().into_owned()];

        let items = preview_folder_renames(&wanted);
        assert_eq!(items.len(), 1);
        assert_eq!((items[0].new_name.as_str(), items[0].track_count), ("Band - Record (1999)", 3));
        assert_eq!(items[0].status, "ready");
        assert_eq!(tree.names(""), ["old"], "a preview renames nothing");

        let summary = execute_folder_renames(&wanted);
        assert_eq!((summary.renamed_count, summary.failed_count), (1, 0));
        assert_eq!(tree.names(""), ["Band - Record (1999)"]);
        assert_eq!(
            tree.names("Band - Record (1999)"),
            ["01.flac", "01.lrc", "02.flac", "03.flac", "Scans", "cover.jpg", "rip.log"]
        );
        assert_eq!(summary.tracks.len(), 3);
        assert!(summary
            .tracks
            .iter()
            .all(|t| Path::new(&t.path).is_file() && t.parent_folder == "Band - Record (1999)"));
        assert!(Path::new(&summary.opened_folders[0]).ends_with("Band - Record (1999)"));
    }

    #[test]
    fn folder_tags_and_empty_values() {
        let tree = Tree::new();
        let compilation = [
            tree.track("a/1.flac", ["One", "Hits", "", ""]),
            tree.track("a/2.flac", ["Two", "Hits", "", ""]),
        ];
        assert_eq!(first_name(&compilation, "%albumartist% - %album%"), "Various Artists - Hits");

        let shared = [
            tree.track("b/1.flac", ["One", "Hits", "DJ", ""]),
            tree.track("b/2.flac", ["Two", "Hits", "DJ", ""]),
        ];
        assert_eq!(first_name(&shared, "%albumartist% - %album%"), "DJ - Hits");

        let bare = [tree.track("c/1.flac", ["", "", "", ""])];
        for template in ["%albumartist% - %album% (%year%)", "[%year%] %artist% - %year% - %album%"] {
            assert_eq!(first_name(&bare, template), "Unknown Artist - Unknown Album");
        }
        assert_eq!(preview(&bare, "%year%")[0].status, "emptyName");

        // Brackets that belong to a tag stay
        let brackets = [tree.track("d/1.flac", ["Sigur", "( )", "", ""])];
        assert_eq!(first_name(&brackets, "%album% (%year%)"), "( )");

        let mixed = [
            tree.track("e/1.flac", ["One", "First", "", ""]),
            tree.track("e/2.flac", ["One", "Second", "", ""]),
        ];
        assert_eq!(preview(&mixed, "%album%")[0].status, "mixedAlbums");
        assert_eq!(first_name(&mixed, "%artist%"), "One");
    }

    #[test]
    fn case_only_rename() {
        let tree = Tree::new();
        let tracks = [tree.track("demo/1.flac", ["", "Demo", "", ""])];
        tree.file("demo/cover.jpg");
        assert_eq!(preview(&tracks, "%album%")[0].status, "ready");

        let summary = execute_folder_renames(&request(&tracks, "%album%"));
        assert_eq!((summary.renamed_count, summary.failed_count), (1, 0));
        assert_eq!(tree.names(""), ["Demo"]);
        assert_eq!(tree.names("Demo"), ["1.flac", "cover.jpg"]);
        assert_eq!(summary.tracks[0].parent_folder, "Demo");
    }

    #[test]
    fn collisions_are_skipped_or_numbered() {
        let tree = Tree::new();
        tree.file("Album/keep.txt");
        let tracks = [
            tree.track("x/1.flac", ["", "Album", "", ""]),
            tree.track("y/1.flac", ["", "Album", "", ""]),
        ];

        let mut skip = request(&tracks, "%album%");
        skip.collision_policy = CollisionPolicy::Skip;
        assert!(preview_folder_renames(&skip).iter().all(|i| i.status == "collisionSkip"));
        assert_eq!(execute_folder_renames(&skip).skipped_count, 2);
        assert_eq!(tree.names(""), ["Album", "x", "y"]);

        let items = preview(&tracks, "%album%");
        let found: Vec<_> = items.iter().map(|i| (i.new_name.as_str(), i.status.as_str())).collect();
        assert_eq!(found, [("Album (2)", "collisionSuffix"), ("Album (3)", "collisionSuffix")]);
        assert_eq!(execute_folder_renames(&request(&tracks, "%album%")).renamed_count, 2);
        assert_eq!(tree.names(""), ["Album", "Album (2)", "Album (3)"]);
        assert_eq!(tree.names("Album"), ["keep.txt"], "folders are never merged");

        // A second run keeps the number
        let mut again = tracks[0].clone();
        again.path = tree.path("Album (2)/1.flac").to_string_lossy().into_owned();
        assert_eq!(preview(&[again], "%album%")[0].status, "unchanged");
    }

    #[test]
    fn nested_folders_are_renamed_deepest_first() {
        let tree = Tree::new();
        let mut tracks = [
            tree.track("Album/intro.flac", ["", "Record", "", ""]),
            tree.track("Album/CD1/1.flac", ["", "Record", "", ""]),
        ];
        tracks[1].current.disc_number = "1".into();
        tree.file("Album/CD1/disc.cue");
        let mut wanted = request(&tracks, "%album% %disc%");
        wanted.opened_folders = vec![tree.path("Album/CD1").to_string_lossy().into_owned()];

        let summary = execute_folder_renames(&wanted);
        assert_eq!((summary.renamed_count, summary.failed_count), (2, 0));
        let order: Vec<_> = summary.outcomes.iter().map(|o| o.old_name.as_str()).collect();
        assert_eq!(order, ["CD1", "Album"]);
        assert_eq!(tree.names(""), ["Record"]);
        assert_eq!(tree.names("Record"), ["Record 1", "intro.flac"]);
        assert_eq!(tree.names("Record/Record 1"), ["1.flac", "disc.cue"]);
        assert!(summary.tracks.iter().all(|t| Path::new(&t.path).is_file()));
        assert!(Path::new(&summary.opened_folders[0]).is_dir());
    }

    #[test]
    fn names_are_sanitized_and_important_folders_protected() {
        let tree = Tree::new();
        let tracks = [tree.track("in/1.flac", ["AC/DC", r#"..\Up: "Live"?..."#, "", ""])];
        let item = preview(&tracks, "%artist%/%album%\\x").remove(0);
        assert_eq!(item.new_name, "AC DC Up Live . x");
        assert_eq!(Path::new(&item.destination_path).parent(), Some(Path::new(&item.parent_path)));
        assert_eq!(first_name(&tracks, "CON"), "CON_");
        assert_eq!(preview(&tracks, "..")[0].status, "emptyName");
        assert!(first_name(&tracks, &"я".repeat(300)).len() <= MAX_FOLDER_NAME_BYTES);

        let (home, protected, allowed): (&str, Vec<&str>, Vec<&str>) = if cfg!(windows) {
            (
                r"C:\Users\someone",
                vec![r"C:\", r"C:\Users", r"C:\Windows", r"C:\Users\Someone", r"C:\Users\someone\Music", r"\\server\share\"],
                vec![r"D:\Album", r"C:\Users\someone\Music\Album"],
            )
        } else {
            (
                "/Users/someone",
                vec!["/", "/Users", "/Volumes", "/Volumes/Disk", "/Users/someone", "/Users/Someone/Music"],
                vec!["/Volumes/Disk/Album", "/Users/someone/Music/Album"],
            )
        };
        for path in protected {
            assert!(is_protected_folder(Path::new(path), Some(Path::new(home))), "{path}");
        }
        for path in allowed {
            assert!(!is_protected_folder(Path::new(path), Some(Path::new(home))), "{path}");
        }

        let summary = execute_folder_renames_in(&request(&tracks, "%album%"), Some(&tree.path("in")));
        assert_eq!(summary.renamed_count, 0);
        assert_eq!(summary.outcomes[0].status, "protected");
        assert_eq!(tree.names(""), ["in"]);
    }
}
