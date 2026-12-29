# Packs the built Windows app as TagCraft_<version>_x64-portable.zip.
# Usage: scripts/package-portable.ps1 -Version 1.2.0   (prints the zip path)
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = 'Stop'

$root = Split-Path $PSScriptRoot -Parent
$exe = Join-Path $root 'windows/src-tauri/target/release/tagcraft.exe'
if (-not (Test-Path $exe)) { throw "Release executable not found: $exe" }

$stage = Join-Path $root 'windows/dist-portable'
$folder = Join-Path $stage 'TagCraft-portable'
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Path $folder -Force | Out-Null

# The exe is self-contained: WebView2Loader and the VC runtime are linked statically.
# tagcraft_lib.dll in target/release is a build by-product and must not be shipped.
Copy-Item $exe (Join-Path $folder 'TagCraft.exe')
Copy-Item (Join-Path $root 'LICENSE') $folder

@'
TagCraft Portable Mode
======================
Keep this file next to TagCraft.exe. While it is here, settings, tokens and
cache are stored in the "data" folder next to TagCraft.exe.

- Extract the whole folder before starting TagCraft.exe.
- Keep the folder where you can write files (not Program Files).
- To update, replace TagCraft.exe and keep the "data" folder.
- Discogs / AcoustID tokens are stored in "data" as plain text. Do not share it.
'@ | Set-Content -Path (Join-Path $folder 'portable.txt') -Encoding utf8

$zip = Join-Path $stage "TagCraft_${Version}_x64-portable.zip"
Compress-Archive -Path $folder -DestinationPath $zip
$zip
