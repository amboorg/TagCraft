#!/usr/bin/env bash
# Prints the GitHub Release notes for a tag: scripts/release-notes.sh v1.2.0
# Uses release-notes/<tag>.md when it exists, otherwise lists the feat/fix/perf
# commits since the previous tag. Needs full git history and tags.
set -euo pipefail

tag="${1:?usage: release-notes.sh <tag>}"
cd "$(dirname "$0")/.."
repo_url="https://github.com/${GITHUB_REPOSITORY:-amboorg/TagCraft}"
version="${tag#v}"
previous="$(git describe --tags --abbrev=0 --match 'v*' "${tag}^" 2>/dev/null || true)"

if [[ -s "release-notes/${tag}.md" ]]; then
  cat "release-notes/${tag}.md"
else
  # "feat(ui): add X" -> "- **ui**: add X"
  list() {
    git log --no-merges --reverse --format='%s' "${previous:+${previous}..}${tag}" |
      sed -nE "s/^($1)\(([^)]*)\)!?: (.*)/- **\2**: \3/p; s/^($1)!?: (.*)/- \2/p"
  }
  features="$(list feat)"
  fixes="$(list 'fix|perf')"

  echo "## What's New in ${tag}"
  if [[ -n "$features" ]]; then printf '\n### New\n\n%s\n' "$features"; fi
  if [[ -n "$fixes" ]]; then printf '\n### Fixed\n\n%s\n' "$fixes"; fi
  if [[ -z "$features$fixes" ]]; then printf '\nMaintenance release.\n'; fi
fi

cat <<EOF

## Installation

**macOS 14+**: \`brew install --cask amboorg/tap/tagcraft\`, or download \`TagCraft-${version}-macOS.zip\`, move the app to **Applications** and run \`xattr -dr com.apple.quarantine /Applications/TagCraft.app\` before the first launch.

**Windows 10 / 11 (x64), installer**: download and run \`TagCraft_${version}_x64-setup.exe\`. If SmartScreen shows a warning, click **More info → Run anyway**.

**Windows 10 / 11 (x64), portable**: download \`TagCraft_${version}_x64-portable.zip\`, extract the whole folder and run \`TagCraft.exe\`. Do not share the \`data\` folder: tokens are stored there as plain text.
EOF
if [[ -n "$previous" ]]; then
  printf '\n**Full changelog**: %s/compare/%s...%s\n' "$repo_url" "$previous" "$tag"
fi
