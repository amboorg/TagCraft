//! Writes edited fields into audio files without touching anything else.
//!
//! The original file is never modified in place: tags are written to a temporary copy next to it,
//! the copy is checked, flushed to disk and only then renamed over the original.

use std::borrow::Cow;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use lofty::config::{ParseOptions, ParsingMode, WriteOptions};
use lofty::error::{ErrorKind, Id3v2ErrorKind, LoftyError};
use lofty::file::{AudioFile, FileType};
use lofty::flac::FlacFile;
use lofty::iff::wav::{RiffInfoList, WavFile};
use lofty::mp4::{Atom, AtomData, AtomIdent, DataType, Ilst, Mp4File};
use lofty::ogg::{OggPictureStorage, OpusFile, VorbisComments, VorbisFile};
use lofty::picture::{MimeType, Picture, PictureInformation, PictureType};
use lofty::probe::Probe;
use lofty::properties::FileProperties;
use lofty::tag::{Accessor, TagExt};
use uuid::Uuid;

use crate::audio::{decode_data_url, extract_year, normalize_image_for_embedding};
use crate::file_ops;
use crate::id3_raw::{self, Container, RawPicture, RawTag};
use crate::models::{AudioMetadata, TagField};

pub const MULTI_VALUE_SEPARATOR: &str = "; ";

const ALL_FIELDS: &[TagField] = &[
    TagField::Title,
    TagField::Artist,
    TagField::Album,
    TagField::AlbumArtist,
    TagField::Year,
    TagField::Genre,
    TagField::TrackNumber,
    TagField::TrackTotal,
    TagField::DiscNumber,
    TagField::DiscTotal,
    TagField::Bpm,
    TagField::Comment,
    TagField::Composer,
    TagField::Isrc,
    TagField::Label,
    TagField::CatalogNumber,
    TagField::Lyrics,
    TagField::Artwork,
];

/// `ALL_FIELDS` without the cover, which is the last one
const TEXT_FIELDS: &[TagField] = ALL_FIELDS.split_at(ALL_FIELDS.len() - 1).0;

/// Deletes the temporary copy unless it has been renamed over the original
struct TempCopy(PathBuf);

impl Drop for TempCopy {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}

pub fn save(path: &Path, meta: &AudioMetadata, modified: &[TagField]) -> Result<(), String> {
    if modified.is_empty() {
        return Ok(());
    }
    // Resolve links, otherwise the final rename would replace the link instead of the file
    let path = fs::canonicalize(path).map_err(|e| format!("Failed to open file: {e}"))?;
    if fs::metadata(&path)
        .map_err(|e| format!("Failed to open file: {e}"))?
        .permissions()
        .readonly()
    {
        return Err("File is read-only".into());
    }
    let file_type = Probe::open(&path)
        .map_err(|e| format!("Failed to open file: {e}"))?
        .file_type()
        .ok_or("Unsupported file type")?;
    let before = read_properties(&path, file_type)?;
    if matches!(file_type, FileType::Vorbis | FileType::Opus) {
        check_ogg_stream(&path)?;
    }
    if file_type == FileType::Mp4 && is_fragmented_mp4(&path)? {
        return Err("Fragmented MP4 files are not supported, file left unchanged".into());
    }

    let edits = Edits::new(meta, modified)?;
    let parent = path.parent().ok_or("Invalid path")?;
    let temp = TempCopy(parent.join(format!(".tagcraft-{}.tmp", Uuid::new_v4())));
    fs::copy(&path, &temp.0).map_err(|e| format!("Failed to create a temporary copy: {e}"))?;

    let mut file = OpenOptions::new()
        .read(true)
        .write(true)
        .open(&temp.0)
        .map_err(|e| format!("Failed to open the temporary copy: {e}"))?;
    match file_type {
        FileType::Wav => check_chunks(&mut file, b"data", u32::from_le_bytes)
            .and_then(|()| pad_last_chunk(&mut file, u32::from_le_bytes, u32::to_le_bytes))?,
        FileType::Aiff => check_chunks(&mut file, b"SSND", u32::from_be_bytes)
            .and_then(|()| pad_last_chunk(&mut file, u32::from_be_bytes, u32::to_be_bytes))?,
        _ => {}
    }
    write_tags(&mut file, file_type, &edits)?;
    file.sync_all()
        .map_err(|e| format!("Failed to write to disk: {e}"))?;
    drop(file);

    let after = read_properties(&temp.0, file_type)?;
    if after.duration().abs_diff(before.duration()) > Duration::from_millis(100)
        || after.sample_rate() != before.sample_rate()
        || after.channels() != before.channels()
    {
        return Err("Audio changed while writing tags, file left unchanged".into());
    }

    file_ops::rename(&temp.0, &path).map_err(|e| format!("Failed to replace the original file: {e}"))
}

fn read_properties(path: &Path, file_type: FileType) -> Result<FileProperties, String> {
    let file = File::open(path).map_err(|e| format!("Failed to open file: {e}"))?;
    Probe::new(BufReader::new(file))
        .set_file_type(file_type)
        .options(ParseOptions::new().read_cover_art(false))
        .read()
        .map(|f| f.properties().clone())
        .map_err(|e| format!("Failed to read file: {e}"))
}

/// lofty stops at the first damaged page and would drop the audio behind it, so make sure that
/// the pages of a single stream cover the whole file.
fn check_ogg_stream(path: &Path) -> Result<(), String> {
    let read_error = |e: io::Error| format!("Failed to read file: {e}");
    let file = File::open(path).map_err(read_error)?;
    let length = file.metadata().map_err(read_error)?.len();
    let mut reader = BufReader::new(file);
    let mut offset = 0u64;
    let mut serial = None;

    while offset < length {
        let damaged = "OGG stream is damaged or incomplete, file left unchanged";
        let mut header = [0u8; 27];
        reader.read_exact(&mut header).map_err(|_| damaged)?;
        if &header[..4] != b"OggS" {
            return Err(damaged.into());
        }
        let page_serial = &header[14..18];
        if *serial.get_or_insert_with(|| page_serial.to_vec()) != page_serial {
            return Err("Files with several OGG streams are not supported, file left unchanged".into());
        }
        let mut segments = vec![0u8; header[26] as usize];
        reader.read_exact(&mut segments).map_err(|_| damaged)?;
        let payload: u64 = segments.iter().map(|&s| u64::from(s)).sum();
        offset += 27 + segments.len() as u64 + payload;
        if offset > length {
            return Err(damaged.into());
        }
        reader.seek(SeekFrom::Start(offset)).map_err(read_error)?;
    }
    Ok(())
}

/// Audio positions inside `moof` atoms are not adjusted by lofty when the header grows
fn is_fragmented_mp4(path: &Path) -> Result<bool, String> {
    let read_error = |e: io::Error| format!("Failed to read file: {e}");
    let mut file = File::open(path).map_err(read_error)?;
    let length = file.metadata().map_err(read_error)?.len();
    let mut offset = 0u64;
    while offset + 16 <= length {
        let mut header = [0u8; 16];
        file.seek(SeekFrom::Start(offset)).map_err(read_error)?;
        file.read_exact(&mut header).map_err(read_error)?;
        if &header[4..8] == b"moof" {
            return Ok(true);
        }
        let size = match u32::from_be_bytes([header[0], header[1], header[2], header[3]]) {
            0 => break, // the last atom extends to the end of the file
            1 => header[8..].iter().fold(0u64, |acc, &b| (acc << 8) | u64::from(b)),
            size => size.into(),
        };
        offset = offset.saturating_add(size.max(8));
    }
    Ok(false)
}

/// Makes sure that the file contains everything its chunk headers promise, including the audio
fn check_chunks(
    file: &mut File,
    audio_id: &[u8; 4],
    decode: fn([u8; 4]) -> u32,
) -> Result<(), String> {
    let read_error = |e: io::Error| format!("Failed to read file: {e}");
    let damaged = "Audio file is incomplete or has a damaged header, file left unchanged";
    let length = file.metadata().map_err(read_error)?.len();
    let mut header = [0u8; 8];
    file.rewind().map_err(read_error)?;
    file.read_exact(&mut header).map_err(|_| damaged)?;
    let size_of = |header: &[u8; 8]| {
        u64::from(decode([header[4], header[5], header[6], header[7]]))
    };
    let end = 8 + size_of(&header);
    if end > length {
        return Err(damaged.into());
    }

    let mut offset = 12;
    let mut has_audio = false;
    while offset + 8 <= end {
        file.seek(SeekFrom::Start(offset)).map_err(read_error)?;
        file.read_exact(&mut header).map_err(read_error)?;
        let size = size_of(&header);
        if offset + 8 + size > length {
            return Err(damaged.into());
        }
        has_audio |= &header[..4] == audio_id && size > 0;
        offset += 8 + size + size % 2;
    }
    if has_audio {
        Ok(())
    } else {
        Err("No audio data found, file left unchanged".into())
    }
}

/// Chunks start at even positions. When the padding byte after an odd last chunk is missing (or not
/// counted), a tag added behind it could not be found again.
fn pad_last_chunk(
    file: &mut File,
    decode: fn([u8; 4]) -> u32,
    encode: fn(u32) -> [u8; 4],
) -> Result<(), String> {
    let mut pad = || -> io::Result<bool> {
        let mut bytes = [0u8; 4];
        file.seek(SeekFrom::Start(4))?;
        file.read_exact(&mut bytes)?;
        let size = decode(bytes);
        let end = 8 + u64::from(size);
        let length = file.metadata()?.len();
        if size % 2 == 0 || end > length || size == u32::MAX {
            return Ok(true); // nothing to do, or damaged and rejected later
        }
        file.seek(SeekFrom::Start(end))?;
        if end == length {
            file.write_all(&[0])?;
        } else {
            let mut next = [0u8];
            file.read_exact(&mut next)?;
            if next[0] != 0 {
                return Ok(false);
            }
        }
        file.seek(SeekFrom::Start(4))?;
        file.write_all(&encode(size + 1))?;
        Ok(true)
    };
    match pad() {
        Ok(true) => file.rewind().map_err(|e| format!("Failed to write tags: {e}")),
        Ok(false) => Err("Audio file has a damaged header, file left unchanged".into()),
        Err(e) => Err(format!("Failed to write tags: {e}")),
    }
}

/// Parses the file for writing. lofty normally skips tags that it cannot parse, which would delete
/// them on save, so they are treated as an error here. Empty ID3 frames hold nothing to lose.
fn parse<T: AudioFile>(file: &mut File) -> Result<T, String> {
    let mut read = |mode| -> Result<T, LoftyError> {
        file.rewind()?;
        let parsed = T::read_from(file, ParseOptions::new().parsing_mode(mode))?;
        file.rewind()?;
        Ok(parsed)
    };
    match read(ParsingMode::Strict) {
        Err(e)
            if matches!(e.kind(), ErrorKind::Id3v2(k) if matches!(k.kind(), Id3v2ErrorKind::EmptyFrame(_))) =>
        {
            read(ParsingMode::BestAttempt)
        }
        other => other,
    }
    .map_err(|e| format!("File contains tags that cannot be preserved ({e}), file left unchanged"))
}

fn write_tags(file: &mut File, file_type: FileType, edits: &Edits) -> Result<(), String> {
    let options = WriteOptions::default();
    let result = match file_type {
        FileType::Mpeg => return save_id3v2(file, Container::Mp3, edits),
        FileType::Aiff => return save_id3v2(file, Container::Aiff, edits),
        FileType::Wav => {
            let mut parsed: WavFile = parse(file)?;
            // INFO has no entry for lyrics, so they leave the list alone
            if let Some(info) = parsed.riff_info_mut().filter(|_| edits.fields != [TagField::Lyrics]) {
                edits.apply_to_riff_info(info);
                info.save_to(file, options)
                    .map_err(|e| format!("Failed to write tags: {e}"))?;
                file.rewind().map_err(|e| format!("Failed to write tags: {e}"))?;
            }
            return save_id3v2(file, Container::Wav, edits);
        }
        FileType::Flac => {
            if edits.is_artwork_only() && try_write_flac_artwork_only(file, edits)? {
                return Ok(());
            }
            let mut parsed: FlacFile = parse(file)?;
            let edits = edits.or_all_if(parsed.vorbis_comments().is_none());
            if edits.changed(TagField::Artwork) {
                if let Some(comments) = parsed.vorbis_comments_mut() {
                    if !comments.pictures().is_empty() {
                        // Move embedded VORBIS_COMMENT pictures into FLAC PICTURE blocks so replacing/removing artwork does not leak them
                        let embedded = comments.pictures().to_vec();
                        comments.remove_pictures();
                        let existing = parsed.pictures().to_vec();
                        parsed.remove_pictures();
                        for (pic, info) in embedded.into_iter().chain(existing) {
                            parsed
                                .insert_picture(pic, Some(info))
                                .map_err(|e| format!("Failed to write tags: {e}"))?;
                        }
                    }
                }
                edits.apply_picture(&mut parsed)?;
            }
            if parsed.vorbis_comments().is_none() {
                parsed.set_vorbis_comments(VorbisComments::default());
            }
            if let Some(comments) = parsed.vorbis_comments_mut() {
                edits.apply_to_vorbis(comments);
            }
            parsed.remove_id3v2(); // read-only in FLAC; dropping it here leaves it in the file
            parsed.save_to(file, options)
        }
        FileType::Vorbis => {
            let mut parsed: VorbisFile = parse(file)?;
            save_ogg(parsed.vorbis_comments_mut(), edits)?;
            parsed.save_to(file, options)
        }
        FileType::Opus => {
            let mut parsed: OpusFile = parse(file)?;
            save_ogg(parsed.vorbis_comments_mut(), edits)?;
            parsed.save_to(file, options)
        }
        FileType::Mp4 => {
            let mut parsed: Mp4File = parse(file)?;
            let edits = edits.or_all_if(parsed.ilst().is_none());
            let mut ilst = parsed.remove_ilst().unwrap_or_default();
            edits.apply_to_ilst(&mut ilst)?;
            ilst.save_to(file, options)
        }
        _ => return Err("Unsupported file type".into()),
    };
    result.map_err(|e| format!("Failed to write tags: {e}"))
}

fn save_id3v2(file: &mut File, container: Container, edits: &Edits) -> Result<(), String> {
    let v1 = if container == Container::Mp3 {
        id3_raw::read_id3v1(file)
    } else {
        None
    };
    // The visible values may come from an older tag type, so a new tag gets all of them
    id3_raw::update(file, container, |tag, is_new| {
        if is_new {
            edits.or_all_if(true).apply_to_id3v2(tag);
            return;
        }
        if let Some(v1) = v1.as_ref() {
            if tag.text_values(b"TIT2").is_empty()
                && tag.text_values(b"TPE1").is_empty()
                && tag.text_values(b"TALB").is_empty()
            {
                let mut extra_fields: Vec<TagField> = edits.fields.to_vec();
                let mut merged_meta = edits.meta.clone();
                let mut migrate = |field: TagField, v2_empty: bool, v1_val: &str, dst: &mut String| {
                    if v2_empty && !v1_val.is_empty() && !extra_fields.contains(&field) {
                        extra_fields.push(field);
                        if dst.trim().is_empty() {
                            *dst = v1_val.to_string();
                        }
                    }
                };
                migrate(TagField::Title, true, &v1.title, &mut merged_meta.title);
                migrate(TagField::Artist, true, &v1.artist, &mut merged_meta.artist);
                migrate(TagField::Album, true, &v1.album, &mut merged_meta.album);
                migrate(
                    TagField::Year,
                    tag.text_values(b"TDRC").is_empty() && tag.text_values(b"TYER").is_empty(),
                    &v1.year,
                    &mut merged_meta.year,
                );
                migrate(TagField::Genre, tag.text_values(b"TCON").is_empty(), &v1.genre, &mut merged_meta.genre);
                migrate(TagField::Comment, !tag.has_plain_comment(), &v1.comment, &mut merged_meta.comment);
                let trck_num_empty = tag.text_values(b"TRCK").into_iter().all(|v| {
                    let num = v.split('/').next().unwrap_or("").trim();
                    num.is_empty() || num.parse::<u32>().is_ok_and(|n| n == 0)
                });
                migrate(TagField::TrackNumber, trck_num_empty, &v1.track_number, &mut merged_meta.track_number);

                let year = if edits.changed(TagField::Year) {
                    edits.year
                } else if !merged_meta.year.is_empty() {
                    extract_year(&merged_meta.year)
                        .parse::<u32>()
                        .ok()
                        .filter(|y| (1..=9999).contains(y))
                } else {
                    edits.year
                };
                let migrated = Edits {
                    meta: &merged_meta,
                    fields: &extra_fields,
                    year,
                    picture: edits.picture.clone(),
                };
                migrated.apply_to_id3v2(tag);
                return;
            }
        }
        edits.apply_to_id3v2(tag);
    })
}

/// Updates only FLAC `PICTURE` blocks while leaving `VORBIS_COMMENT` and all other blocks byte-for-byte untouched.
/// Returns `Ok(false)` to fall back to lofty when the file has a leading ID3 tag or embedded `VORBIS_COMMENT` pictures.
fn try_write_flac_artwork_only(file: &mut File, edits: &Edits) -> Result<bool, String> {
    let io_err = |e: io::Error| format!("Failed to write tags: {e}");
    file.rewind().map_err(io_err)?;
    let mut data = Vec::new();
    file.read_to_end(&mut data).map_err(io_err)?;
    file.rewind().map_err(io_err)?;

    if data.len() < 4 || &data[..4] != b"fLaC" {
        return Ok(false);
    }

    let mut blocks: Vec<(u8, Cow<'_, [u8]>)> = Vec::new();
    let mut cursor = 4usize;
    let mut is_last = false;
    while !is_last {
        if cursor + 4 > data.len() {
            return Ok(false);
        }
        let header = data[cursor];
        is_last = (header & 0x80) != 0;
        let block_type = header & 0x7F;
        let block_size = ((data[cursor + 1] as usize) << 16)
            | ((data[cursor + 2] as usize) << 8)
            | (data[cursor + 3] as usize);
        cursor += 4;
        if cursor + block_size > data.len() {
            return Ok(false);
        }
        if block_type != 1 {
            blocks.push((block_type, Cow::Borrowed(&data[cursor..cursor + block_size])));
        }
        cursor += block_size;
    }

    if !blocks.first().is_some_and(|(t, _)| *t == 0)
        || cursor + 2 > data.len()
        || data[cursor] != 0xFF
        || (data[cursor + 1] & 0xFC) != 0xF8
    {
        return Ok(false);
    }

    // If VORBIS_COMMENT holds embedded pictures (or is malformed), fall back to lofty
    for (block_type, payload) in &blocks {
        if *block_type == 4 && vorbis_comment_has_picture(payload) != Some(false) {
            return Ok(false);
        }
    }

    if let Some(picture) = &edits.picture {
        let info = PictureInformation::from_picture(picture).unwrap_or_default();
        let pic_bytes = picture.as_flac_bytes(info, false);
        if pic_bytes.len() >= (1 << 24) {
            return Err("Cover art exceeds the 16 MB format limit".into());
        }
        let target = blocks
            .iter()
            .position(|(t, p)| *t == 6 && p.len() >= 4 && u32::from_be_bytes([p[0], p[1], p[2], p[3]]) == 3)
            .or_else(|| blocks.iter().position(|(t, _)| *t == 6));
        if let Some(idx) = target {
            blocks[idx].1 = Cow::Owned(pic_bytes);
        } else {
            blocks.push((6, Cow::Owned(pic_bytes)));
        }
    } else {
        blocks.retain(|(t, _)| *t != 6);
    }

    blocks.push((1, Cow::Owned(vec![0u8; 1024])));

    let mut output = Vec::with_capacity(data.len() + 65536);
    output.extend_from_slice(b"fLaC");
    let last_idx = blocks.len() - 1;
    for (idx, (block_type, payload)) in blocks.into_iter().enumerate() {
        let size = payload.len();
        if size >= (1 << 24) {
            return Err("FLAC metadata block exceeds the 16 MB format limit".into());
        }
        output.push((if idx == last_idx { 0x80 } else { 0x00 }) | block_type);
        output.push(((size >> 16) & 0xFF) as u8);
        output.push(((size >> 8) & 0xFF) as u8);
        output.push((size & 0xFF) as u8);
        output.extend_from_slice(&payload);
    }
    output.extend_from_slice(&data[cursor..]);

    file.rewind().map_err(io_err)?;
    file.set_len(0).map_err(io_err)?;
    file.write_all(&output).map_err(io_err)?;
    Ok(true)
}

fn vorbis_comment_has_picture(block: &[u8]) -> Option<bool> {
    let read_le32 = |offset: usize| -> Option<usize> {
        let bytes: [u8; 4] = block.get(offset..offset + 4)?.try_into().ok()?;
        Some(u32::from_le_bytes(bytes) as usize)
    };
    let vendor_len = read_le32(0)?;
    let mut offset = 4usize.checked_add(vendor_len)?;
    let count = read_le32(offset)?;
    offset += 4;
    for _ in 0..count {
        let len = read_le32(offset)?;
        offset += 4;
        let end = offset.checked_add(len)?;
        let entry = block.get(offset..end)?;
        offset = end;
        if let Some(eq) = entry.iter().position(|&b| b == b'=') {
            let key = &entry[..eq];
            if key.eq_ignore_ascii_case(b"METADATA_BLOCK_PICTURE")
                || key.eq_ignore_ascii_case(b"COVERART")
            {
                return Some(true);
            }
        }
    }
    Some(false)
}

fn save_ogg(comments: &mut VorbisComments, edits: &Edits) -> Result<(), String> {
    edits.apply_to_vorbis(comments);
    if edits.changed(TagField::Artwork) {
        edits.apply_picture(comments)?;
    }
    Ok(())
}

/// Front cover first, otherwise the first picture: the same choice as in `load_track`
fn displayed_picture<'a>(mut types: impl Iterator<Item = PictureType> + Clone + 'a) -> Option<usize> {
    types
        .clone()
        .position(|t| t == PictureType::CoverFront)
        .or_else(|| types.next().map(|_| 0))
}

/// Validated values together with the list of fields to write
#[derive(Clone)]
struct Edits<'a> {
    meta: &'a AudioMetadata,
    fields: &'a [TagField],
    year: Option<u32>,
    picture: Option<Picture>,
}

impl<'a> Edits<'a> {
    fn new(meta: &'a AudioMetadata, fields: &'a [TagField]) -> Result<Self, String> {
        let year_text = extract_year(&meta.year);
        let year = match year_text.parse::<u32>() {
            _ if year_text.is_empty() => None,
            Ok(y) if (1..=9999).contains(&y) => Some(y),
            _ if !fields.contains(&TagField::Year) => None,
            _ => return Err(format!("\"{year_text}\" is not a valid year")),
        };
        // The UI sends the cover only when it was changed
        let picture = match meta.artwork.as_ref().filter(|_| fields.contains(&TagField::Artwork)) {
            None => None,
            Some(art) => {
                let bytes = decode_data_url(&art.data_url).ok_or("Cover art is damaged")?;
                let (data, mime) = normalize_image_for_embedding(&bytes, 1200)
                    .unwrap_or((bytes, art.mime_type.clone()));
                let mime = if mime.contains("png") { MimeType::Png } else { MimeType::Jpeg };
                Some(Picture::new_unchecked(PictureType::CoverFront, Some(mime), None, data))
            }
        };
        Ok(Self { meta, fields, year, picture })
    }

    /// All fields for a new tag. The cover is written only if it was changed: a request without
    /// a cover does not mean that the cover was removed.
    fn or_all_if(&self, all: bool) -> Self {
        let mut edits = self.clone();
        if all {
            edits.fields = if self.changed(TagField::Artwork) { ALL_FIELDS } else { TEXT_FIELDS };
        }
        edits
    }

    fn changed(&self, field: TagField) -> bool {
        self.fields.contains(&field)
    }

    fn is_artwork_only(&self) -> bool {
        !self.fields.is_empty() && self.fields.iter().all(|f| *f == TagField::Artwork)
    }

    fn any_changed(&self, fields: &[TagField]) -> bool {
        fields.iter().any(|f| self.changed(*f))
    }

    /// Trimmed text of a field; year and artwork are validated separately
    fn text(&self, field: TagField) -> &'a str {
        let meta = self.meta;
        match field {
            TagField::Title => &meta.title,
            TagField::Artist => &meta.artist,
            TagField::Album => &meta.album,
            TagField::AlbumArtist => &meta.album_artist,
            TagField::Genre => &meta.genre,
            TagField::Bpm => &meta.bpm,
            TagField::Composer => &meta.composer,
            TagField::Isrc => &meta.isrc,
            TagField::Label => &meta.label,
            TagField::CatalogNumber => &meta.catalog_number,
            TagField::Comment => &meta.comment,
            TagField::Lyrics => &meta.lyrics,
            TagField::TrackNumber => &meta.track_number,
            TagField::TrackTotal => &meta.track_total,
            TagField::DiscNumber => &meta.disc_number,
            TagField::DiscTotal => &meta.disc_total,
            TagField::Year | TagField::Artwork => "",
        }
        .trim()
    }

    /// Several values are shown joined; split them again if the field held several before
    fn values(&self, field: TagField, old_count: usize) -> Vec<String> {
        let text = self.text(field);
        let parts: Vec<&str> = if old_count > 1 { text.split(';').collect() } else { vec![text] };
        parts
            .into_iter()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
            .collect()
    }

    // --- ID3v2 (MP3, WAV, AIFF)

    fn apply_to_id3v2(&self, tag: &mut RawTag) {
        const TEXT_FRAMES: &[(TagField, &[u8; 4])] = &[
            (TagField::Title, b"TIT2"),
            (TagField::Artist, b"TPE1"),
            (TagField::Album, b"TALB"),
            (TagField::AlbumArtist, b"TPE2"),
            (TagField::Genre, b"TCON"),
            (TagField::Bpm, b"TBPM"),
            (TagField::Composer, b"TCOM"),
            (TagField::Isrc, b"TSRC"),
            (TagField::Label, b"TPUB"),
        ];
        for &(field, id) in TEXT_FRAMES {
            if self.changed(field) {
                let values = self.values(field, tag.text_values(id).len());
                tag.set_text(id, &[id], &values);
            }
        }
        for (number, total, id) in [
            (TagField::TrackNumber, TagField::TrackTotal, b"TRCK"),
            (TagField::DiscNumber, TagField::DiscTotal, b"TPOS"),
        ] {
            if self.any_changed(&[number, total]) {
                let value = match (self.text(number), self.text(total)) {
                    ("", "") => vec![],
                    (n, "") => vec![n.to_string()],
                    ("", t) => vec![format!("0/{t}")],
                    (n, t) => vec![format!("{n}/{t}")],
                };
                tag.set_text(id, &[id], &value);
            }
        }
        if self.changed(TagField::CatalogNumber) {
            let value = self.text(TagField::CatalogNumber);
            tag.set_user_text("CATALOGNUMBER", &["CATALOGNUMBER", "CATALOG NUMBER"], value);
        }
        if self.changed(TagField::Year) {
            let id = if tag.is_v24() { b"TDRC" } else { b"TYER" };
            let value: Vec<String> = self.year.iter().map(|y| format!("{y:04}")).collect();
            tag.set_text(id, &[b"TDRC", b"TYER", b"TDAT", b"TIME"], &value);
        }
        if self.changed(TagField::Comment) {
            tag.set_comment(self.text(TagField::Comment));
        }
        if self.changed(TagField::Lyrics) {
            tag.set_lyrics(self.text(TagField::Lyrics));
        }
        if self.changed(TagField::Artwork) {
            tag.set_picture(self.picture.as_ref().map(|p| RawPicture {
                mime: p.mime_type().map_or("image/jpeg", |m| m.as_str()),
                data: p.data(),
            }));
        }
    }

    // --- WAV LIST/INFO

    fn apply_to_riff_info(&self, info: &mut RiffInfoList) {
        let year = self.year.map(|y| y.to_string()).unwrap_or_default();
        for (field, id, value) in [
            (TagField::Title, "INAM", self.text(TagField::Title)),
            (TagField::Artist, "IART", self.text(TagField::Artist)),
            (TagField::Album, "IPRD", self.text(TagField::Album)),
            (TagField::Genre, "IGNR", self.text(TagField::Genre)),
            (TagField::Comment, "ICMT", self.text(TagField::Comment)),
            (TagField::Year, "ICRD", year.as_str()),
        ] {
            if self.changed(field) {
                info.remove(id);
                if !value.is_empty() {
                    info.insert(id.into(), value.into());
                }
            }
        }
    }

    // --- Vorbis comments (FLAC, OGG, Opus)

    fn apply_to_vorbis(&self, tag: &mut VorbisComments) {
        const TEXT_KEYS: &[(TagField, &[&str])] = &[
            (TagField::Title, &["TITLE"]),
            (TagField::Artist, &["ARTIST"]),
            (TagField::Album, &["ALBUM"]),
            (TagField::AlbumArtist, &["ALBUMARTIST", "ALBUM ARTIST"]),
            (TagField::Genre, &["GENRE"]),
            (TagField::Bpm, &["BPM"]),
            (TagField::Composer, &["COMPOSER"]),
            (TagField::Isrc, &["ISRC"]),
            (TagField::Label, &["PUBLISHER", "ORGANIZATION", "LABEL"]),
            (TagField::CatalogNumber, &["CATALOGNUMBER", "CATALOG NUMBER"]),
            (TagField::Comment, &["COMMENT"]),
        ];
        fn set(tag: &mut VorbisComments, keys: &[&str], values: Vec<String>) {
            // Rebuild in-place via `take_items` because lofty's `VorbisComments::remove` swaps
            // matching entries to the front and would scramble the order of untouched multi-value tags.
            let existing: Vec<(String, String)> = tag.take_items().collect();
            let mut inserted = false;
            for (k, v) in existing {
                if keys.iter().any(|target| k.eq_ignore_ascii_case(target)) {
                    if !inserted {
                        for value in &values {
                            tag.push(keys[0].to_string(), value.clone());
                        }
                        inserted = true;
                    }
                } else {
                    tag.push(k, v);
                }
            }
            if !inserted {
                for value in values {
                    tag.push(keys[0].to_string(), value);
                }
            }
        }

        for &(field, keys) in TEXT_KEYS {
            if self.changed(field) {
                let old_count = keys.iter().map(|k| tag.get_all(k).count()).sum();
                set(tag, keys, self.values(field, old_count));
            }
        }
        if self.changed(TagField::Lyrics) {
            self.apply_lyrics_to_vorbis(tag);
        }
        // "3/12" may live in one entry, so number and total are always rewritten together
        if self.any_changed(&[TagField::TrackNumber, TagField::TrackTotal]) {
            set(tag, &["TRACKNUMBER"], self.values(TagField::TrackNumber, 1));
            set(tag, &["TRACKTOTAL", "TOTALTRACKS"], self.values(TagField::TrackTotal, 1));
        }
        if self.any_changed(&[TagField::DiscNumber, TagField::DiscTotal]) {
            set(tag, &["DISCNUMBER"], self.values(TagField::DiscNumber, 1));
            set(tag, &["DISCTOTAL", "TOTALDISCS"], self.values(TagField::DiscTotal, 1));
        }
        if self.changed(TagField::Year) {
            set(tag, &["DATE", "YEAR"], self.year.map(|y| y.to_string()).into_iter().collect());
        }
    }

    /// Replaces the displayed lyrics and keeps further LYRICS entries, e.g. translations; empty removes
    /// all. UNSYNCEDLYRICS is only shown, and therefore only replaced, when there is no LYRICS.
    fn apply_lyrics_to_vorbis(&self, tag: &mut VorbisComments) {
        const KEYS: [&str; 2] = ["LYRICS", "UNSYNCEDLYRICS"];
        let text = self.text(TagField::Lyrics);
        let mut items: Vec<(String, String)> = tag.take_items().collect();
        if text.is_empty() {
            items.retain(|(k, _)| !KEYS.iter().any(|key| k.eq_ignore_ascii_case(key)));
        } else {
            let entry = ("LYRICS".to_string(), text.to_string());
            let displayed = KEYS.iter().find_map(|key| {
                items.iter().position(|(k, v)| k.eq_ignore_ascii_case(key) && !v.trim().is_empty())
            });
            match displayed {
                Some(index) => items[index] = entry,
                None => {
                    items.retain(|(k, _)| !k.eq_ignore_ascii_case("LYRICS"));
                    items.push(entry);
                }
            }
        }
        for (key, value) in items {
            tag.push(key, value);
        }
    }

    fn apply_picture(&self, storage: &mut impl OggPictureStorage) -> Result<(), String> {
        let Some(picture) = &self.picture else {
            storage.remove_pictures();
            return Ok(());
        };
        if picture.data().len() >= (1 << 24) - 1024 {
            return Err("Cover art exceeds the 16 MB format limit".into());
        }
        let info = PictureInformation::from_picture(picture).unwrap_or_default();
        let displayed = displayed_picture(storage.pictures().iter().map(|(p, _)| p.pic_type()));
        storage.set_picture(displayed.unwrap_or(usize::MAX), picture.clone(), info);
        Ok(())
    }

    // --- MP4

    fn apply_to_ilst(&self, tag: &mut Ilst) -> Result<(), String> {
        const TEXT_ATOMS: &[(TagField, [u8; 4])] = &[
            (TagField::Title, *b"\xa9nam"),
            (TagField::Artist, *b"\xa9ART"),
            (TagField::Album, *b"\xa9alb"),
            (TagField::AlbumArtist, *b"aART"),
            (TagField::Genre, *b"\xa9gen"),
            (TagField::Composer, *b"\xa9wrt"),
            (TagField::Comment, *b"\xa9cmt"),
        ];
        const COVER: AtomIdent<'static> = AtomIdent::Fourcc(*b"covr");
        const TEMPO: AtomIdent<'static> = AtomIdent::Fourcc(*b"tmpo");

        fn set(tag: &mut Ilst, ident: AtomIdent<'static>, data: Vec<AtomData>) {
            tag.remove(&ident).for_each(drop);
            if let Some(atom) = Atom::from_collection(ident, data) {
                tag.replace_atom(atom);
            }
        }
        let count = |tag: &Ilst, ident: &AtomIdent| tag.get(ident).map_or(0, |a| a.data().count());
        let to_text = |values: Vec<String>| values.into_iter().map(AtomData::UTF8).collect();

        for &(field, fourcc) in TEXT_ATOMS {
            if self.changed(field) {
                let ident = AtomIdent::Fourcc(fourcc);
                let values = self.values(field, count(tag, &ident));
                set(tag, ident, to_text(values));
            }
        }
        if self.changed(TagField::Lyrics) {
            // Not split at ";" like other fields. Only the first text is shown and replaced.
            let ident = AtomIdent::Fourcc(*b"\xa9lyr");
            let mut data = Vec::new();
            let text = self.text(TagField::Lyrics);
            if !text.is_empty() {
                data.push(AtomData::UTF8(text.to_string()));
                if let Some(old) = tag.get(&ident) {
                    data.extend(old.data().skip(1).cloned());
                }
            }
            set(tag, ident, data);
        }
        if self.changed(TagField::Isrc) {
            let ident = AtomIdent::Freeform {
                mean: Cow::Borrowed("com.apple.iTunes"),
                name: Cow::Borrowed("ISRC"),
            };
            let values = self.values(TagField::Isrc, count(tag, &ident));
            set(tag, ident, to_text(values));
        }
        if self.changed(TagField::Label) {
            let ident = AtomIdent::Freeform {
                mean: Cow::Borrowed("com.apple.iTunes"),
                name: Cow::Borrowed("LABEL"),
            };
            let mut old_count = 0usize;
            tag.retain(|a| {
                if matches!(
                    a.ident(),
                    AtomIdent::Freeform { name, .. }
                        if name.eq_ignore_ascii_case("LABEL") || name.eq_ignore_ascii_case("PUBLISHER")
                ) {
                    old_count = old_count.max(a.data().count());
                    false
                } else {
                    true
                }
            });
            let values = self.values(TagField::Label, old_count);
            set(tag, ident, to_text(values));
        }
        if self.changed(TagField::CatalogNumber) {
            let ident = AtomIdent::Freeform {
                mean: Cow::Borrowed("com.apple.iTunes"),
                name: Cow::Borrowed("CATALOGNUMBER"),
            };
            let values = self.values(TagField::CatalogNumber, count(tag, &ident));
            set(tag, ident, to_text(values));
        }
        if self.changed(TagField::Year) {
            let year = self.year.map(|y| y.to_string()).into_iter().collect();
            set(tag, AtomIdent::Fourcc(*b"\xa9day"), to_text(year));
        }
        if self.any_changed(&[TagField::TrackNumber, TagField::TrackTotal]) {
            let (n, t) = (self.integer(TagField::TrackNumber)?, self.integer(TagField::TrackTotal)?);
            tag.remove(&AtomIdent::Fourcc(*b"trkn")).for_each(drop);
            if n > 0 {
                tag.set_track(n.into());
            }
            if t > 0 {
                tag.set_track_total(t.into());
            }
        }
        if self.any_changed(&[TagField::DiscNumber, TagField::DiscTotal]) {
            let (n, t) = (self.integer(TagField::DiscNumber)?, self.integer(TagField::DiscTotal)?);
            tag.remove(&AtomIdent::Fourcc(*b"disk")).for_each(drop);
            if n > 0 {
                tag.set_disk(n.into());
            }
            if t > 0 {
                tag.set_disk_total(t.into());
            }
        }
        if self.changed(TagField::Bpm) {
            // An older TagCraft version stored the tempo in a freeform atom that players ignore
            tag.remove(&AtomIdent::Freeform {
                mean: Cow::Borrowed("com.apple.iTunes"),
                name: Cow::Borrowed("BPM"),
            })
            .for_each(drop);
            let data = match self.integer(TagField::Bpm)? {
                0 => vec![],
                bpm => vec![AtomData::Unknown {
                    code: DataType::BeSignedInteger,
                    data: bpm.to_be_bytes().to_vec(),
                }],
            };
            set(tag, TEMPO, data);
        }
        if self.changed(TagField::Artwork) {
            let mut data: Vec<AtomData> = Vec::new();
            if let Some(picture) = &self.picture {
                data.push(AtomData::Picture(picture.clone()));
                // Only the first picture is shown and replaced; the others stay
                if let Some(old) = tag.get(&COVER) {
                    data.extend(old.data().skip(1).cloned());
                }
            }
            set(tag, COVER, data);
        }
        Ok(())
    }

    /// Numeric MP4 atoms hold 16-bit integers; a fractional BPM is rounded
    fn integer(&self, field: TagField) -> Result<u16, String> {
        let text = self.text(field);
        if text.is_empty() {
            return Ok(0);
        }
        let parsed = if field == TagField::Bpm {
            text.replace(',', ".")
                .parse::<f64>()
                .ok()
                .map(f64::round)
                .filter(|v| (0.0..=65535.0).contains(v))
                .map(|v| v as u16)
        } else {
            text.parse().ok()
        };
        parsed.ok_or_else(|| format!("M4A can only store a whole number here, not \"{text}\""))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct TestFile(PathBuf);
    impl TestFile {
        fn new(extension: &str, bytes: &[u8]) -> Self {
            let name = format!("tagcraft-test-{}.{extension}", Uuid::new_v4());
            let path = std::env::temp_dir().join(name);
            fs::write(&path, bytes).unwrap();
            Self(path)
        }
        fn bytes(&self) -> Vec<u8> {
            fs::read(&self.0).unwrap()
        }
        fn save_title(&self, title: &str) -> Result<(), String> {
            let meta = AudioMetadata { title: title.into(), ..Default::default() };
            save(&self.0, &meta, &[TagField::Title])
        }
        fn title(&self) -> String {
            crate::audio::load_track(&self.0).unwrap().metadata.title
        }
    }
    impl Drop for TestFile {
        fn drop(&mut self) {
            let _ = fs::remove_file(&self.0);
        }
    }

    fn contains(haystack: &[u8], needle: &[u8]) -> bool {
        haystack.windows(needle.len()).any(|w| w == needle)
    }

    /// Mono 16-bit WAV with an optional extra chunk behind the audio
    fn wav(declared_audio: u32, audio: &[u8], extra: &[u8]) -> Vec<u8> {
        let mut body = b"WAVEfmt \x10\0\0\0\x01\0\x01\0\x44\xac\0\0\x88\x58\x01\0\x02\0\x10\0data".to_vec();
        body.extend(declared_audio.to_le_bytes());
        body.extend(audio);
        body.extend(extra);
        let mut file = b"RIFF".to_vec();
        file.extend((body.len() as u32).to_le_bytes());
        file.extend(body);
        file
    }

    fn frame(id: &[u8; 4], flags: u8, body: &[u8]) -> Vec<u8> {
        assert!(body.len() < 128);
        [&id[..], &[0, 0, 0, body.len() as u8, 0, flags], body].concat()
    }

    /// 100 silent 128 kbit/s frames behind an ID3v2.4 tag
    fn mp3(tag_flags: u8, frames: &[Vec<u8>]) -> Vec<u8> {
        let tag = frames.concat();
        let size = [0, 0, (tag.len() >> 7) as u8, (tag.len() & 0x7F) as u8];
        let mut file = [&b"ID3\x04\0"[..], &[tag_flags], &size, &tag].concat();
        file.extend(mpeg_audio());
        file
    }

    fn mpeg_audio() -> Vec<u8> {
        let mut audio_frame = vec![0u8; 417];
        audio_frame[..4].copy_from_slice(&[0xFF, 0xFB, 0x90, 0x00]);
        audio_frame.repeat(100)
    }

    #[test]
    fn wav_keeps_audio_and_unknown_chunks() {
        let audio = [7u8; 44100];
        let file = TestFile::new("wav", &wav(44100, &audio, b"cue \x04\0\0\0CUES"));
        file.save_title("New").unwrap();
        assert_eq!(file.title(), "New");
        assert!(contains(&file.bytes(), &audio));
        assert!(contains(&file.bytes(), b"cue \x04\0\0\0CUES"));
    }

    #[test]
    fn wav_without_padding_byte_can_be_read_back() {
        let file = TestFile::new("wav", &wav(44099, &[7u8; 44099], b""));
        file.save_title("New").unwrap();
        assert_eq!(file.title(), "New");
    }

    #[test]
    fn incomplete_wav_is_left_unchanged() {
        for declared in [u32::MAX, 88200] {
            let original = wav(declared, &[7u8; 44100], b"");
            let file = TestFile::new("wav", &original);
            assert!(file.save_title("New").is_err());
            assert_eq!(file.bytes(), original);
        }
    }

    #[test]
    fn mp3_keeps_foreign_frames_and_audio() {
        let file = TestFile::new(
            "mp3",
            &mp3(0, &[
                frame(b"TIT2", 0, b"\x03Old"),
                frame(b"TPE1", 0, b"\x03A\0B"),
                frame(b"TXXX", 0, b"\x03replaygain_track_gain\0-7 dB"),
                frame(b"COMM", 0, b"\0engiTunSMPB\0 00000000"),
                frame(b"PRIV", 0, b"TRAKTOR4\0TK"),
                frame(b"UFID", 0, b"http://musicbrainz.org\0id"),
            ]),
        );
        file.save_title("New").unwrap();
        assert_eq!(file.title(), "New");
        let bytes = file.bytes();
        for kept in [
            &b"\x03A\0B"[..],
            b"replaygain_track_gain\0-7 dB",
            b"engiTunSMPB\0 00000000",
            b"TRAKTOR4\0TK",
            b"http://musicbrainz.org\0id",
        ] {
            assert!(contains(&bytes, kept), "lost {:?}", String::from_utf8_lossy(kept));
        }
        assert!(bytes.ends_with(&mpeg_audio()));
    }

    #[test]
    fn unsynchronised_frames_are_not_damaged() {
        for tag_flags in [0, 0x80] {
            let geob = frame(b"GEOB", 0x02, b"\0a/b\0\0Serato\0\xFF\x00\xE0\xFF\x00\x00Z");
            let file = TestFile::new("mp3", &mp3(tag_flags, &[frame(b"TIT2", 0, b"\x03Old"), geob]));
            file.save_title("New").unwrap();
            // Kept as stored, together with the flag that says how to decode it
            let geob = frame(b"GEOB", 0x02, b"\0a/b\0\0Serato\0\xFF\x00\xE0\xFF\x00\x00Z");
            assert!(contains(&file.bytes(), &geob));
            assert_eq!(file.bytes()[5], 0);
        }
    }

    /// ID3v2.3 tag: plain frame sizes
    fn tag_v23(frames: &[u8]) -> Vec<u8> {
        let size = [0, 0, (frames.len() >> 7) as u8, (frames.len() & 0x7F) as u8];
        [&b"ID3\x03\0\0"[..], &size, frames].concat()
    }

    fn v23_frames() -> Vec<u8> {
        [
            frame(b"TPE1", 0, b"\0A"),
            frame(b"TPE1", 0, b"\0B"),
            frame(b"TYER", 0, b"\01999"),
            frame(b"TDAT", 0, b"\03112"),
            frame(b"IPLS", 0, b"\0prod\0Bob\0"),
            frame(b"RVAD", 0, b"\0\x10\0\x01"),
            frame(b"PRIV", 0, b"own\0\x01"),
            frame(b"PRIV", 0, b"own\0\x02"),
        ]
        .concat()
    }

    fn aiff(id3: &[u8]) -> Vec<u8> {
        let mut body = b"AIFFCOMM\0\0\0\x12\0\x01\0\0\x56\x22\0\x10\x40\x0E\xAC\x44\0\0\0\0\0\0SSND".to_vec();
        body.extend((8u32 + 44100).to_be_bytes());
        body.extend([0; 8]);
        body.extend([7u8; 44100]);
        body.extend(b"ID3 ");
        body.extend((id3.len() as u32).to_be_bytes());
        body.extend(id3);
        if id3.len() % 2 != 0 {
            body.push(0);
        }
        [&b"FORM"[..], &(body.len() as u32).to_be_bytes(), &body].concat()
    }

    #[test]
    fn id3v23_keeps_version_repeated_frames_and_bytes() {
        let kept = v23_frames();
        let tag = tag_v23(&[frame(b"TIT2", 0, b"\0Old"), kept.clone()].concat());
        let mut id3_chunk = [&b"id3 "[..], &(tag.len() as u32).to_le_bytes(), &tag].concat();
        if tag.len() % 2 != 0 {
            id3_chunk.push(0);
        }
        id3_chunk.extend(b"cue \x04\0\0\0CUES"); // a chunk behind the tag has to move with it
        for (extension, bytes) in [
            ("mp3", [tag.clone(), mpeg_audio()].concat()),
            ("wav", wav(44100, &[7u8; 44100], &id3_chunk)),
            ("aiff", aiff(&tag)),
        ] {
            let file = TestFile::new(extension, &bytes);
            assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.artist, "A; B", "{extension}");
            file.save_title("Новое").unwrap();
            let saved = file.bytes();
            assert_eq!(file.title(), "Новое", "{extension}");
            assert!(contains(&saved, b"ID3\x03"), "{extension}: version changed");
            assert!(contains(&saved, &kept), "{extension}: frames changed");
            if extension == "wav" {
                assert!(saved.ends_with(b"cue \x04\0\0\0CUES"));
            }

            // Editing the field itself keeps both values
            let meta = AudioMetadata { artist: "A; C".into(), ..Default::default() };
            save(&file.0, &meta, &[TagField::Artist]).unwrap();
            assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.artist, "A; C", "{extension}");
        }
    }

    const SYNCED: &str = "[ar:Кино]\n[00:12.34]Группа крови — на рукаве\n[00:17.05]\n[01:02.00]It's; a line 🎵";

    fn save_lyrics(file: &TestFile, text: &str) {
        let meta = AudioMetadata { title: "Not saved".into(), lyrics: text.into(), ..Default::default() };
        save(&file.0, &meta, &[TagField::Lyrics]).unwrap();
    }

    /// Lyrics are added, replaced by a longer text and removed; everything else stays
    #[test]
    fn lyrics_round_trip_in_every_format_keeps_other_tags_and_audio() {
        let v23 = tag_v23(&[frame(b"TIT2", 0, b"\0Old"), v23_frames()].concat());
        let v24 = [frame(b"TIT2", 0, b"\x03Old"), frame(b"TPE1", 0, b"\x03A\0B"), frame(b"PRIV", 0, b"own\0\x01")];
        let cover = frame(b"APIC", 0, b"\0image/jpeg\0\x03\0\xFF\xD8\xFF\xE0cover");
        let v23 = {
            let frames = [&v23[10..], &cover].concat();
            tag_v23(&frames)
        };
        let audio = [7u8; 44100];
        let mut chunks = [&b"id3 "[..], &(v23.len() as u32).to_le_bytes(), &v23].concat();
        if v23.len() % 2 != 0 {
            chunks.push(0);
        }
        let info = b"LIST\x1c\0\0\0INFOINAM\x04\0\0\0Old\0ISFT\x04\0\0\0App\0";
        chunks.extend(info);
        let comments = ["TITLE=Old", "ARTIST=A", "ARTIST=B", "SERATO_MARKERS_V2=AAAA", "DATE=2019-03-07"];
        let vorbis: Vec<&[u8]> = vec![b"ARTIST=A", b"ARTIST=B", b"SERATO_MARKERS_V2=AAAA", b"DATE=2019-03-07"];
        let (flac, _, flac_audio) = flac_file(&comments, &[]);
        let mp4_foreign = [
            mp4_atom(b"\xa9ART", &[mp4_data_atom(1, b"A"), mp4_data_atom(1, b"B")].concat()),
            mp4_freeform("serato_overview", "opaque"),
        ];
        let ilst = [&mp4_atom(b"\xa9nam", &mp4_data_atom(1, b"Old"))[..], &mp4_foreign.concat()].concat();
        let id3 = v23_frames();

        let cases: Vec<(&str, Vec<u8>, Vec<&[u8]>)> = vec![
            ("mp3", [v23.clone(), mpeg_audio()].concat(), vec![&id3, &cover]),
            ("mp3", mp3(0, &v24), vec![&v24[1], &v24[2]]),
            ("wav", wav(44100, &audio, &chunks), vec![&id3, &cover, info, &audio]),
            ("aiff", aiff(&v23), vec![&id3, &cover, &audio]),
            ("flac", flac, [vorbis.clone(), vec![&flac_audio]].concat()),
            ("ogg", vorbis_file(&comments), vorbis.clone()),
            ("opus", opus_file(&comments), vorbis),
            ("m4a", minimal_m4a(&ilst, &audio), vec![&mp4_foreign[0], &mp4_foreign[1], &audio]),
        ];
        for (format, bytes, kept) in cases {
            let file = TestFile::new(format, &bytes);
            let load = || crate::audio::load_track(&file.0).unwrap().metadata;
            let mut expected = load();
            assert_eq!((expected.title.as_str(), expected.lyrics.as_str()), ("Old", ""), "{format}");
            for text in [SYNCED.to_string(), format!("Плейн; text\n\n{SYNCED}\nおわり"), String::new()] {
                save_lyrics(&file, &text);
                expected.lyrics = text;
                assert_eq!(load(), expected, "{format}: another field changed");
                let saved = file.bytes();
                for needle in &kept {
                    assert!(contains(&saved, needle), "{format}: lost {:?}", String::from_utf8_lossy(needle));
                }
                if format == "mp3" {
                    assert!(saved.ends_with(&mpeg_audio()));
                }
            }
        }
    }

    #[test]
    fn lyrics_frame_uses_the_encoding_of_the_tag_and_replaces_only_the_displayed_one() {
        let text = "[00:01.00]Привет\n[00:02.00]мир";
        let utf16: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let german = frame(b"USLT", 0, b"\0deuTranslation\0Zeile");
        let french = frame(b"USLT", 0, b"\0fra\0Ligne");

        let file = TestFile::new("mp3", &[tag_v23(&[german.clone(), french].concat()), mpeg_audio()].concat());
        assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.lyrics, "Ligne");
        save_lyrics(&file, text);
        let body = [&b"\x01fra\xFF\xFE\0\0\xFF\xFE"[..], &utf16].concat();
        assert!(contains(&file.bytes(), &[&german[..], b"USLT\0\0\0", &[body.len() as u8, 0, 0], &body].concat()));
        assert!(!contains(&file.bytes(), b"Ligne"));

        let file = TestFile::new("mp3", &mp3(0, &[frame(b"TIT2", 0, b"\x03Old")]));
        save_lyrics(&file, text);
        let body = [&b"\x03eng\0"[..], text.as_bytes()].concat();
        assert!(contains(&file.bytes(), &frame(b"USLT", 0, &body)));
    }

    #[test]
    fn vorbis_lyrics_keep_other_entries_and_replace_unsynced_ones() {
        let saved = |entries: &[&str], lyrics: &str| -> Vec<String> {
            let mut tag = VorbisComments::default();
            for (key, value) in entries.iter().filter_map(|e| e.split_once('=')) {
                tag.push(key.into(), value.into());
            }
            let meta = AudioMetadata { lyrics: lyrics.into(), ..Default::default() };
            Edits::new(&meta, &[TagField::Lyrics]).unwrap().apply_to_vorbis(&mut tag);
            tag.items().map(|(k, v)| format!("{k}={v}")).collect()
        };
        assert_eq!(
            saved(&["LYRICS=one", "ARTIST=A", "lyrics=two", "ARTIST=B", "UNSYNCEDLYRICS=three"], "x;\ny"),
            ["LYRICS=x;\ny", "ARTIST=A", "lyrics=two", "ARTIST=B", "UNSYNCEDLYRICS=three"]
        );
        assert_eq!(saved(&["UNSYNCEDLYRICS=old", "ARTIST=A"], "new"), ["LYRICS=new", "ARTIST=A"]);
        assert_eq!(saved(&["ARTIST=A", "ARTIST=B"], "new"), ["ARTIST=A", "ARTIST=B", "LYRICS=new"]);
        assert_eq!(saved(&["LYRICS=a", "ARTIST=A", "UNSYNCEDLYRICS=b"], ""), ["ARTIST=A"]);

        let (flac, ..) = flac_file(&["TITLE=T", "UNSYNCEDLYRICS=Old words"], &[]);
        let file = TestFile::new("flac", &flac);
        assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.lyrics, "Old words");
    }

    #[test]
    fn id3v23_fields_can_be_written_and_read_back() {
        for start in [mpeg_audio(), [tag_v23(&v23_frames()), mpeg_audio()].concat()] {
            let file = TestFile::new("mp3", &start);
            let meta = AudioMetadata {
                title: "Título".into(),
                album: "Альбом".into(),
                year: "2024".into(),
                track_number: "3".into(),
                track_total: "12".into(),
                comment: "Привет".into(),
                catalog_number: "КАТ-1".into(),
                artwork: Some(png_artwork(1, 2, 3)),
                ..Default::default()
            };
            save(&file.0, &meta, ALL_FIELDS).unwrap();
            let loaded = crate::audio::load_track(&file.0).unwrap().metadata;
            assert_eq!(loaded.title, meta.title);
            assert_eq!(loaded.album, meta.album);
            assert_eq!(loaded.year, "2024");
            assert_eq!((loaded.track_number.as_str(), loaded.track_total.as_str()), ("3", "12"));
            assert_eq!(loaded.comment, meta.comment);
            assert_eq!(loaded.catalog_number, meta.catalog_number);
            assert_eq!(loaded.artwork.unwrap().data_url, meta.artwork.clone().unwrap().data_url);
            save(&file.0, &AudioMetadata::default(), &[TagField::Artwork, TagField::Comment]).unwrap();
            let loaded = crate::audio::load_track(&file.0).unwrap().metadata;
            assert!(loaded.artwork.is_none() && loaded.comment.is_empty());
            assert!(file.bytes().ends_with(&mpeg_audio()));
        }
    }

    #[test]
    fn oversized_id3_header_is_rejected() {
        let mut original = mp3(0, &[frame(b"TIT2", 0, b"\x03Old")]);
        original[6..10].copy_from_slice(&[0x7F; 4]);
        let file = TestFile::new("mp3", &original);
        assert!(file.save_title("New").is_err());
        assert_eq!(file.bytes(), original);
    }

    #[test]
    fn non_ascii_year_does_not_panic() {
        let original = mp3(0, &[frame(b"TIT2", 0, b"\x03Old")]);
        let file = TestFile::new("mp3", &original);
        let meta = AudioMetadata { title: "New".into(), year: "平成30".into(), ..Default::default() };
        save(&file.0, &meta, &[TagField::Title]).unwrap();
        assert!(save(&file.0, &meta, &[TagField::Year]).is_err());
        assert_eq!(file.title(), "New");
    }

    #[test]
    fn failed_save_leaves_no_temporary_file() {
        let folder = std::env::temp_dir().join(format!("tagcraft-test-{}", Uuid::new_v4()));
        fs::create_dir(&folder).unwrap();
        let path = folder.join("a.wav");
        fs::write(&path, wav(88200, &[7u8; 44100], b"")).unwrap();
        let result = save(&path, &AudioMetadata::default(), &[TagField::Title]);
        let count = fs::read_dir(&folder).unwrap().count();
        fs::remove_dir_all(&folder).unwrap();
        assert!(result.is_err());
        assert_eq!(count, 1);
    }

    fn png_artwork(r: u8, g: u8, b: u8) -> crate::models::ArtworkPayload {
        let mut img = image::RgbImage::new(2, 2);
        for pixel in img.pixels_mut() {
            *pixel = image::Rgb([r, g, b]);
        }
        let mut buf = std::io::Cursor::new(Vec::new());
        img.write_to(&mut buf, image::ImageFormat::Png).unwrap();
        crate::audio::build_artwork_payload(&buf.into_inner(), Some("image/png")).unwrap()
    }

    fn vorbis_comment_payload(vendor: &str, entries: &[&str]) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend((vendor.len() as u32).to_le_bytes());
        out.extend(vendor.as_bytes());
        out.extend((entries.len() as u32).to_le_bytes());
        for e in entries {
            out.extend((e.len() as u32).to_le_bytes());
            out.extend(e.as_bytes());
        }
        out
    }

    fn flac_block(block_type: u8, payload: &[u8], last: bool) -> Vec<u8> {
        let len = payload.len() as u32;
        let mut out = vec![(if last { 0x80 } else { 0x00 }) | block_type];
        out.extend(&len.to_be_bytes()[1..]);
        out.extend(payload);
        out
    }

    fn flac_file(comments: &[&str], extra_blocks: &[Vec<u8>]) -> (Vec<u8>, Vec<u8>, Vec<u8>) {
        // 44.1 kHz, 2 ch, 16-bit, 44100 samples (1s)
        let mut stream_info = [0u8; 34];
        stream_info[0..4].copy_from_slice(&[0x10, 0x00, 0x10, 0x00]);
        stream_info[10] = 0x0A;
        stream_info[11] = 0xC4;
        stream_info[12] = 0x42;
        stream_info[13] = 0xF0;
        stream_info[14..18].copy_from_slice(&44100u32.to_be_bytes());

        let vc_block = flac_block(4, &vorbis_comment_payload("reference libFLAC", comments), false);
        let audio = [vec![0xFF, 0xF8, 0x69, 0x08], vec![0x55; 2048]].concat();

        let mut file = b"fLaC".to_vec();
        file.extend(flac_block(0, &stream_info, false));
        file.extend(&vc_block);
        for blk in extra_blocks {
            file.extend(blk);
        }
        file.extend(flac_block(1, &[0u8; 64], true));
        file.extend(&audio);
        (file, vc_block, audio)
    }

    fn ogg_crc(data: &[u8]) -> u32 {
        let mut crc = 0u32;
        for &byte in data {
            crc ^= u32::from(byte) << 24;
            for _ in 0..8 {
                crc = if crc & 0x8000_0000 != 0 { (crc << 1) ^ 0x04C1_1DB7 } else { crc << 1 };
            }
        }
        crc
    }

    fn ogg_page(packets: &[&[u8]], seq: u32, granule: u64, flags: u8) -> Vec<u8> {
        let mut segs = Vec::new();
        let mut payload = Vec::new();
        for pkt in packets {
            let mut left = pkt.len();
            while left >= 255 {
                segs.push(255u8);
                left -= 255;
            }
            segs.push(left as u8);
            payload.extend_from_slice(pkt);
        }
        let mut page = Vec::with_capacity(27 + segs.len() + payload.len());
        page.extend_from_slice(b"OggS");
        page.push(0);
        page.push(flags);
        page.extend_from_slice(&granule.to_le_bytes());
        page.extend_from_slice(&0x1234_5678u32.to_le_bytes());
        page.extend_from_slice(&seq.to_le_bytes());
        page.extend_from_slice(&[0, 0, 0, 0]);
        page.push(segs.len() as u8);
        page.extend_from_slice(&segs);
        page.extend_from_slice(&payload);
        let crc = ogg_crc(&page);
        page[22..26].copy_from_slice(&crc.to_le_bytes());
        page
    }

    fn opus_file(comments: &[&str]) -> Vec<u8> {
        let mut head = b"OpusHead".to_vec();
        head.extend_from_slice(&[1, 2, 0x38, 0x01, 0x80, 0xBB, 0x00, 0x00, 0, 0, 0]);
        let mut tags = b"OpusTags".to_vec();
        tags.extend(vorbis_comment_payload("libopus", comments));
        [
            ogg_page(&[&head], 0, 0, 0x02),
            ogg_page(&[&tags], 1, 0, 0x00),
            ogg_page(&[&[0u8; 64]], 2, 48312, 0x04),
        ]
        .concat()
    }

    fn vorbis_file(comments: &[&str]) -> Vec<u8> {
        let mut ident = b"\x01vorbis".to_vec();
        ident.extend_from_slice(&0u32.to_le_bytes()); // version
        ident.push(2); // channels
        ident.extend_from_slice(&44100u32.to_le_bytes()); // sample rate
        ident.extend_from_slice(&0u32.to_le_bytes()); // bitrate max
        ident.extend_from_slice(&128000u32.to_le_bytes()); // bitrate nominal
        ident.extend_from_slice(&0u32.to_le_bytes()); // bitrate min
        ident.push(0xB8); // blocksize
        ident.push(1); // framing

        let mut vc = b"\x03vorbis".to_vec();
        vc.extend(vorbis_comment_payload("libvorbis", comments));
        vc.push(1); // framing bit

        let mut setup = b"\x05vorbis".to_vec();
        setup.extend_from_slice(&[0u8; 64]);

        [
            ogg_page(&[&ident], 0, 0, 0x02),
            ogg_page(&[&vc, &setup], 1, 0, 0x00),
            ogg_page(&[&[0u8; 64]], 2, 44100, 0x04),
        ]
        .concat()
    }

    #[test]
    fn flac_artwork_only_save_preserves_multi_value_artists_and_vorbis_comment_block() {
        let comments = [
            "ARTIST=Artist A",
            "ARTIST=Artist B",
            "ALBUMARTIST=Artist A",
            "TITLE=Track One",
        ];
        let (bytes, vc_block, audio) = flac_file(&comments, &[]);
        let file = TestFile::new("flac", &bytes);

        let loaded = crate::audio::load_track(&file.0).unwrap();
        assert_eq!(loaded.metadata.artist, "Artist A; Artist B");
        assert_eq!(loaded.metadata.album_artist, "Artist A");

        let mut edited = loaded.metadata.clone();
        let cover = png_artwork(200, 40, 80);
        edited.artwork = Some(cover.clone());
        save(&file.0, &edited, &[TagField::Artwork]).unwrap();

        let saved_bytes = file.bytes();
        // VORBIS_COMMENT block must remain byte-for-byte untouched when only artwork changed
        assert!(contains(&saved_bytes, &vc_block));
        assert!(saved_bytes.ends_with(&audio));

        let mut reader = File::open(&file.0).unwrap();
        let parsed = FlacFile::read_from(&mut reader, ParseOptions::new()).unwrap();
        let vc = parsed.vorbis_comments().unwrap();
        assert_eq!(vc.get_all("ARTIST").collect::<Vec<_>>(), vec!["Artist A", "Artist B"]);
        assert_eq!(vc.get_all("ALBUMARTIST").collect::<Vec<_>>(), vec!["Artist A"]);
        assert_eq!(parsed.pictures().len(), 1);

        let reloaded = crate::audio::load_track(&file.0).unwrap();
        assert_eq!(reloaded.metadata.artist, "Artist A; Artist B");
        assert_eq!(reloaded.metadata.album_artist, "Artist A");
        assert_eq!(reloaded.metadata.artwork.unwrap().content_hash, cover.content_hash);
    }

    #[test]
    fn flac_ogg_and_opus_preserve_multi_value_artist_order_on_other_field_and_artwork_edits() {
        let comments = [
            "ARTIST=Artist A",
            "ARTIST=Artist B",
            "ALBUMARTIST=Artist A",
            "TITLE=Old Title",
        ];

        // 1. Editing TITLE after multi-value ARTISTs must keep both ARTIST entries in exact order
        let (flac_bytes, _, _) = flac_file(&comments, &[]);
        let flac = TestFile::new("flac", &flac_bytes);
        flac.save_title("New Title").unwrap();
        let mut r = File::open(&flac.0).unwrap();
        let parsed_flac = FlacFile::read_from(&mut r, ParseOptions::new()).unwrap();
        let vc = parsed_flac.vorbis_comments().unwrap();
        assert_eq!(vc.get_all("ARTIST").collect::<Vec<_>>(), vec!["Artist A", "Artist B"]);
        assert_eq!(vc.get_all("ALBUMARTIST").collect::<Vec<_>>(), vec!["Artist A"]);
        assert_eq!(vc.get_all("TITLE").collect::<Vec<_>>(), vec!["New Title"]);

        // 2. OGG Vorbis: artwork-only save AND title edit keep separate ordered ARTIST entries
        let ogg = TestFile::new("ogg", &vorbis_file(&comments));
        let mut meta = crate::audio::load_track(&ogg.0).unwrap().metadata;
        let cover = png_artwork(30, 120, 220);
        meta.artwork = Some(cover.clone());
        save(&ogg.0, &meta, &[TagField::Artwork]).unwrap();
        meta.title = "New Title".into();
        save(&ogg.0, &meta, &[TagField::Title]).unwrap();
        let mut r = File::open(&ogg.0).unwrap();
        let parsed_ogg = VorbisFile::read_from(&mut r, ParseOptions::new()).unwrap();
        let ogg_vc = parsed_ogg.vorbis_comments();
        assert_eq!(ogg_vc.get_all("ARTIST").collect::<Vec<_>>(), vec!["Artist A", "Artist B"]);
        assert_eq!(ogg_vc.get_all("ALBUMARTIST").collect::<Vec<_>>(), vec!["Artist A"]);
        assert_eq!(ogg_vc.get_all("TITLE").collect::<Vec<_>>(), vec!["New Title"]);
        assert_eq!(ogg_vc.pictures().len(), 1);

        // 3. Opus: artwork-only save AND title edit keep separate ordered ARTIST entries
        let opus = TestFile::new("opus", &opus_file(&comments));
        let mut meta = crate::audio::load_track(&opus.0).unwrap().metadata;
        meta.artwork = Some(cover);
        save(&opus.0, &meta, &[TagField::Artwork]).unwrap();
        meta.title = "New Title".into();
        save(&opus.0, &meta, &[TagField::Title]).unwrap();
        let mut r = File::open(&opus.0).unwrap();
        let parsed_opus = OpusFile::read_from(&mut r, ParseOptions::new()).unwrap();
        let opus_vc = parsed_opus.vorbis_comments();
        assert_eq!(opus_vc.get_all("ARTIST").collect::<Vec<_>>(), vec!["Artist A", "Artist B"]);
        assert_eq!(opus_vc.get_all("ALBUMARTIST").collect::<Vec<_>>(), vec!["Artist A"]);
        assert_eq!(opus_vc.get_all("TITLE").collect::<Vec<_>>(), vec!["New Title"]);
        assert_eq!(opus_vc.pictures().len(), 1);
    }

    fn mp4_atom(kind: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let len = (8 + payload.len()) as u32;
        [&len.to_be_bytes()[..], &kind[..], payload].concat()
    }

    fn mp4_data_atom(kind: u32, value: &[u8]) -> Vec<u8> {
        mp4_atom(b"data", &[&kind.to_be_bytes()[..], &[0, 0, 0, 0], value].concat())
    }

    fn mp4_freeform(name: &str, value: &str) -> Vec<u8> {
        let mean = mp4_atom(b"mean", &[&[0, 0, 0, 0][..], b"com.apple.iTunes"].concat());
        let name_atom = mp4_atom(b"name", &[&[0, 0, 0, 0][..], name.as_bytes()].concat());
        let data = mp4_data_atom(1, value.as_bytes());
        mp4_atom(b"----", &[mean, name_atom, data].concat())
    }

    fn minimal_m4a(ilst_items: &[u8], audio: &[u8]) -> Vec<u8> {
        let ftyp = mp4_atom(b"ftyp", b"M4A \0\0\0\0M4A isom");
        let mut mvhd_payload = vec![0u8; 100];
        mvhd_payload[12..16].copy_from_slice(&1000u32.to_be_bytes());
        mvhd_payload[16..20].copy_from_slice(&1000u32.to_be_bytes());
        let mvhd = mp4_atom(b"mvhd", &mvhd_payload);

        let mut mdhd_payload = vec![0u8; 24];
        mdhd_payload[12..16].copy_from_slice(&44100u32.to_be_bytes());
        mdhd_payload[16..20].copy_from_slice(&44100u32.to_be_bytes());
        let mdhd = mp4_atom(b"mdhd", &mdhd_payload);

        let soun_hdlr = mp4_atom(b"hdlr", &[&[0u8; 8][..], b"soun", &[0u8; 13]].concat());
        let mut mp4a_payload = vec![0u8; 28];
        mp4a_payload[7] = 1; // data_ref_idx
        mp4a_payload[16..18].copy_from_slice(&2u16.to_be_bytes()); // channels
        mp4a_payload[18..20].copy_from_slice(&16u16.to_be_bytes()); // sample size
        mp4a_payload[24..28].copy_from_slice(&(44100u32 << 16).to_be_bytes());
        let mp4a = mp4_atom(b"mp4a", &mp4a_payload);
        let stsd = mp4_atom(b"stsd", &[&[0u8; 4][..], &1u32.to_be_bytes(), &mp4a].concat());

        let mdir_hdlr = mp4_atom(b"hdlr", &[&[0u8; 8][..], b"mdirappl", &[0u8; 9]].concat());
        let ilst = mp4_atom(b"ilst", ilst_items);
        let udta = mp4_atom(b"udta", &mp4_atom(b"meta", &[&[0u8; 4][..], &mdir_hdlr, &ilst].concat()));

        let build_moov = |chunk_offset: u32| {
            let stco = mp4_atom(
                b"stco",
                &[&[0u8; 4][..], &1u32.to_be_bytes(), &chunk_offset.to_be_bytes()].concat(),
            );
            let stbl = mp4_atom(b"stbl", &[stsd.as_slice(), &stco].concat());
            let minf = mp4_atom(b"minf", &stbl);
            let mdia = mp4_atom(b"mdia", &[mdhd.as_slice(), &soun_hdlr, &minf].concat());
            let trak = mp4_atom(b"trak", &mdia);
            mp4_atom(b"moov", &[mvhd.as_slice(), &trak, &udta].concat())
        };

        let offset = (ftyp.len() + build_moov(0).len() + 8) as u32;
        [ftyp, build_moov(offset), mp4_atom(b"mdat", audio)].concat()
    }

    #[test]
    fn id3_total_without_number_roundtrips_as_empty_number_and_preserves_bytes() {
        let priv_frame = frame(b"PRIV", 0, b"TRAKTOR4\0secret");
        let txxx_frame = frame(b"TXXX", 0, b"\0MusicBrainz Album Id\0abc-123");
        let audio = mpeg_audio();
        let file = TestFile::new(
            "mp3",
            &[
                tag_v23(&[frame(b"TIT2", 0, b"\0Old"), priv_frame.clone(), txxx_frame.clone()].concat()),
                audio.clone(),
            ]
            .concat(),
        );

        let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
        meta.track_number = String::new();
        meta.track_total = "12".into();
        meta.disc_number = String::new();
        meta.disc_total = "2".into();
        save(
            &file.0,
            &meta,
            &[
                TagField::TrackNumber,
                TagField::TrackTotal,
                TagField::DiscNumber,
                TagField::DiscTotal,
            ],
        )
        .unwrap();

        let bytes = file.bytes();
        assert!(contains(&bytes, &frame(b"TRCK", 0, b"\00/12")));
        assert!(contains(&bytes, &frame(b"TPOS", 0, b"\00/2")));
        assert!(contains(&bytes, &priv_frame));
        assert!(contains(&bytes, &txxx_frame));
        assert!(bytes.ends_with(&audio));

        let reloaded = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(reloaded.track_number, "");
        assert_eq!(reloaded.track_total, "12");
        assert_eq!(reloaded.disc_number, "");
        assert_eq!(reloaded.disc_total, "2");
    }

    #[test]
    fn mp4_label_edit_removes_both_label_and_publisher_and_preserves_audio_and_foreign_atoms() {
        let audio: Vec<u8> = (0..4000).map(|i| (i * 37 % 251) as u8).collect();
        let title = mp4_atom(b"\xa9nam", &mp4_data_atom(1, b"Old Title"));
        let smpb = mp4_freeform("iTunSMPB", " 00000000 00000840 000001C4");
        let serato = mp4_freeform("serato_overview", "opaque");
        let publisher = mp4_freeform("PUBLISHER", "Old Publisher");
        let old_label = mp4_freeform("LABEL", "Old Label");

        let bytes = minimal_m4a(
            &[title.as_slice(), &smpb, &serato, &publisher, &old_label].concat(),
            &audio,
        );
        let file = TestFile::new("m4a", &bytes);

        let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
        assert!(!meta.label.is_empty());

        meta.label = "New Label".into();
        save(&file.0, &meta, &[TagField::Label]).unwrap();

        let saved = file.bytes();
        assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.label, "New Label");
        assert!(!contains(&saved, b"PUBLISHER"), "PUBLISHER atom must be removed");
        assert!(!contains(&saved, b"Old Label"), "Old LABEL atom must be replaced");
        assert!(contains(&saved, &smpb));
        assert!(contains(&saved, &serato));
        assert!(saved.ends_with(&mp4_atom(b"mdat", &audio)));

        // Clearing label on a PUBLISHER-only file must read PUBLISHER and remove it completely
        let pub_only_bytes = minimal_m4a(
            &[title.as_slice(), &smpb, &serato, &publisher].concat(),
            &audio,
        );
        let pub_only = TestFile::new("m4a", &pub_only_bytes);
        let mut pub_meta = crate::audio::load_track(&pub_only.0).unwrap().metadata;
        assert_eq!(pub_meta.label, "Old Publisher");
        pub_meta.label = String::new();
        save(&pub_only.0, &pub_meta, &[TagField::Label]).unwrap();

        let cleared = pub_only.bytes();
        assert_eq!(crate::audio::load_track(&pub_only.0).unwrap().metadata.label, "");
        assert!(!contains(&cleared, b"PUBLISHER"));
        assert!(!contains(&cleared, b"LABEL"));
        assert!(contains(&cleared, &smpb));
        assert!(contains(&cleared, &serato));
        assert!(cleared.ends_with(&mp4_atom(b"mdat", &audio)));
    }

    #[test]
    fn id3v1_only_mp3_first_write_migrates_visible_fields_and_preserves_audio_and_v1() {
        let pad = |s: &str, len: usize| -> Vec<u8> {
            let mut v = s.as_bytes()[..s.len().min(len)].to_vec();
            v.resize(len, 0);
            v
        };
        let mut id3v1 = b"TAG".to_vec();
        id3v1.extend(pad("V1 Title", 30));
        id3v1.extend(pad("V1 Artist", 30));
        id3v1.extend(pad("V1 Album", 30));
        id3v1.extend(pad("1999", 4));
        id3v1.extend(pad("V1 Comment", 28));
        id3v1.extend([0, 5, 17]); // track 5, Rock
        assert_eq!(id3v1.len(), 128);

        let audio = mpeg_audio();
        let file = TestFile::new("mp3", &[audio.as_slice(), &id3v1].concat());

        let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(meta.title, "V1 Title");
        assert_eq!(meta.artist, "V1 Artist");
        assert_eq!(meta.album, "V1 Album");
        assert_eq!(meta.year, "1999");
        assert_eq!(meta.track_number, "5");
        assert_eq!(meta.genre, "Rock");

        meta.title = "Edited Title".into();
        save(&file.0, &meta, &[TagField::Title]).unwrap();

        let saved = file.bytes();
        assert!(saved.starts_with(b"ID3"));
        assert!(saved.ends_with(&[audio.as_slice(), &id3v1].concat()));

        let reloaded = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(reloaded.title, "Edited Title");
        assert_eq!(reloaded.artist, "V1 Artist");
        assert_eq!(reloaded.album, "V1 Album");
        assert_eq!(reloaded.year, "1999");
        assert_eq!(reloaded.track_number, "5");
        assert_eq!(reloaded.genre, "Rock");
    }

    #[test]
    fn repeated_tcon_frames_read_decoded_joined_and_write_multi_value() {
        let priv_frame = frame(b"PRIV", 0, b"TRAKTOR4\0secret");
        let tcon_house = frame(b"TCON", 0, b"\0House");
        let tcon_techno = frame(b"TCON", 0, b"\0Techno");
        let audio = mpeg_audio();

        // 1. Numeric ID3v1 genre code in repeated TCON: "(17)" -> "Rock"
        let numeric_file = TestFile::new(
            "mp3",
            &[
                tag_v23(
                    &[
                        frame(b"TIT2", 0, b"\0Track"),
                        frame(b"TCON", 0, b"\0(17)"),
                        tcon_techno.clone(),
                    ]
                    .concat(),
                ),
                audio.clone(),
            ]
            .concat(),
        );
        assert_eq!(
            crate::audio::load_track(&numeric_file.0).unwrap().metadata.genre,
            "Rock; Techno"
        );

        // 2. Repeated TCON "House" + "Techno"
        let file = TestFile::new(
            "mp3",
            &[
                tag_v23(
                    &[
                        frame(b"TIT2", 0, b"\0Old"),
                        tcon_house.clone(),
                        tcon_techno.clone(),
                        priv_frame.clone(),
                    ]
                    .concat(),
                ),
                audio.clone(),
            ]
            .concat(),
        );

        let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(meta.genre, "House; Techno");

        // Editing title alone leaves both TCON frames, PRIV, and audio byte-for-byte untouched
        meta.title = "New".into();
        save(&file.0, &meta, &[TagField::Title]).unwrap();
        let after_title = file.bytes();
        assert!(contains(&after_title, &[tcon_house.as_slice(), &tcon_techno].concat()));
        assert!(contains(&after_title, &priv_frame));
        assert!(after_title.ends_with(&audio));
        assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.genre, "House; Techno");

        // Adding "X" stores 3 values in the file while preserving PRIV and audio byte-for-byte
        meta.genre = "House; Techno; X".into();
        save(&file.0, &meta, &[TagField::Genre]).unwrap();
        let after_genre = file.bytes();
        assert!(contains(&after_genre, &priv_frame));
        assert!(after_genre.ends_with(&audio));

        let raw_tag = id3_raw::read_tag(&file.0, Container::Mp3).unwrap();
        assert_eq!(raw_tag.text_values(b"TCON"), vec!["House", "Techno", "X"]);
        assert_eq!(
            crate::audio::load_track(&file.0).unwrap().metadata.genre,
            "House; Techno; X"
        );
    }

    #[test]
    fn id3v2_without_core_fields_falls_back_to_id3v1_and_migrates_on_first_write() {
        let pad = |s: &str, len: usize| -> Vec<u8> {
            let mut v = s.as_bytes()[..s.len().min(len)].to_vec();
            v.resize(len, 0);
            v
        };
        let mut id3v1 = b"TAG".to_vec();
        id3v1.extend(pad("V1 Title", 30));
        id3v1.extend(pad("V1 Artist", 30));
        id3v1.extend(pad("V1 Album", 30));
        id3v1.extend(pad("1999", 4));
        id3v1.extend(pad("V1 Comment", 28));
        id3v1.extend([0, 5, 17]); // track 5, Rock
        assert_eq!(id3v1.len(), 128);

        let priv_frame = frame(b"PRIV", 0, b"TRAKTOR4\0keep-me");
        let audio = mpeg_audio();
        let file = TestFile::new(
            "mp3",
            &[tag_v23(&priv_frame), audio.clone(), id3v1.clone()].concat(),
        );

        let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(meta.title, "V1 Title");
        assert_eq!(meta.artist, "V1 Artist");
        assert_eq!(meta.album, "V1 Album");
        assert_eq!(meta.year, "1999");
        assert_eq!(meta.comment, "V1 Comment");
        assert_eq!(meta.track_number, "5");
        assert_eq!(meta.genre, "Rock");

        // Edit title and explicitly clear album; other visible v1 fields migrate, cleared album stays empty
        meta.title = "Edited Title".into();
        meta.album = String::new();
        save(&file.0, &meta, &[TagField::Title, TagField::Album]).unwrap();

        let saved = file.bytes();
        assert!(contains(&saved, &priv_frame), "PRIV frame must stay byte-for-byte");
        assert!(
            saved.ends_with(&[audio.as_slice(), &id3v1].concat()),
            "MPEG audio and ID3v1 block must stay byte-for-byte"
        );

        let raw_tag = id3_raw::read_tag(&file.0, Container::Mp3).unwrap();
        assert_eq!(raw_tag.text_values(b"TIT2"), vec!["Edited Title"]);
        assert_eq!(raw_tag.text_values(b"TPE1"), vec!["V1 Artist"]);
        assert!(raw_tag.text_values(b"TALB").is_empty());
        assert_eq!(raw_tag.text_values(b"TYER"), vec!["1999"]);
        assert_eq!(raw_tag.text_values(b"TCON"), vec!["Rock"]);
        assert_eq!(raw_tag.text_values(b"TRCK"), vec!["5"]);

        let reloaded = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!(reloaded.title, "Edited Title");
        assert_eq!(reloaded.artist, "V1 Artist");
        assert_eq!(reloaded.album, "");
        assert_eq!(reloaded.year, "1999");
        assert_eq!(reloaded.comment, "V1 Comment");
        assert_eq!(reloaded.track_number, "5");
        assert_eq!(reloaded.genre, "Rock");
    }

    fn v1_block(title: &[u8], artist: &[u8], album: &[u8]) -> Vec<u8> {
        let mut block = b"TAG".to_vec();
        for text in [title, artist, album] {
            let mut field = text.to_vec();
            field.resize(30, 0);
            block.extend(field);
        }
        block.resize(127, 0);
        block.push(17);
        block
    }

    #[test]
    fn id3v1_in_windows_1251_is_shown_and_migrated_as_cyrillic() {
        let audio = mpeg_audio();
        let cases: [(&[u8], &str); 5] = [
            (b"\xCF\xE5\xF1\xED\xFF", "\u{41f}\u{435}\u{441}\u{43d}\u{44f}"), // a whole Russian word
            (b"\xCC\xE0\xEAS\xE8\xEC", "\u{41c}\u{430}\u{43a}S\u{438}\u{43c}"), // Latin S inside
            (b"\xDF", "\u{42f}"),              // too short, the other fields decide
            (b"Bj\xF6rk", "Bj\u{f6}rk"),       // Latin-1 stays Latin-1 next to Russian text
            (b"Gr\xFC\xDFe", "Gr\u{fc}\u{df}e"),
        ];
        for (raw, expected) in cases {
            let block = v1_block(raw, b"\xC3\xF0\xF3\xEF\xEF\xE0", b"Album");
            let file = TestFile::new("mp3", &[audio.as_slice(), &block].concat());
            let shown = crate::audio::load_track(&file.0).unwrap().metadata;
            assert_eq!(shown.title, expected);
            assert_eq!(shown.artist, "\u{413}\u{440}\u{443}\u{43f}\u{43f}\u{430}");

            let edited = AudioMetadata { album: "New".into(), ..shown };
            save(&file.0, &edited, &[TagField::Album]).unwrap();
            let after = crate::audio::load_track(&file.0).unwrap().metadata;
            assert_eq!((after.title.as_str(), after.album.as_str()), (expected, "New"));
            assert!(fs::read(&file.0).unwrap().ends_with(&[audio.as_slice(), &block].concat()));
        }
        // Without any Russian word a lone letter stays Latin-1, and cut-off UTF-8 loses only its end
        let cut_off = ["\u{41f}".repeat(14).as_bytes(), b" \xD0"].concat();
        let block = v1_block(b"\xDF", b"Artist", &cut_off);
        let file = TestFile::new("mp3", &[audio.as_slice(), &block].concat());
        let shown = crate::audio::load_track(&file.0).unwrap().metadata;
        assert_eq!((shown.title.as_str(), shown.album.as_str()), ("\u{df}", "\u{41f}".repeat(14).as_str()));
    }

    #[test]
    fn genre_with_number_and_text_shows_the_text() {
        let file = TestFile::new(
            "mp3",
            &[tag_v23(&frame(b"TCON", 0, b"\0(4)Eurodisco")), mpeg_audio()].concat(),
        );
        assert_eq!(crate::audio::load_track(&file.0).unwrap().metadata.genre, "Eurodisco");
    }

    fn png(width: u32) -> Vec<u8> {
        let mut out = std::io::Cursor::new(Vec::new());
        image::RgbImage::new(width, 1).write_to(&mut out, image::ImageFormat::Png).unwrap();
        out.into_inner()
    }

    /// STREAMINFO and a cover, but no comment block
    fn flac_without_comments(picture: &[u8]) -> Vec<u8> {
        let (file, _, _) = flac_file(&[], &[]);
        let audio = file.windows(2).position(|w| w[0] == 0xFF && w[1] & 0xFC == 0xF8).unwrap();
        // "fLaC", then the header (4) and the body (34) of STREAMINFO
        [&file[..42], &flac_block(6, picture, true), &file[audio..]].concat()
    }

    #[test]
    fn save_without_a_sent_cover_keeps_the_cover_in_the_file() {
        // The UI leaves the cover out unless it was changed, also when the file has no tag yet
        let apic = [&b"\0image/png\0\x03\0"[..], &png(3)].concat();
        let mp3 = [tag_v23(&frame(b"APIC", 0, &apic)), mpeg_audio()].concat();

        let mut picture = 3u32.to_be_bytes().to_vec();
        picture.extend(9u32.to_be_bytes());
        picture.extend(b"image/png");
        picture.extend([0u8; 20]);
        picture.extend((png(3).len() as u32).to_be_bytes());
        picture.extend(png(3));

        for (extension, bytes) in [("mp3", mp3), ("flac", flac_without_comments(&picture))] {
            let file = TestFile::new(extension, &bytes);
            let mut meta = crate::audio::load_track(&file.0).unwrap().metadata;
            let cover = meta.artwork.take().expect("cover is shown before saving");
            assert_eq!((cover.width, cover.height), (3, 1));
            meta.album = "New".into();
            save(&file.0, &meta, &[TagField::Album]).unwrap();
            let after = crate::audio::load_track(&file.0).unwrap().metadata;
            assert_eq!(after.album, "New");
            assert_eq!(after.title, meta.title);
            assert_eq!(after.artwork.as_ref().unwrap().content_hash, cover.content_hash);

            save(&file.0, &AudioMetadata { artwork: None, ..after.clone() }, &[TagField::Artwork]).unwrap();
            assert!(crate::audio::load_track(&file.0).unwrap().metadata.artwork.is_none());
        }
    }
}
