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
use lofty::id3::v2::{
    CommentFrame, ExtendedTextFrame, Frame, FrameId, Id3v2Tag, Id3v2TagFlags, Id3v2Version,
    TextInformationFrame,
};
use lofty::iff::aiff::AiffFile;
use lofty::iff::wav::{RiffInfoList, WavFile};
use lofty::mp4::{Atom, AtomData, AtomIdent, DataType, Ilst, Mp4File};
use lofty::mpeg::MpegFile;
use lofty::ogg::{OggPictureStorage, OpusFile, VorbisComments, VorbisFile};
use lofty::picture::{MimeType, Picture, PictureInformation, PictureType};
use lofty::probe::Probe;
use lofty::properties::FileProperties;
use lofty::tag::{Accessor, TagExt};
use lofty::TextEncoding;
use uuid::Uuid;

use crate::audio::{decode_data_url, extract_year, normalize_image_for_embedding};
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
    TagField::Artwork,
];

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

    fs::rename(&temp.0, &path).map_err(|e| format!("Failed to replace the original file: {e}"))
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
        FileType::Mpeg => {
            normalize_unsync_flags(file).map_err(|e| format!("Failed to write tags: {e}"))?;
            let mut parsed: MpegFile = parse(file)?;
            check_unsync(parsed.id3v2())?;
            save_id3v2(parsed.id3v2_mut(), edits, file)
        }
        FileType::Aiff => {
            let mut parsed: AiffFile = parse(file)?;
            check_unsync(parsed.id3v2())?;
            save_id3v2(parsed.id3v2_mut(), edits, file)
        }
        FileType::Wav => {
            let mut parsed: WavFile = parse(file)?;
            if let Some(info) = parsed.riff_info_mut() {
                edits.apply_to_riff_info(info);
                info.save_to(file, options)
                    .map_err(|e| format!("Failed to write tags: {e}"))?;
                file.rewind().map_err(|e| format!("Failed to write tags: {e}"))?;
            }
            check_unsync(parsed.id3v2())?;
            save_id3v2(parsed.id3v2_mut(), edits, file)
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

fn save_id3v2(
    existing: Option<&mut Id3v2Tag>,
    edits: &Edits,
    file: &mut File,
) -> Result<(), LoftyError> {
    let mut new_tag = Id3v2Tag::new();
    // The visible values may come from an older tag type, so a new tag gets all of them
    let edits = edits.or_all_if(existing.is_none());
    let tag = existing.unwrap_or(&mut new_tag);
    edits.apply_to_id3v2(tag);
    // Header flags describe the old encoding of the tag, not the rewritten one
    tag.set_flags(Id3v2TagFlags::default());
    let mut output = Id3v2Tag::new();
    for frame in std::mem::take(tag) {
        output.insert(without_unsync_flag(frame));
    }
    output.save_to(file, WriteOptions::default())
}

/// See `normalize_unsync_flags`: such frames may already have been decoded incorrectly
fn check_unsync(tag: Option<&Id3v2Tag>) -> Result<(), String> {
    match tag {
        Some(t) if t.flags().unsynchronisation && t.original_version() == Id3v2Version::V4 => {
            Err("Unsupported ID3 tag encoding, file left unchanged".into())
        }
        _ => Ok(()),
    }
}

/// lofty decodes unsynchronised frames but writes their flag back, so readers would decode the
/// data a second time and damage it (Serato cue points, cover art)
fn without_unsync_flag(mut frame: Frame<'static>) -> Frame<'static> {
    macro_rules! clear_flag {
        ($($variant:ident),*) => {
            match &mut frame {
                $(Frame::$variant(f) => {
                    let mut flags = f.flags();
                    flags.unsynchronisation = false;
                    if flags.encryption.is_none() {
                        flags.data_length_indicator = None;
                    }
                    f.set_flags(flags);
                })*
                _ => {}
            }
        };
    }
    clear_flag!(
        Comment, UnsynchronizedText, Text, UserText, Url, UserUrl, Picture, Popularimeter, KeyValue,
        RelativeVolumeAdjustment, UniqueFileIdentifier, Ownership, EventTimingCodes, Private,
        Timestamp, Binary
    );
    frame
}

/// ID3v2.4 may mark both the tag and its frames as unsynchronised, meaning the same thing. lofty
/// decodes such frames twice, so only the frame flags are left. Changes no sizes.
fn normalize_unsync_flags(file: &mut File) -> io::Result<()> {
    let syncsafe = |b: &[u8]| b.iter().fold(0usize, |acc, &x| (acc << 7) | usize::from(x & 0x7F));
    file.rewind()?;
    let mut header = [0u8; 10];
    file.read_exact(&mut header)?;
    if &header[..4] == b"ID3\x04" && header[5] & 0xC0 == 0x80 {
        let mut tag = Vec::new();
        Read::by_ref(file).take(syncsafe(&header[6..]) as u64).read_to_end(&mut tag)?;
        let mut cursor = 0;
        while cursor + 10 <= tag.len() && tag[cursor] != 0 {
            tag[cursor + 9] |= 0x02;
            cursor += 10 + syncsafe(&tag[cursor + 4..cursor + 8]);
        }
        // Leave tags alone that do not consist of well-formed frames
        if cursor <= tag.len() && tag[cursor..].iter().take(10).all(|&b| b == 0) {
            header[5] &= !0x80;
            file.rewind()?;
            file.write_all(&header)?;
            file.write_all(&tag)?;
        }
    }
    file.rewind()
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
        let picture = match &meta.artwork {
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

    fn or_all_if(&self, all: bool) -> Self {
        let mut edits = self.clone();
        if all {
            edits.fields = ALL_FIELDS;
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

    fn apply_to_id3v2(&self, tag: &mut Id3v2Tag) {
        const TEXT_FRAMES: &[(TagField, &str)] = &[
            (TagField::Title, "TIT2"),
            (TagField::Artist, "TPE1"),
            (TagField::Album, "TALB"),
            (TagField::AlbumArtist, "TPE2"),
            (TagField::Genre, "TCON"),
            (TagField::Bpm, "TBPM"),
            (TagField::Composer, "TCOM"),
            (TagField::Isrc, "TSRC"),
            (TagField::Label, "TPUB"),
        ];
        fn set(tag: &mut Id3v2Tag, id: &'static str, value: String) {
            let id = FrameId::Valid(Cow::Borrowed(id));
            tag.remove(&id).for_each(drop);
            if !value.is_empty() {
                tag.insert(Frame::Text(TextInformationFrame::new(id, TextEncoding::UTF8, value)));
            }
        }

        for &(field, id) in TEXT_FRAMES {
            if self.changed(field) {
                let old_count = tag
                    .get_text(&FrameId::Valid(Cow::Borrowed(id)))
                    .map_or(0, |t| t.split('\0').filter(|v| !v.is_empty()).count());
                set(tag, id, self.values(field, old_count).join("\0"));
            }
        }
        for (number, total, id) in [
            (TagField::TrackNumber, TagField::TrackTotal, "TRCK"),
            (TagField::DiscNumber, TagField::DiscTotal, "TPOS"),
        ] {
            if self.any_changed(&[number, total]) {
                let value = match (self.text(number), self.text(total)) {
                    (n, "") => n.to_string(),
                    ("", t) => format!("0/{t}"),
                    (n, t) => format!("{n}/{t}"),
                };
                set(tag, id, value);
            }
        }
        if self.changed(TagField::CatalogNumber) {
            tag.retain(|f| {
                !matches!(f, Frame::UserText(t) if t.description.eq_ignore_ascii_case("CATALOGNUMBER") || t.description.eq_ignore_ascii_case("CATALOG NUMBER"))
            });
            let catno = self.text(TagField::CatalogNumber);
            if !catno.is_empty() {
                tag.insert(Frame::UserText(ExtendedTextFrame::new(
                    TextEncoding::UTF8,
                    "CATALOGNUMBER".to_string(),
                    catno.to_string(),
                )));
            }
        }
        if self.changed(TagField::Year) {
            for id in ["TDRC", "TYER", "TDAT", "TIME"] {
                tag.remove(&FrameId::Valid(Cow::Borrowed(id))).for_each(drop);
            }
            if let Some(year) = self.year {
                tag.set_year(year);
            }
        }
        if self.changed(TagField::Comment) {
            // Comments with a description belong to other programs (e.g. iTunSMPB gapless data)
            let old_language = tag
                .comments()
                .find(|c| c.description.is_empty())
                .map(|c| c.language);
            if let Some(language) = old_language {
                tag.retain(|f| {
                    !matches!(f, Frame::Comment(c) if c.description.is_empty() && c.language == language)
                });
            }
            let text = self.text(TagField::Comment);
            if !text.is_empty() {
                tag.insert(Frame::Comment(CommentFrame::new(
                    TextEncoding::UTF8,
                    old_language.unwrap_or(*b"eng"),
                    String::new(),
                    text.to_string(),
                )));
            }
        }
        if self.changed(TagField::Artwork) {
            let types: Vec<PictureType> = (&*tag)
                .into_iter()
                .filter_map(|f| match f {
                    Frame::Picture(p) => Some(p.picture.pic_type()),
                    _ => None,
                })
                .collect();
            let displayed = displayed_picture(types.into_iter());
            let mut index = 0;
            tag.retain(|f| {
                if !matches!(f, Frame::Picture(_)) {
                    return true;
                }
                let keep = self.picture.is_some() && Some(index) != displayed;
                index += 1;
                keep
            });
            if let Some(picture) = &self.picture {
                tag.insert_picture(picture.clone());
            }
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
            let values = self.values(TagField::Label, count(tag, &ident));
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
            assert!(contains(&file.bytes(), b"Serato\0\xFF\xE0\xFF\x00Z"));
            assert!(!contains(&file.bytes(), b"\0\x02\0a/b"));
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
}
