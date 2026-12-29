# TagCraft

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
1. Download `TagCraft-1.2.0-macOS.zip` (Universal `x86_64 arm64`) and extract it.
2. Drag `TagCraft.app` into **Applications**.
3. On first launch (since the build is locally signed without a paid Apple Developer ID): right-click `TagCraft.app` → **Open** (or run `xattr -dr com.apple.quarantine /Applications/TagCraft.app` in Terminal).

### Windows 10 / 11 (x64)

#### Installer
1. Download the `TagCraft_1.2.0_x64-setup.exe` installer from **[Releases](https://github.com/amboorg/TagCraft/releases/latest)**.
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
- **Fast parallel auto-lookup for 100+ tracks (`v1.1.0`)**:
  - **Release-First Album Lookup & Consensus**: matches album folders directly against complete releases before per-track fallback, preserves exact live volume/disc numbers (`Vol. 75`, `Disc 2`, `CD1`), tracks `Anniversary` / `Deluxe` / `Digital Deluxe` / `Remastered` / `Expanded` editions separately, and keeps unified album artwork while leaving alternatives 1 click away.
  - Sources: **iTunes / Apple Music** (including international & Cyrillic catalogs), **Deezer** (BPM, durations, electronic music), **Discogs** (with rate limiting, `label` & `catalogNumber` tags), **MusicBrainz + Cover Art Archive**, and optional **AcoustID / Chromaprint** (`fpcalc`) audio fingerprinting.
  - Smart 3-stage filename/folder sanitizing (`[320kbps]`, `(Official Video)`, site URLs, untagged files, and inline underscores/ampersands like `005. R_I - The Wave.flac`).
  - Duration-aware scoring with filtering for compilations, karaoke, and covers.
  - HD cover art caching (1000×1000) across entire albums.
- **Full control before writing**:
  - Highlights every modified field before clicking **Save** (`⌘S` / `Ctrl+S`).
  - Switch between matched candidates in 1 click.
  - Built-in **HD cover art gallery** + drag & drop for custom images.
  - Built-in **Update Checker** via GitHub Releases with SemVer comparison and `brew upgrade` hint.
- **Batch tools & Audition Bar**:
  - Batch editing for selected tracks (`⌘` / `⇧` / `⌘A`).
  - **Tags from filename** using templates.
  - **Rename files from tags** with preview.
  - Clean junk from tags and auto-number tracks (`1…N`).
  - Redesigned full-width **Audition Bar** with interactive cached **waveform scrubbing**, hover time indicator, `total`/`-remaining` toggle, volume/mute persistence, and refreshed **Light & Dark Mode** (`Space` to play/pause).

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

## License

[GNU General Public License v3.0 (GPL-3.0-only)](LICENSE)
