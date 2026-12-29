# Starts the portable zip on real Windows and checks where it stores data.
# Usage: scripts/test-portable.ps1 -Zip path\to\TagCraft_1.2.0_x64-portable.zip
param([Parameter(Mandatory)][string]$Zip)
$ErrorActionPreference = 'Stop'

function Get-SystemFiles {
  foreach ($base in $env:APPDATA, $env:LOCALAPPDATA) {
    $dir = Join-Path $base 'com.amboorg.tagcraft'
    if (Test-Path $dir) {
      $dir
      Get-ChildItem $dir -Recurse -Force | ForEach-Object { "$($_.FullName) $($_.LastWriteTimeUtc.Ticks)" }
    }
  }
}

function Wait-For([string]$What, $Process, [scriptblock]$Condition) {
  $deadline = (Get-Date).AddSeconds(60)
  while ((Get-Date) -lt $deadline) {
    $Process.Refresh()
    if ($Process.HasExited) { throw "TagCraft exited with code $($Process.ExitCode) while waiting for: $What" }
    if (& $Condition) { Write-Host "OK: $What"; return }
    Start-Sleep -Milliseconds 500
  }
  throw "Timed out waiting for: $What"
}

# Spaces and Cyrillic in the path, as in a real user folder
$temp = Join-Path ([IO.Path]::GetTempPath()) "TagCraft $([char]0x0422)$([char]0x0435)$([char]0x0441)$([char]0x0442) $([guid]::NewGuid())"
Expand-Archive -Path $Zip -DestinationPath $temp
$app = Join-Path $temp 'TagCraft-portable'
$exe = Join-Path $app 'TagCraft.exe'
$data = Join-Path $app 'data'

$files = (Get-ChildItem $app -Force | Sort-Object Name).Name -join ', '
if ($files -ne 'LICENSE, portable.txt, TagCraft.exe') { throw "Unexpected zip contents: $files" }
Write-Host "OK: zip contents"

# 1. No write access: a clear message instead of a silent exit
icacls $app /deny '*S-1-1-0:(OI)(CI)(WD,AD)' | Out-Null
if ($LASTEXITCODE) { throw 'icacls failed' }
$p = Start-Process $exe -PassThru
try {
  Wait-For 'message about a read-only folder' $p { $p.MainWindowTitle -eq 'TagCraft Portable' }
} finally {
  if (-not $p.HasExited) { $p.Kill($true); $p.WaitForExit() }
  icacls $app /remove:d '*S-1-1-0' | Out-Null
}

# 2. Normal start: window opens, everything is stored in data
$before = @(Get-SystemFiles) -join "`n"
$p = Start-Process $exe -PassThru
try {
  Wait-For 'main window' $p { $p.MainWindowTitle -eq 'TagCraft' }
  Wait-For 'WebView2 data in the portable folder' $p { Test-Path (Join-Path $data 'webview2/EBWebView/Local State') }
  Start-Sleep -Seconds 5
  $p.Refresh()
  if ($p.HasExited) { throw "TagCraft exited with code $($p.ExitCode) after start" }
} finally {
  if (-not $p.HasExited) { $p.Kill($true); $p.WaitForExit() }
}
if ((@(Get-SystemFiles) -join "`n") -ne $before) { throw 'Portable mode wrote to %APPDATA% or %LOCALAPPDATA%' }
Write-Host 'OK: nothing written to %APPDATA% or %LOCALAPPDATA%'
