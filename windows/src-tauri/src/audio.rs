use std::collections::hash_map::DefaultHasher;
use std::collections::HashSet;
use std::fs;
use std::hash::{Hash, Hasher};
use std::io::Cursor;
use std::path::{Path, PathBuf};

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use image::imageops::FilterType;
use image::ImageFormat;
use lofty::file::{AudioFile, FileType, TaggedFileExt};
use lofty::picture::PictureType;
use lofty::probe::Probe;
use lofty::tag::{Accessor, ItemKey, Tag, TagType};
use uuid::Uuid;
use walkdir::WalkDir;

use crate::batch_tools::safe_file_name;
use crate::file_ops;
use crate::id3_raw::{self, Container};
use crate::models::{
    ArtworkPayload, AudioMetadata, AudioProperties, LoadedTrack, RenameTrackInput,
    RenameTrackOutcome, SaveTrackInput, SaveTrackOutcome,
};
use crate::tag_writer;

const SUPPORTED_EXTS: &[&str] = &[
    "mp3", "flac", "m4a", "mp4", "m4b", "alac", "wav", "wave", "aif", "aiff", "aifc", "ogg", "oga",
    "opus",
];

pub fn is_supported_audio(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|e| SUPPORTED_EXTS.contains(&e.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

pub fn format_label(path: &Path) -> String {
    match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .as_deref()
    {
        Some("mp3") => "MP3".into(),
        Some("flac") => "FLAC".into(),
        Some("m4a" | "mp4" | "m4b" | "alac") => "M4A".into(),
        Some("wav" | "wave") => "WAV".into(),
        Some("aif" | "aiff" | "aifc") => "AIFF".into(),
        Some("ogg" | "oga") => "OGG".into(),
        Some("opus") => "OPUS".into(),
        Some(other) => other.to_uppercase(),
        None => "AUDIO".into(),
    }
}

pub fn collect_audio_paths(input_paths: &[String]) -> Vec<PathBuf> {
    let mut results = Vec::new();
    // A folder can be dropped together with its own files, and links can lead to the same file
    let mut seen = HashSet::new();
    let mut is_new =
        |path: &PathBuf| seen.insert(fs::canonicalize(path).unwrap_or_else(|_| path.clone()));
    for raw in input_paths {
        let p = Path::new(raw);
        if !p.exists() {
            continue;
        }
        if p.is_dir() {
            let mut folder_files: Vec<PathBuf> = WalkDir::new(p)
                .into_iter()
                .filter_map(|e| e.ok())
                .filter(|e| e.file_type().is_file())
                .filter_map(|e| {
                    let path = e.into_path();
                    if is_supported_audio(&path) {
                        Some(path)
                    } else {
                        file_ops::remove_stale_temp_file(&path);
                        None
                    }
                })
                .collect();
            folder_files.sort();
            results.extend(folder_files.into_iter().filter(|f| is_new(f)));
        } else if is_supported_audio(p) {
            results.extend(Some(p.to_path_buf()).filter(|f| is_new(f)));
        }
    }
    results
}

pub fn compute_hash(bytes: &[u8]) -> String {
    let mut hasher = DefaultHasher::new();
    bytes.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

pub fn build_artwork_payload(raw: &[u8], hint_mime: Option<&str>) -> Option<ArtworkPayload> {
    if raw.len() < 32 {
        return None;
    }
    // Only the header is read: decoding every cover would take most of the import time
    let (width, height) = image::ImageReader::new(std::io::Cursor::new(raw))
        .with_guessed_format()
        .ok()
        .and_then(|reader| reader.into_dimensions().ok())
        .unwrap_or((0, 0));

    let mime = hint_mime
        .filter(|m| !m.is_empty() && m.contains('/'))
        .map(|s| s.to_string())
        .unwrap_or_else(|| detect_mime(raw).to_string());

    let encoded = BASE64.encode(raw);
    let data_url = format!("data:{};base64,{}", mime, encoded);
    Some(ArtworkPayload {
        data_url,
        mime_type: mime,
        width,
        height,
        byte_size: raw.len(),
        content_hash: compute_hash(raw),
    })
}

pub fn normalize_image_for_embedding(raw: &[u8], max_dim: u32) -> Result<(Vec<u8>, String), String> {
    let img = image::load_from_memory(raw).map_err(|e| format!("Invalid image: {}", e))?;
    let detected = detect_mime(raw);
    let needs_convert = detected != "image/jpeg" && detected != "image/png";
    let needs_resize = img.width().max(img.height()) > max_dim && max_dim > 0;

    if !needs_convert && !needs_resize {
        return Ok((raw.to_vec(), detected.to_string()));
    }

    let resized = if needs_resize {
        img.resize(max_dim, max_dim, FilterType::Lanczos3)
    } else {
        img
    };

    let mut out = Cursor::new(Vec::new());
    resized
        .to_rgb8()
        .write_to(&mut out, ImageFormat::Jpeg)
        .map_err(|e| format!("Failed to encode JPEG: {}", e))?;
    Ok((out.into_inner(), "image/jpeg".to_string()))
}

pub fn detect_mime(bytes: &[u8]) -> &'static str {
    if bytes.len() >= 8 && bytes[0..4] == [0x89, 0x50, 0x4E, 0x47] {
        "image/png"
    } else if bytes.len() >= 3 && bytes[0..3] == [0xFF, 0xD8, 0xFF] {
        "image/jpeg"
    } else if bytes.len() >= 4 && bytes[0..4] == [0x52, 0x49, 0x46, 0x46] {
        "image/webp"
    } else {
        "image/jpeg"
    }
}

pub fn load_track(path: &Path) -> Result<LoadedTrack, String> {
    let file_size = fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    let tagged_file = Probe::open(path)
        .map_err(|e| format!("Failed to open file: {}", e))?
        .read()
        .map_err(|e| format!("Failed to read tags: {}", e))?;

    let props = tagged_file.properties();
    let audio_props = AudioProperties {
        duration: props.duration().as_secs_f64(),
        bitrate_kbps: props.audio_bitrate().unwrap_or(0),
        sample_rate_hz: props.sample_rate().unwrap_or(0),
        channels: props.channels().unwrap_or(0),
        file_size_bytes: file_size,
    };

    let mut meta = AudioMetadata::default();
    if let Some(tag) = tagged_file
        .primary_tag()
        .or_else(|| tagged_file.first_tag())
    {
        meta.title = joined(tag, &ItemKey::TrackTitle);
        meta.artist = joined(tag, &ItemKey::TrackArtist);
        meta.album = joined(tag, &ItemKey::AlbumTitle);
        meta.genre = joined(tag, &ItemKey::Genre);
        // Comments with a description hold data of other programs, e.g. iTunSMPB
        meta.comment = tag
            .get_items(&ItemKey::Comment)
            .find(|i| i.description().is_empty())
            .and_then(|i| i.value().text())
            .unwrap_or_default()
            .to_string();

        if let Some(y) = tag.year() {
            if y > 0 {
                meta.year = y.to_string();
            }
        }
        if meta.year.is_empty() {
            if let Some(date) = tag.get_string(&ItemKey::RecordingDate) {
                meta.year = extract_year(date);
            }
        }

        if let Some(n) = tag.track().filter(|&n| n > 0) {
            meta.track_number = n.to_string();
        }
        if let Some(t) = tag.track_total().filter(|&t| t > 0) {
            meta.track_total = t.to_string();
        }
        if let Some(d) = tag.disk().filter(|&d| d > 0) {
            meta.disc_number = d.to_string();
        }
        if let Some(dt) = tag.disk_total().filter(|&dt| dt > 0) {
            meta.disc_total = dt.to_string();
        }

        meta.album_artist = joined(tag, &ItemKey::AlbumArtist);
        meta.composer = joined(tag, &ItemKey::Composer);
        meta.bpm = tag
            .get_string(&ItemKey::Bpm)
            .or_else(|| tag.get_string(&ItemKey::IntegerBpm))
            .unwrap_or_default()
            .to_string();
        meta.isrc = tag
            .get_string(&ItemKey::Isrc)
            .unwrap_or_default()
            .to_string();
        meta.label = tag
            .get_string(&ItemKey::Publisher)
            .or_else(|| tag.get_string(&ItemKey::Label))
            .or_else(|| {
                tag.items()
                    .find(|i| {
                        matches!(
                            i.key(),
                            ItemKey::Unknown(k)
                                if k.rsplit(':').next().is_some_and(|n| {
                                    n.eq_ignore_ascii_case("PUBLISHER") || n.eq_ignore_ascii_case("LABEL")
                                })
                        )
                    })
                    .and_then(|i| i.value().text())
            })
            .unwrap_or_default()
            .to_string();
        meta.catalog_number = tag
            .get_string(&ItemKey::CatalogNumber)
            .unwrap_or_default()
            .to_string();

        meta.lyrics = tag
            .get_string(&ItemKey::Lyrics)
            .filter(|text| !text.trim().is_empty())
            .or_else(|| {
                tag.items()
                    .find(|i| {
                        matches!(i.key(), ItemKey::Unknown(k) if k.eq_ignore_ascii_case("UNSYNCEDLYRICS"))
                    })
                    .and_then(|i| i.value().text())
            })
            .unwrap_or_default()
            .trim()
            .to_string();

        // Pick FrontCover first, otherwise first picture
        let pic = tag
            .pictures()
            .iter()
            .find(|p| p.pic_type() == PictureType::CoverFront)
            .or_else(|| tag.pictures().first());

        if let Some(pic) = pic {
            let hint_mime = pic.mime_type().map(|m| m.as_str());
            meta.artwork = build_artwork_payload(pic.data(), hint_mime);
        }
    }

    // lofty reads ID3v1 as Latin-1; `read_id3v1` below also recognises Windows-1251
    let is_id3v1 = tagged_file.primary_tag().is_none()
        && tagged_file.first_tag().is_some_and(|t| t.tag_type() == TagType::Id3v1);
    if is_id3v1 {
        meta = AudioMetadata::default();
    }

    show_repeated_id3_frames(path, tagged_file.file_type(), &mut meta);

    // Match ID3Codec.read: when an MP3's ID3v2 lacks title, artist and album, fill empty fields from ID3v1
    if tagged_file.file_type() == FileType::Mpeg
        && meta.title.is_empty()
        && meta.artist.is_empty()
        && meta.album.is_empty()
    {
        if let Some(v1) = id3_raw::read_id3v1_path(path) {
            if meta.title.is_empty() {
                meta.title = v1.title;
            }
            if meta.artist.is_empty() {
                meta.artist = v1.artist;
            }
            if meta.album.is_empty() {
                meta.album = v1.album;
            }
            if meta.year.is_empty() {
                meta.year = v1.year;
            }
            if meta.comment.is_empty() {
                meta.comment = v1.comment;
            }
            if meta.track_number.is_empty() {
                meta.track_number = v1.track_number;
            }
            if meta.genre.is_empty() {
                meta.genre = v1.genre;
            }
        }
    }

    let file_name = path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let file_base_name = path
        .file_stem()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let parent_folder = path
        .parent()
        .and_then(|p| p.file_name())
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();

    Ok(LoadedTrack {
        id: Uuid::new_v4().to_string(),
        path: path.to_string_lossy().to_string(),
        file_name,
        file_base_name,
        parent_folder,
        format: format_label(path),
        properties: audio_props,
        metadata: meta,
    })
}

/// lofty keeps only the last of several ID3 frames with the same ID (e.g. one `TPE1` per artist)
fn show_repeated_id3_frames(path: &Path, file_type: FileType, meta: &mut AudioMetadata) {
    let container = match file_type {
        FileType::Mpeg => Container::Mp3,
        FileType::Wav => Container::Wav,
        FileType::Aiff => Container::Aiff,
        _ => return,
    };
    let Some(tag) = id3_raw::read_tag(path, container) else {
        return;
    };
    for (id, field) in [
        (b"TIT2", &mut meta.title),
        (b"TPE1", &mut meta.artist),
        (b"TALB", &mut meta.album),
        (b"TPE2", &mut meta.album_artist),
        (b"TCOM", &mut meta.composer),
        (b"TSRC", &mut meta.isrc),
        (b"TPUB", &mut meta.label),
    ] {
        if tag.has_repeated(id) {
            *field = tag.text_values(id).join(tag_writer::MULTI_VALUE_SEPARATOR);
        }
    }
    meta.lyrics = tag.lyrics();
    // lofty shows "(4)Eurodisco" as two genres; the text after the number replaces the number
    let genres = tag.text_values(b"TCON");
    if !genres.is_empty() {
        meta.genre = genres
            .iter()
            .map(|v| id3_raw::decode_genre(v))
            .collect::<Vec<_>>()
            .join(tag_writer::MULTI_VALUE_SEPARATOR);
    }
}

/// All values of a field; `tag_writer` splits them again when the field is edited
fn joined(tag: &Tag, key: &ItemKey) -> String {
    tag.get_strings(key)
        .collect::<Vec<_>>()
        .join(tag_writer::MULTI_VALUE_SEPARATOR)
}

pub fn save_track(input: &SaveTrackInput) -> SaveTrackOutcome {
    match tag_writer::save(Path::new(&input.path), &input.metadata, &input.modified_fields) {
        Ok(()) => SaveTrackOutcome {
            id: input.id.clone(),
            ok: true,
            error: None,
        },
        Err(e) => SaveTrackOutcome {
            id: input.id.clone(),
            ok: false,
            error: Some(e),
        },
    }
}

pub fn decode_data_url(data_url: &str) -> Option<Vec<u8>> {
    if let Some(idx) = data_url.find(";base64,") {
        let b64 = &data_url[(idx + 8)..];
        BASE64.decode(b64.as_bytes()).ok()
    } else {
        BASE64.decode(data_url.as_bytes()).ok()
    }
}

pub fn extract_year(raw: &str) -> String {
    let trimmed = raw.trim();
    // `get` instead of slicing: byte 4 can lie inside a multi-byte character
    if let Some(prefix) = trimmed.get(..4) {
        if prefix.chars().all(|c| c.is_ascii_digit()) {
            return prefix.to_string();
        }
    }
    trimmed.to_string()
}

pub fn rename_track_file(input: &RenameTrackInput) -> RenameTrackOutcome {
    let old_path = Path::new(&input.path);
    let Some(parent) = old_path.parent() else {
        return RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: String::new(),
            ok: false,
            error: Some("Invalid path".into()),
        };
    };

    let current_name = old_path
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .unwrap_or_default();
    let new_file_name = safe_file_name(&input.new_file_name);
    if new_file_name == current_name {
        return RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: current_name,
            ok: true,
            error: None,
        };
    }

    let mut dest = parent.join(&new_file_name);
    if dest.exists() && !file_ops::is_case_rename(old_path, &dest) {
        let stem = dest
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let ext = dest
            .extension()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let mut suffix = 2;
        while dest.exists() && dest != old_path {
            let candidate = if ext.is_empty() {
                format!("{} ({})", stem, suffix)
            } else {
                format!("{} ({}).{}", stem, suffix, ext)
            };
            dest = parent.join(candidate);
            suffix += 1;
        }
    }

    match file_ops::rename(old_path, &dest) {
        Ok(()) => RenameTrackOutcome {
            id: input.id.clone(),
            new_path: dest.to_string_lossy().to_string(),
            new_file_name: dest
                .file_name()
                .map(|s| s.to_string_lossy().to_string())
                .unwrap_or_default(),
            ok: true,
            error: None,
        },
        Err(e) => RenameTrackOutcome {
            id: input.id.clone(),
            new_path: input.path.clone(),
            new_file_name: current_name,
            ok: false,
            error: Some(e.to_string()),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::File;
    use std::time::{Duration, SystemTime};

    #[test]
    fn collect_audio_paths_removes_only_stale_tagcraft_temps() {
        let base = std::env::temp_dir().join(format!("tagcraft-collect-{}", Uuid::new_v4()));
        let sub = base.join("Album");
        fs::create_dir_all(&sub).unwrap();

        let audio = sub.join("01 - Song.flac");
        let stale_temp = sub.join(format!(".tagcraft-{}.tmp", Uuid::new_v4()));
        let fresh_temp = sub.join(format!(".tagcraft-{}.tmp", Uuid::new_v4()));
        let other_temp = sub.join("notes.tmp");

        fs::write(&audio, b"fake").unwrap();
        fs::write(&stale_temp, b"old").unwrap();
        fs::write(&fresh_temp, b"new").unwrap();
        fs::write(&other_temp, b"keep").unwrap();

        let old_time = SystemTime::now() - Duration::from_secs(48 * 3600);
        File::options().write(true).open(&stale_temp).unwrap().set_modified(old_time).unwrap();
        File::options().write(true).open(&other_temp).unwrap().set_modified(old_time).unwrap();

        // The folder, its subfolder and the file itself lead to one track
        let input = [&base, &sub, &audio].map(|p| p.to_string_lossy().to_string());
        let found = collect_audio_paths(&input);
        assert_eq!(found, vec![audio]);
        assert!(!stale_temp.exists(), "stale .tagcraft-*.tmp must be removed");
        assert!(fresh_temp.exists(), "fresh .tagcraft-*.tmp must be preserved");
        assert!(other_temp.exists(), "unrelated .tmp must be preserved");

        let _ = fs::remove_dir_all(&base);
    }
}
