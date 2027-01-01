# TagCraft

[![Support on Ko-fi](https://img.shields.io/badge/Support%20on-Ko--fi-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white)](https://ko-fi.com/amboorg)

Modern, ultra-fast native macOS & Windows batch audio tag & HD cover art editor — built in pure Swift & SwiftUI on macOS (with **zero third-party dependencies**) and Tauri + Rust on Windows.

Drop 100+ tracks or entire folders, automatically find accurate tags & 1000×1000 cover art in seconds, inspect every change before saving, and write lossless, spec-compliant tags directly to your files.

---

## Download

Prebuilt binaries are available in **[Releases](https://github.com/amboorg/TagCraft/releases/latest)**:

### macOS 14+ (Apple Silicon / Sonoma / Sequoia)

#### Install via Homebrew
```bash
brew install --cask amboorg/tap/tagcraft
xattr -dr com.apple.quarantine /Applications/TagCraft.app
```

#### Manual Download
1. Download `TagCraft-1.6.0-macOS.zip` (Universal `x86_64 arm64`) and extract it.
2. Drag `TagCraft.app` into **Applications**.
3. On first launch (since the build is locally signed without a paid Apple Developer ID): right-click `TagCraft.app` → **Open** (or run `xattr -dr com.apple.quarantine /Applications/TagCraft.app` in Terminal).

### Windows 10 / 11 (x64)

#### Installer
1. Download the `TagCraft_1.6.0_x64-setup.exe` installer from **[Releases](https://github.com/amboorg/TagCraft/releases/latest)**.
2. Run the installer — no administrator privileges required.
3. On first launch, Windows SmartScreen may show a warning (build without a paid EV certificate) — click **More info → Run anyway**.

#### Portable (`.zip`)
1. Download `TagCraft_<version>_x64-portable.zip` from **[Releases](https://github.com/amboorg/TagCraft/releases/latest)** and **extract the whole `TagCraft-portable` folder** to a place where you can write files, such as Documents or a USB drive (not `Program Files`).
2. Run `TagCraft.exe`. If SmartScreen shows a warning, click **More info → Run anyway**.
3. Settings, tokens and cache are stored in the `data` folder next to `TagCraft.exe` while `portable.txt` is there. Tokens are saved as plain text, so do not share that folder.
4. To update, replace `TagCraft.exe` and keep the `data` folder.

The portable version needs the Microsoft Edge WebView2 Runtime. Windows 11 already has it; if it is missing on Windows 10, TagCraft shows a download link.

---

## Features

- **Support for all major formats** (native pure-Swift codecs with zero external dependencies on macOS):
  - `MP3` (ID3v2.3 / ID3v2.4 + ID3v1 reading, APIC cover art, preserves unknown frames)
  - `FLAC` (Vorbis Comments + `PICTURE` block, byte-exact audio preservation)
  - `M4A / MP4 / ALAC` (`moov/udta/meta/ilst` + `covr` + `stco`/`co64` offset recalculation)
  - `WAV` (`id3 ` + `LIST/INFO`) and `AIFF` (`ID3 `)
  - `OGG Vorbis` and `Opus` (`VorbisComment`/`OpusTags` + `METADATA_BLOCK_PICTURE` + CRC-32)
- **Fast parallel auto-lookup for 100+ tracks (`v1.1.0–v1.4.1`)**:
  - **Release-First Album Lookup & Multi-Disc Box Sets (`v1.2.0`)**: matches album folders directly against complete releases before per-track fallback, groups multi-disc box sets (`Disc 1/2`, `CD1`, `Vol. 75`), tracks `Anniversary` / `Deluxe` / `Digital Deluxe` / `Remastered` / `Expanded` editions separately, and keeps unified album artwork while leaving alternatives 1 click away.
  - **Scalable Local Release Cache (`v1.4.1`)**: **20,000 entries / 500 MB** (14-day TTL) with a **256-way sharded directory** (`00`..`ff`), compact `_index.v1`, and `O(log N)` LRU pruning (~8–10 ms on 20k entries) — built for ~100,000-track libraries on both macOS and Windows.
  - Sources: **iTunes / Apple Music** (including international & Cyrillic catalogs), **Deezer** (BPM, durations, electronic music), **Discogs** (with rate limiting, `label` & `catalogNumber` tags), **MusicBrainz + Cover Art Archive**, and optional **AcoustID / Chromaprint** (`fpcalc`) audio fingerprinting. Discogs & AcoustID tokens are stored in **macOS Keychain**.
  - Smart 3-stage filename/folder sanitizing (`[320kbps]`, `(Official Video)`, site URLs, untagged files, and inline underscores/ampersands like `005. R_I - The Wave.flac`).
  - Duration-aware scoring with filtering for compilations, karaoke, and covers.
  - HD cover art caching (1000×1000) across entire albums.
- **Full control & byte-exact writes (`v1.1.2`)**:
  - Writes **only edited tag fields** with atomic replacement and preserves unknown frames, multi-value tag order, and `VORBIS_COMMENT` blocks byte-for-byte on artwork-only FLAC saves.
  - Highlights every modified field before clicking **Save** (`⌘S` / `Ctrl+S`), with live filter pills (`All`, `Modified`, `No Cover`) and search.
  - Switch between matched candidates in 1 click.
  - Built-in **HD cover art gallery** + drag & drop for custom images.
  - Built-in **Update Checker** via GitHub Releases with SemVer comparison and `brew upgrade` hint.
- **Batch power-user tools (`v1.4.0`) & Audition Bar**:
  - **Tags from Filename / Path (`⌘⇧P` / `Ctrl+Shift+P`):** placeholders (`%track%`, `%disc%`, `%artist%`, `%albumartist%`, `%album%`, `%title%`, `%year%`, `%genre%`, `%ignore%`), presets, live preview, overwrite toggle, and staged diff.
  - **Batch Find & Replace + Transform (`⌘⇧F` / `Ctrl+Shift+F`):** field-scoped or all-text search & replace, case sensitivity, whole word, safe regex validation (`$1`), and quick transforms (`Title Case`, `Sentence case`, `UPPERCASE`, `lowercase`, `Trim & collapse spaces`, `Swap Artist ↔ Title`).
  - **Organize / Move to Folders (`⌘⇧M` / `Ctrl+Shift+M`):** Move or Copy into folder templates with cross-platform path sanitization, path traversal protection, collision preview (`suffix (2)` / `skip`), optional empty source folder removal, and live path updates.
  - **Export Tracklist (`⌘⇧E` / `Ctrl+Shift+E`):** export selected or all tracks to `CSV` (RFC 4180), `M3U8` (`#EXTINF`), or `TXT` with live preview and clipboard copy.
  - **Clean junk & auto-number (`1…N`)**, plus **Rename files from tags** with preview.
  - **Waveform Audition Bar** (`Space` to play/pause) with cached interactive scrubbing, hover time indicator, `total`/`-remaining` toggle, and volume/mute persistence.
- **Lyrics & import (`v1.5.0`)**:
  - **Lyrics (`⌘⇧L` / `Ctrl+Shift+L`):** synced (LRC) and plain lyrics, saved into tags (`USLT`, `LYRICS`, `©lyr`) or as `.lrc` files next to the tracks.
  - **Sources:** your own LRCLIB-compatible server, [LRCLIB](https://lrclib.net), [Karalyr](https://www.karalyr.com) (off by default) and Lyrics.ovh (plain text only). A search sends the artist, title, album and duration of a track to the selected services.
  - **Import from URL (`⌘⇧U` / `Ctrl+Shift+U`):** tags, track list and cover art of a Bandcamp album or track, applied to the unsaved changes.
- **Rename folders from tags (`v1.6.0`)**: a tab in Organize (`⌘⇧M` / `Ctrl+Shift+M`) and **Tools → Rename Folder from Tags…** rename album folders where they are, so covers, cue sheets, logs and `.lrc` files stay inside. Preview first; an existing folder is never merged.
- **Personalization & Localization**:
  - **Light & Dark Mode** plus a **custom accent color picker** (`v1.1.1`) with 7 presets (`Blue`, `Indigo`, `Purple`, `Pink`, `Orange`, `Green`, `Teal`).
  - **14 interface languages:** English, Русский, Українська, Беларуская, Deutsch, Français, Español, Italiano, Português (BR), Polski, 日本語, 한국어, 简体中文, ไทย.

---

## Build from Source

Requires macOS 14+ and Xcode 16+.

```bash
git clone https://github.com/amboorg/TagCraft.git
cd TagCraft

# (Optional) Regenerate .xcodeproj from project.yml:
# xcodegen generate

xcodebuild -project TagCraft.xcodeproj -scheme TagCraft -configuration Release build
```

Or simply open `TagCraft.xcodeproj` in Xcode and press `⌘R`.

---

## amboorg Audio Toolkit

- [**Seek**](https://github.com/amboorg/seek-macos): *Native Soulseek P2P client for macOS (Windows coming soon)*

## License

[GNU General Public License v3.0 (GPL-3.0-only)](LICENSE)
