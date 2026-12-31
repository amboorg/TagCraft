//! Byte-level ID3v2 editing (MP3, WAV, AIFF), the counterpart of `ID3Codec.swift`.
//!
//! Only edited frames are replaced. Every other frame is copied as it is, in its place, and the tag
//! keeps its version (v2.2 becomes v2.3). Going through lofty would convert the whole tag to v2.4
//! and merge frames that occur several times.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::path::Path;

const PADDING: usize = 1024;
const MAX_TAG_SIZE: usize = 1 << 28;

pub const ID3V1_GENRES: &[&str] = &[
    "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop",
    "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop", "R&B", "Rap", "Reggae", "Rock",
    "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack",
    "Euro-Techno", "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance",
    "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip", "Gospel", "Noise",
    "AlternRock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop",
    "Instrumental Rock", "Ethnic", "Gothic", "Darkwave", "Techno-Industrial", "Electronic",
    "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta", "Top 40",
    "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave",
    "Psychedelic", "Rave", "Showtunes", "Trailer", "Lo-Fi", "Tribal", "Acid Punk",
    "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock", "Folk",
    "Folk-Rock", "National Folk", "Swing", "Fast Fusion", "Bebop", "Latin", "Revival",
    "Celtic", "Bluegrass", "Avantgarde", "Gothic Rock", "Progressive Rock", "Psychedelic Rock",
    "Symphonic Rock", "Slow Rock", "Big Band", "Chorus", "Easy Listening", "Acoustic",
    "Humour", "Speech", "Chanson", "Opera", "Chamber Music", "Sonata", "Symphony",
    "Booty Bass", "Primus", "Porn Groove", "Satire", "Slow Jam", "Club", "Tango", "Samba",
    "Folklore", "Ballad", "Power Ballad", "Rhythmic Soul", "Freestyle", "Duet", "Punk Rock",
    "Drum Solo", "A capella", "Euro-House", "Dance Hall", "Goa", "Drum & Bass", "Club-House",
    "Hardcore", "Terror", "Indie", "BritPop", "Negerpunk", "Polsk Punk", "Beat",
    "Christian Gangsta Rap", "Heavy Metal", "Black Metal", "Crossover", "Contemporary Christian",
    "Christian Rock", "Merengue", "Salsa", "Thrash Metal", "Anime", "JPop", "Synthpop",
];

/// Decodes numeric ID3v1 genre references like `"(17)"` or `"17"` to `"Rock"`, matching `ID3Codec.decodeGenre`.
pub fn decode_genre(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix('(') {
        if let Some(close) = rest.find(')') {
            let num_str = &rest[..close];
            let remainder = rest[close + 1..].trim();
            if !remainder.is_empty() {
                return remainder.to_string();
            }
            if let Ok(num) = num_str.parse::<usize>() {
                if let Some(&genre) = ID3V1_GENRES.get(num) {
                    return genre.to_string();
                }
            }
        }
    }
    if let Ok(num) = trimmed.parse::<usize>() {
        if let Some(&genre) = ID3V1_GENRES.get(num) {
            return genre.to_string();
        }
    }
    trimmed.to_string()
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Id3v1Data {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub year: String,
    pub comment: String,
    pub track_number: String,
    pub genre: String,
}

/// Windows-1251 characters 0x80..0xC0; the Cyrillic alphabet follows from 0xC0 on
const WINDOWS_1251: [char; 64] = [
    '\u{0402}', '\u{0403}', '\u{201A}', '\u{0453}', '\u{201E}', '\u{2026}', '\u{2020}', '\u{2021}',
    '\u{20AC}', '\u{2030}', '\u{0409}', '\u{2039}', '\u{040A}', '\u{040C}', '\u{040B}', '\u{040F}',
    '\u{0452}', '\u{2018}', '\u{2019}', '\u{201C}', '\u{201D}', '\u{2022}', '\u{2013}', '\u{2014}',
    '\u{FFFD}', '\u{2122}', '\u{0459}', '\u{203A}', '\u{045A}', '\u{045C}', '\u{045B}', '\u{045F}',
    '\u{00A0}', '\u{040E}', '\u{045E}', '\u{0408}', '\u{00A4}', '\u{0490}', '\u{00A6}', '\u{00A7}',
    '\u{0401}', '\u{00A9}', '\u{0404}', '\u{00AB}', '\u{00AC}', '\u{00AD}', '\u{00AE}', '\u{0407}',
    '\u{00B0}', '\u{00B1}', '\u{0406}', '\u{0456}', '\u{0491}', '\u{00B5}', '\u{00B6}', '\u{00B7}',
    '\u{0451}', '\u{2116}', '\u{0454}', '\u{00BB}', '\u{0458}', '\u{0405}', '\u{0455}', '\u{0457}',
];

/// ID3v1 does not say how its text is encoded. Old Russian programs wrote Windows-1251.
#[derive(Clone, Copy, PartialEq)]
enum V1Encoding {
    /// Whole words of letters above ASCII, which no Latin-1 language has
    Cyrillic,
    /// Such letters only between ASCII ones, e.g. "Bj\u{f6}rk"
    Latin,
    Unknown,
}

fn detect_v1_encoding(bytes: &[u8]) -> V1Encoding {
    let is_high = |b: u8| b >= 0xC0 || matches!(b, 0xA8 | 0xAA | 0xAF | 0xB2 | 0xB3 | 0xB8 | 0xBA | 0xBF);
    let mut result = V1Encoding::Unknown;
    for word in bytes.split(|&b| !is_high(b) && !b.is_ascii_alphabetic()) {
        let high = word.iter().filter(|&&b| is_high(b)).count();
        let longest = word.split(|&b| !is_high(b)).map(<[u8]>::len).max().unwrap_or(0);
        if longest >= 3 || (high >= 2 && high == word.len()) {
            return V1Encoding::Cyrillic;
        }
        if high > 0 && high < word.len() {
            result = V1Encoding::Latin;
        }
    }
    result
}

/// `others` is the rest of the block and decides about text that is too short to tell
fn decode_v1_field(bytes: &[u8], others: V1Encoding) -> String {
    let text: String = match std::str::from_utf8(bytes) {
        Ok(s) => s.to_string(),
        // Only the last character is incomplete: UTF-8 cut off at the end of the field
        Err(e) if e.error_len().is_none() && e.valid_up_to() > 0 && !bytes[..e.valid_up_to()].is_ascii() => {
            String::from_utf8_lossy(&bytes[..e.valid_up_to()]).into_owned()
        }
        Err(_) => {
            let own = detect_v1_encoding(bytes);
            let encoding = if own == V1Encoding::Unknown { others } else { own };
            let decode = |b: u8| match b {
                0x80..=0xBF if encoding == V1Encoding::Cyrillic => WINDOWS_1251[usize::from(b - 0x80)],
                0xC0.. if encoding == V1Encoding::Cyrillic => {
                    char::from_u32(0x0410 + u32::from(b - 0xC0)).unwrap_or('\u{FFFD}')
                }
                _ => char::from(b),
            };
            bytes.iter().map(|&b| decode(b)).collect()
        }
    };
    text.trim_matches(|c: char| c == '\0' || c.is_whitespace()).to_string()
}

/// Reads the trailing 128-byte ID3v1/v1.1 block if present, matching `ID3Codec.parseID3v1`.
pub fn read_id3v1(file: &mut File) -> Option<Id3v1Data> {
    let length = file.metadata().ok()?.len();
    if length < 128 {
        return None;
    }
    let tail = read_range(file, length - 128, 128).ok()?;
    let _ = file.rewind();
    if tail.len() < 128 || &tail[..3] != b"TAG" {
        return None;
    }
    let block = detect_v1_encoding(&tail[3..125]);
    let decode_v1_field = |bytes: &[u8]| decode_v1_field(bytes, block);
    let raw_year = decode_v1_field(&tail[93..97]);
    let year = crate::audio::extract_year(&raw_year);
    let (comment, track_number) = if tail[125] == 0 && tail[126] > 0 {
        (decode_v1_field(&tail[97..125]), tail[126].to_string())
    } else {
        (decode_v1_field(&tail[97..127]), String::new())
    };
    let genre = ID3V1_GENRES
        .get(usize::from(tail[127]))
        .copied()
        .unwrap_or_default()
        .to_string();
    Some(Id3v1Data {
        title: decode_v1_field(&tail[3..33]),
        artist: decode_v1_field(&tail[33..63]),
        album: decode_v1_field(&tail[63..93]),
        year,
        comment,
        track_number,
        genre,
    })
}

pub fn read_id3v1_path(path: &Path) -> Option<Id3v1Data> {
    let mut file = File::open(path).ok()?;
    read_id3v1(&mut file)
}

#[derive(Clone, Debug, PartialEq)]
pub struct RawFrame {
    pub id: [u8; 4],
    flags: [u8; 2],
    body: Vec<u8>,
}

#[derive(Debug)]
pub struct RawTag {
    pub major: u8,
    pub frames: Vec<RawFrame>,
}

pub struct RawPicture<'a> {
    pub mime: &'a str,
    pub data: &'a [u8],
}

fn unchanged(problem: &str) -> String {
    format!("{problem}, file left unchanged")
}

fn syncsafe(b: &[u8]) -> usize {
    b[..4].iter().fold(0, |acc, &x| (acc << 7) | usize::from(x & 0x7F))
}

fn big_endian(b: &[u8]) -> usize {
    b[..4].iter().fold(0, |acc, &x| (acc << 8) | usize::from(x))
}

fn encode_syncsafe(n: usize) -> [u8; 4] {
    [(n >> 21) as u8 & 0x7F, (n >> 14) as u8 & 0x7F, (n >> 7) as u8 & 0x7F, n as u8 & 0x7F]
}

fn remove_unsync(data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(data.len());
    let mut previous = 0u8;
    for &b in data {
        if !(previous == 0xFF && b == 0) {
            out.push(b);
        }
        previous = b;
    }
    out
}

/// iTunes pads three-letter IDs with a space or NUL in v2.3 tags
fn is_frame_id(id: &[u8]) -> bool {
    id.iter().enumerate().all(|(i, b)| {
        b.is_ascii_uppercase() || b.is_ascii_digit() || (i == 3 && (*b == b' ' || *b == 0))
    })
}

fn is_frame_boundary(offset: usize, payload: &[u8]) -> bool {
    offset == payload.len()
        || payload.get(offset) == Some(&0)
        || (offset + 10 <= payload.len() && is_frame_id(&payload[offset..offset + 4]))
}

fn upgraded_v22_id(id: &[u8]) -> Option<[u8; 4]> {
    const IDS: &[(&[u8; 3], &[u8; 4])] = &[
        (b"BUF", b"RBUF"), (b"CNT", b"PCNT"), (b"COM", b"COMM"), (b"CRA", b"AENC"), (b"ETC", b"ETCO"),
        (b"GEO", b"GEOB"), (b"IPL", b"IPLS"), (b"MCI", b"MCDI"), (b"MLL", b"MLLT"), (b"PIC", b"APIC"),
        (b"POP", b"POPM"), (b"REV", b"RVRB"), (b"SLT", b"SYLT"), (b"STC", b"SYTC"), (b"TAL", b"TALB"),
        (b"TBP", b"TBPM"), (b"TCM", b"TCOM"), (b"TCO", b"TCON"), (b"TCP", b"TCMP"), (b"TCR", b"TCOP"),
        (b"TDA", b"TDAT"), (b"TDY", b"TDLY"), (b"TEN", b"TENC"), (b"TFT", b"TFLT"), (b"TIM", b"TIME"),
        (b"TKE", b"TKEY"), (b"TLA", b"TLAN"), (b"TLE", b"TLEN"), (b"TMT", b"TMED"), (b"TOA", b"TOPE"),
        (b"TOF", b"TOFN"), (b"TOL", b"TOLY"), (b"TOR", b"TORY"), (b"TOT", b"TOAL"), (b"TP1", b"TPE1"),
        (b"TP2", b"TPE2"), (b"TP3", b"TPE3"), (b"TP4", b"TPE4"), (b"TPA", b"TPOS"), (b"TPB", b"TPUB"),
        (b"TRC", b"TSRC"), (b"TRD", b"TRDA"), (b"TRK", b"TRCK"), (b"TS2", b"TSO2"), (b"TSA", b"TSOA"),
        (b"TSC", b"TSOC"), (b"TSI", b"TSIZ"), (b"TSP", b"TSOP"), (b"TSS", b"TSSE"), (b"TST", b"TSOT"),
        (b"TT1", b"TIT1"), (b"TT2", b"TIT2"), (b"TT3", b"TIT3"), (b"TXT", b"TEXT"), (b"TXX", b"TXXX"),
        (b"TYE", b"TYER"), (b"UFI", b"UFID"), (b"ULT", b"USLT"), (b"WAF", b"WOAF"), (b"WAR", b"WOAR"),
        (b"WAS", b"WOAS"), (b"WCM", b"WCOM"), (b"WCP", b"WCOP"), (b"WPB", b"WPUB"), (b"WXX", b"WXXX"),
    ];
    IDS.iter().find(|(old, _)| &old[..] == id).map(|(_, new)| **new)
}

/// ID3v2.2 picture (three-letter format) to the v2.3 APIC layout (MIME type)
fn upgrade_pic_body(body: Vec<u8>) -> Vec<u8> {
    if body.len() <= 5 {
        return body;
    }
    let format = String::from_utf8_lossy(&body[1..4]).to_lowercase();
    let mime = match format.as_str() {
        "jpg" => "image/jpeg".to_string(),
        other => format!("image/{other}"),
    };
    [&body[..1], mime.as_bytes(), &[0], &body[4..]].concat()
}

/// Text up to the terminator and the bytes behind it
fn split_terminated(data: &[u8], encoding: u8) -> (&[u8], &[u8]) {
    if encoding == 1 || encoding == 2 {
        let mut i = 0;
        while i + 1 < data.len() {
            if data[i] == 0 && data[i + 1] == 0 {
                return (&data[..i], &data[i + 2..]);
            }
            i += 2;
        }
    } else if let Some(i) = data.iter().position(|&b| b == 0) {
        return (&data[..i], &data[i + 1..]);
    }
    (data, &[])
}

fn decode_text(data: &[u8], encoding: u8) -> String {
    match encoding {
        1 | 2 => {
            let (data, big) = match data {
                [0xFF, 0xFE, rest @ ..] => (rest, false),
                [0xFE, 0xFF, rest @ ..] => (rest, true),
                _ => (data, encoding == 2),
            };
            let units: Vec<u16> = data
                .chunks_exact(2)
                .map(|c| if big { u16::from_be_bytes([c[0], c[1]]) } else { u16::from_le_bytes([c[0], c[1]]) })
                .collect();
            String::from_utf16_lossy(&units)
        }
        3 => String::from_utf8_lossy(data).into_owned(),
        _ => data.iter().map(|&b| char::from(b)).collect(),
    }
}

fn text_values(body: &[u8]) -> Vec<String> {
    let Some((&encoding, text)) = body.split_first() else {
        return Vec::new();
    };
    decode_text(text, encoding)
        .split('\0')
        .map(|v| v.trim_matches(|c: char| c == '\u{FEFF}' || c.is_whitespace()).to_string())
        .filter(|v| !v.is_empty())
        .collect()
}

impl RawTag {
    pub fn new() -> Self {
        Self { major: 3, frames: Vec::new() }
    }

    /// Splits a tag that starts with an ID3v2 header into frames. Anything that could not be written
    /// back completely is an error.
    pub fn parse(data: &[u8]) -> Result<Self, String> {
        if data.len() < 10 || &data[..3] != b"ID3" {
            return Err(unchanged("Broken ID3 tag"));
        }
        let (major, flags) = (data[3], data[5]);
        if !(2..=4).contains(&major) {
            return Err(unchanged(&format!("Unknown ID3v2 version 2.{major}")));
        }
        let end = 10 + syncsafe(&data[6..]);
        if end > data.len() {
            return Err(unchanged("ID3 tag is larger than the file"));
        }
        let global_unsync = flags & 0x80 != 0;
        let payload = if global_unsync && major < 4 {
            remove_unsync(&data[10..end])
        } else {
            data[10..end].to_vec()
        };
        if major == 2 && flags & 0x40 != 0 {
            return Err(unchanged("Compressed ID3v2.2 tag"));
        }

        let mut cursor = 0;
        if major > 2 && flags & 0x40 != 0 && payload.len() >= 4 {
            cursor = if major == 3 { 4 + big_endian(&payload) } else { syncsafe(&payload) };
            if cursor > payload.len() {
                return Err(unchanged("Broken ID3 extended header"));
            }
        }

        let mut frames = Vec::new();
        let (id_length, header_length) = if major == 2 { (3, 6) } else { (4, 10) };
        while cursor < payload.len() {
            if payload[cursor] == 0 {
                if payload[cursor..].iter().any(|&b| b != 0) {
                    return Err(unchanged("Unexpected data inside ID3 padding"));
                }
                break;
            }
            if cursor + header_length > payload.len() || !is_frame_id(&payload[cursor..cursor + id_length]) {
                return Err(unchanged("Broken ID3 frame header"));
            }
            let header = &payload[cursor..cursor + header_length];
            let start = cursor + header_length;
            let mut frame_flags = [0, 0];
            let size = if major == 2 {
                usize::from(header[3]) << 16 | usize::from(header[4]) << 8 | usize::from(header[5])
            } else {
                frame_flags = [header[8], header[9]];
                let plain = big_endian(&header[4..]);
                let safe = syncsafe(&header[4..]);
                // Old iTunes versions stored plain sizes in v2.4 tags; use whichever lands on a frame boundary
                let use_safe = major == 4
                    && header[4..8].iter().all(|&b| b <= 0x7F)
                    && (is_frame_boundary(start + safe, &payload) || !is_frame_boundary(start + plain, &payload));
                if use_safe { safe } else { plain }
            };
            if size > payload.len() - start {
                return Err(unchanged("ID3 frame is larger than the tag"));
            }
            let mut body = payload[start..start + size].to_vec();
            cursor = start + size;

            let id = if major == 2 {
                let old = &header[..3];
                if old == b"PIC" {
                    body = upgrade_pic_body(body);
                }
                upgraded_v22_id(old).ok_or_else(|| {
                    unchanged(&format!("Unknown ID3v2.2 frame {}", String::from_utf8_lossy(old)))
                })?
            } else {
                [header[0], header[1], header[2], header[3]]
            };
            if major == 4 && global_unsync {
                // Recorded per frame, so the rewritten header can drop the global flag
                frame_flags[1] |= 0x02;
            }
            frames.push(RawFrame { id, flags: frame_flags, body });
        }
        Ok(Self { major: if major == 4 { 4 } else { 3 }, frames })
    }

    pub fn to_bytes(&self) -> Result<Vec<u8>, String> {
        let mut body = Vec::new();
        for frame in &self.frames {
            let size = frame.body.len();
            if size >= MAX_TAG_SIZE {
                return Err(unchanged("ID3 frame is too large"));
            }
            body.extend(frame.id);
            body.extend(if self.major == 4 { encode_syncsafe(size) } else { (size as u32).to_be_bytes() });
            body.extend(frame.flags);
            body.extend(&frame.body);
        }
        body.resize(body.len() + PADDING, 0);
        if body.len() >= MAX_TAG_SIZE {
            return Err(unchanged("ID3 tag exceeds the 256 MB format limit"));
        }
        let mut tag = vec![b'I', b'D', b'3', self.major, 0, 0];
        tag.extend(encode_syncsafe(body.len()));
        tag.extend(body);
        Ok(tag)
    }

    /// Frame content without per-frame transformations; `None` when it is compressed or encrypted
    fn decoded(&self, frame: &RawFrame) -> Option<Vec<u8>> {
        let f = frame.flags[1];
        if self.major == 4 {
            if f & 0x0C != 0 {
                return None;
            }
            let extra = usize::from(f & 0x40 != 0) + if f & 0x01 != 0 { 4 } else { 0 };
            let body = frame.body.get(extra..)?;
            Some(if f & 0x02 != 0 { remove_unsync(body) } else { body.to_vec() })
        } else if f & 0xC0 != 0 {
            None
        } else {
            frame.body.get(usize::from(f & 0x20 != 0)..).map(<[u8]>::to_vec)
        }
    }

    /// Values of all frames with this ID: some programs write one frame per artist
    pub fn text_values(&self, id: &[u8; 4]) -> Vec<String> {
        self.frames
            .iter()
            .filter(|f| &f.id == id)
            .filter_map(|f| self.decoded(f))
            .flat_map(|body| text_values(&body))
            .collect()
    }

    pub fn has_repeated(&self, id: &[u8; 4]) -> bool {
        self.frames.iter().filter(|f| &f.id == id).count() > 1
    }

    /// ASCII stays ISO-8859-1; anything else is UTF-8 in v2.4 and UTF-16 with BOM in v2.3
    fn encode(&self, text: &str) -> (u8, Vec<u8>) {
        if text.is_ascii() {
            (0, text.as_bytes().to_vec())
        } else if self.major == 4 {
            (3, text.as_bytes().to_vec())
        } else {
            let mut bytes = vec![0xFF, 0xFE];
            bytes.extend(text.encode_utf16().flat_map(u16::to_le_bytes));
            (1, bytes)
        }
    }

    /// Puts the new frame where the first removed one was
    fn replace(&mut self, remove: impl Fn(&Self, &RawFrame) -> bool, id: &[u8; 4], body: Option<Vec<u8>>) {
        let hits: Vec<bool> = self.frames.iter().map(|f| remove(self, f)).collect();
        let position = hits.iter().position(|&h| h).unwrap_or(self.frames.len());
        let mut hits = hits.into_iter();
        self.frames.retain(|_| !hits.next().unwrap_or(false));
        if let Some(body) = body {
            self.frames.insert(position, RawFrame { id: *id, flags: [0, 0], body });
        }
    }

    /// Replaces the frames `replaced` with one text frame; without values they are only removed
    pub fn set_text(&mut self, id: &[u8; 4], replaced: &[&[u8; 4]], values: &[String]) {
        let body = (!values.is_empty()).then(|| {
            let (encoding, bytes) = self.encode(&values.join("\0"));
            [&[encoding][..], &bytes].concat()
        });
        self.replace(|_, f| replaced.contains(&&f.id), id, body);
    }

    pub fn is_v24(&self) -> bool {
        self.major == 4
    }

    pub fn set_user_text(&mut self, description: &str, aliases: &[&str], value: &str) {
        let body = (!value.is_empty()).then(|| {
            let (encoding, bytes) = self.encode(value);
            // The description is ASCII and has to use the encoding of the value
            let mut body = vec![encoding];
            if encoding == 1 {
                body.extend([0xFF, 0xFE]);
                body.extend(description.encode_utf16().flat_map(u16::to_le_bytes));
                body.extend([0, 0]);
            } else {
                body.extend(description.as_bytes());
                body.push(0);
            }
            body.extend(bytes);
            body
        });
        let matches = |tag: &Self, f: &RawFrame| {
            &f.id == b"TXXX"
                && tag.decoded(f).is_some_and(|b| {
                    let Some((&encoding, rest)) = b.split_first() else { return false };
                    let name = decode_text(split_terminated(rest, encoding).0, encoding);
                    aliases.iter().any(|a| name.trim().eq_ignore_ascii_case(a))
                })
        };
        self.replace(matches, b"TXXX", body);
    }

    /// Language of a comment without a description. Comments with a description belong to other
    /// programs (e.g. iTunSMPB gapless data).
    fn plain_comment_language(&self, frame: &RawFrame) -> Option<[u8; 3]> {
        if &frame.id != b"COMM" {
            return None;
        }
        let body = self.decoded(frame)?;
        let rest = body.get(4..)?;
        let description = decode_text(split_terminated(rest, body[0]).0, body[0]);
        description.trim().is_empty().then_some([body[1], body[2], body[3]])
    }

    pub fn has_plain_comment(&self) -> bool {
        self.frames.iter().any(|f| self.plain_comment_language(f).is_some())
    }

    pub fn set_comment(&mut self, text: &str) {
        let old = self.frames.iter().find_map(|f| self.plain_comment_language(f));
        let body = (!text.is_empty()).then(|| {
            let (encoding, bytes) = self.encode(text);
            let empty_description: &[u8] = if encoding == 1 { &[0xFF, 0xFE, 0, 0] } else { &[0] };
            [&[encoding][..], &old.unwrap_or(*b"eng"), empty_description, &bytes].concat()
        });
        self.replace(|tag, f| old.is_some() && tag.plain_comment_language(f) == old, b"COMM", body);
    }

    /// The lyrics shown in the UI: a frame without a description first, otherwise the first one with
    /// text. Returns its position, language and text.
    fn displayed_lyrics(&self) -> Option<(usize, [u8; 3], String)> {
        let mut fallback = None;
        for (index, frame) in self.frames.iter().enumerate().filter(|(_, f)| &f.id == b"USLT") {
            let Some(body) = self.decoded(frame) else { continue };
            let Some(rest) = body.get(4..) else { continue };
            let (description, text) = split_terminated(rest, body[0]);
            let text = decode_text(text, body[0]);
            let text = text.trim_matches(|c: char| c == '\0' || c == '\u{FEFF}' || c.is_whitespace());
            if text.is_empty() {
                continue;
            }
            let found = (index, [body[1], body[2], body[3]], text.to_string());
            if decode_text(description, body[0]).trim().is_empty() {
                return Some(found);
            }
            fallback = fallback.or(Some(found));
        }
        fallback
    }

    pub fn lyrics(&self) -> String {
        self.displayed_lyrics().map(|(_, _, text)| text).unwrap_or_default()
    }

    /// Replaces the displayed lyrics and keeps those in other languages; empty text removes all
    pub fn set_lyrics(&mut self, text: &str) {
        if text.is_empty() {
            self.frames.retain(|f| &f.id != b"USLT");
            return;
        }
        let displayed = self.displayed_lyrics();
        let language = displayed.as_ref().map_or(*b"eng", |(_, language, _)| *language);
        // Always Unicode: players expect it, and one format per tag version is easier to check
        let body = if self.is_v24() {
            [&[3][..], &language, &[0], text.as_bytes()].concat()
        } else {
            let text: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
            [&[1][..], &language, &[0xFF, 0xFE, 0, 0, 0xFF, 0xFE], &text].concat()
        };
        let frame = RawFrame { id: *b"USLT", flags: [0, 0], body };
        match displayed {
            Some((index, ..)) => self.frames[index] = frame,
            None => self.frames.push(frame),
        }
    }

    fn picture_type(&self, frame: &RawFrame) -> Option<u8> {
        if &frame.id != b"APIC" {
            return None;
        }
        let body = self.decoded(frame)?;
        let mime_end = body.get(1..)?.iter().position(|&b| b == 0)? + 1;
        body.get(mime_end + 1).copied()
    }

    /// Replaces the displayed picture (front cover first, otherwise the first one, as in
    /// `load_track`) and keeps the others. `None` removes all pictures.
    pub fn set_picture(&mut self, picture: Option<RawPicture>) {
        let Some(picture) = picture else {
            self.frames.retain(|f| &f.id != b"APIC");
            return;
        };
        let types: Vec<(usize, u8)> = self
            .frames
            .iter()
            .enumerate()
            .filter_map(|(i, f)| self.picture_type(f).map(|t| (i, t)))
            .collect();
        let displayed = types.iter().find(|(_, t)| *t == 3).or(types.first()).map(|(i, _)| *i);
        let body = [&[0][..], picture.mime.as_bytes(), &[0, 3, 0], picture.data].concat();
        let frame = RawFrame { id: *b"APIC", flags: [0, 0], body };
        match displayed {
            Some(index) => self.frames[index] = frame,
            None => self.frames.push(frame),
        }
    }
}

// MARK: - Location inside a file

#[derive(Clone, Copy, PartialEq)]
pub enum Container {
    Mp3,
    Wav,
    Aiff,
}

impl Container {
    fn read_size(self, b: [u8; 4]) -> u64 {
        u64::from(if self == Self::Wav { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) })
    }

    fn encode_size(self, n: u32) -> [u8; 4] {
        if self == Self::Wav { n.to_le_bytes() } else { n.to_be_bytes() }
    }
}

/// Byte range that a new tag replaces, including the chunk header in WAV and AIFF
struct Location {
    start: u64,
    end: u64,
    chunk_id: Option<[u8; 4]>,
    tag: Option<Vec<u8>>,
}

fn read_range(file: &mut File, start: u64, length: u64) -> io::Result<Vec<u8>> {
    file.seek(SeekFrom::Start(start))?;
    let mut data = Vec::new();
    Read::by_ref(file).take(length).read_to_end(&mut data)?;
    Ok(data)
}

fn locate(file: &mut File, container: Container) -> io::Result<Location> {
    let length = file.metadata()?.len();
    if container == Container::Mp3 {
        let header = read_range(file, 0, 10)?;
        if header.len() < 10 || &header[..3] != b"ID3" {
            return Ok(Location { start: 0, end: 0, chunk_id: None, tag: None });
        }
        let size = 10 + syncsafe(&header[6..]) as u64;
        let footer = if header[3] == 4 && header[5] & 0x10 != 0 { 10 } else { 0 };
        let tag = read_range(file, 0, size)?;
        return Ok(Location { start: 0, end: size + footer, chunk_id: None, tag: Some(tag) });
    }

    let header = read_range(file, 0, 12)?;
    if header.len() < 12 {
        return Err(io::ErrorKind::UnexpectedEof.into());
    }
    let end = (8 + container.read_size([header[4], header[5], header[6], header[7]])).min(length);
    let mut offset = 12;
    while offset + 8 <= end {
        let h = read_range(file, offset, 8)?;
        if h.len() < 8 {
            break;
        }
        let size = container.read_size([h[4], h[5], h[6], h[7]]);
        let next = (offset + 8 + size + size % 2).min(length);
        if h[..4].eq_ignore_ascii_case(b"id3 ") {
            let tag = read_range(file, offset + 8, size)?;
            let id = [h[0], h[1], h[2], h[3]];
            return Ok(Location { start: offset, end: next, chunk_id: Some(id), tag: Some(tag) });
        }
        offset = next;
    }
    Ok(Location { start: end, end, chunk_id: None, tag: None })
}

/// Reads the tag without changing the file; `None` when there is none or it is damaged
pub fn read_tag(path: &Path, container: Container) -> Option<RawTag> {
    let mut file = File::open(path).ok()?;
    RawTag::parse(&locate(&mut file, container).ok()?.tag?).ok()
}

/// Rewrites the tag inside `file` (the temporary copy). `edit` gets the tag and whether it is new.
pub fn update(
    file: &mut File,
    container: Container,
    edit: impl FnOnce(&mut RawTag, bool),
) -> Result<(), String> {
    let io_error = |e: io::Error| format!("Failed to write tags: {e}");
    let location = locate(file, container).map_err(io_error)?;
    let length = file.metadata().map_err(io_error)?.len();
    if location.end > length || (container == Container::Mp3 && location.end == length) {
        return Err(unchanged("ID3 tag claims to be larger than the file"));
    }

    let mut tag = match &location.tag {
        Some(bytes) => RawTag::parse(bytes)?,
        None => RawTag::new(),
    };
    edit(&mut tag, location.tag.is_none());
    let tag = tag.to_bytes()?;

    let tail = read_range(file, location.end, length - location.end).map_err(io_error)?;
    if container == Container::Mp3 && location.tag.is_some() && tail.starts_with(b"ID3") {
        return Err(unchanged("Files with several ID3 tags are not supported"));
    }

    let mut output = Vec::with_capacity(tag.len() + 9);
    if container != Container::Mp3 {
        output.extend(location.chunk_id.unwrap_or(if container == Container::Wav { *b"id3 " } else { *b"ID3 " }));
        output.extend(container.encode_size(tag.len() as u32));
    }
    output.extend(&tag);
    if container != Container::Mp3 && tag.len() % 2 != 0 {
        output.push(0);
    }

    if container != Container::Mp3 {
        let sizes = read_range(file, 4, 4).map_err(io_error)?;
        let old = container.read_size([sizes[0], sizes[1], sizes[2], sizes[3]]);
        let new = (old + output.len() as u64).saturating_sub(location.end - location.start);
        let new = u32::try_from(new).map_err(|_| unchanged("File exceeds the 4 GB limit of the format"))?;
        file.seek(SeekFrom::Start(4)).map_err(io_error)?;
        file.write_all(&container.encode_size(new)).map_err(io_error)?;
    }
    file.seek(SeekFrom::Start(location.start)).map_err(io_error)?;
    file.write_all(&output).map_err(io_error)?;
    file.write_all(&tail).map_err(io_error)?;
    file.set_len(location.start + output.len() as u64 + tail.len() as u64).map_err(io_error)?;
    file.rewind().map_err(io_error)
}
