#!/usr/bin/env bash
# Resolve the exact engine used by the project's verification baseline.
# Stdout is reserved for one executable path; diagnostics go to stderr.
set -euo pipefail

readonly expected_version=4.3.stable.official.77dcf97d8
readonly asset=Godot_v4.3-stable_linux.x86_64
readonly archive="$asset.zip"
readonly url="https://github.com/godotengine/godot-builds/releases/download/4.3-stable/$archive"
# Official 4.3-stable SHA512-SUMS.txt; also used to verify the PR #87 review engine.
readonly expected_sha512=fd52bb4ba8acc30ca5accd1c566d470ad7282f891ccc0995dfafabcf92bcf76280ce182bf9d80ebd885f3ed2165d01e1fc3f2928436b15498dfbd98656c2a45a

usage() {
    printf '%s\n' \
        'Usage: bash tools/godot/resolve_godot43.sh [--check]' \
        '  --check       Find an existing verified version; never download.' \
        '  GODOT_BIN     Optional explicit executable path or command name.' \
        '  GODOT_CACHE_DIR  Optional engine cache directory outside the repository.' \
        'Automatic download: Linux x86_64 only, official 4.3 stable ZIP.'
}

fail() {
    printf 'Godot 4.3: %s\n' "$*" >&2
    exit 1
}

check_only=false
case "${1:-}" in
    "") ;;
    --check) check_only=true ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# -le 1 ]] || { usage >&2; exit 2; }

# An explicit override is authoritative. A typo or wrong version must not
# silently select another executable.
absolute_executable() {
    local candidate="$1" resolved directory
    if [[ "$candidate" == */* ]]; then
        resolved="$candidate"
    else
        resolved="$(command -v "$candidate" 2>/dev/null)" || return 1
    fi
    [[ -f "$resolved" && -x "$resolved" ]] || return 1
    directory="$(cd -- "$(dirname -- "$resolved")" && pwd -P)" || return 1
    printf '%s/%s\n' "$directory" "$(basename -- "$resolved")"
}

resolve_version() {
    local path version
    path="$(absolute_executable "$1")" || return 1
    if command -v timeout >/dev/null 2>&1; then
        version="$(timeout 15 "$path" --version 2>/dev/null)" || return 1
    else
        version="$("$path" --version 2>/dev/null)" || return 1
    fi
    if [[ "$version" != "$expected_version" ]]; then
        printf 'Godot 4.3: skipping %s (version: %s)\n' "$path" "$version" >&2
        return 1
    fi
    printf '%s\n' "$path"
}

if [[ -n "${GODOT_BIN:-}" ]]; then
    resolve_version "$GODOT_BIN" || fail 'GODOT_BIN is not the required executable. Correct or unset it.'
    exit 0
fi

cache_dir="${GODOT_CACHE_DIR:-${XDG_CACHE_HOME:-${HOME:?HOME or GODOT_CACHE_DIR is required}/.cache}/guild-of-merchants/godot/4.3-stable}"
cache_bin="$cache_dir/$asset"
candidates=("$cache_bin")
# ENV-0 used this location. Retain compatibility with earlier installations.
if [[ -n "${HOME:-}" ]]; then
    candidates+=("$HOME/.local/share/godot/4.3-stable/$asset")
fi
candidates+=("/opt/godot/4.3/$asset" "/opt/godot/4.3-stable/$asset" "$asset" godot4.3 godot43 godot godot4)
for candidate in "${candidates[@]}"; do
    if path="$(resolve_version "$candidate")"; then
        printf '%s\n' "$path"
        exit 0
    fi
done

if [[ "$check_only" == true ]]; then
    fail "no executable matching $expected_version was found (--check: no download)."
fi
[[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] ||
    fail 'automatic download supports Linux x86_64; set GODOT_BIN to a local official 4.3 executable.'
for dependency in curl unzip sha512sum mktemp; do
    command -v "$dependency" >/dev/null 2>&1 || fail "missing command: $dependency"
done

# Keep the engine outside the source tree, and do not change the system PATH.
# Stage the download in the same filesystem; only publish a verified executable.
mkdir -p -- "$cache_dir" || fail 'cannot create the engine cache.'
tmp_dir="$(mktemp -d "$cache_dir/.godot43.XXXXXXXX")" || fail 'cannot create a temporary cache directory.'
cleanup_download() {
    rm -f -- "$tmp_dir/$archive" "$tmp_dir/$asset"
    rmdir -- "$tmp_dir" 2>/dev/null || true
}
trap cleanup_download EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Godot 4.3: downloading official %s\n' "$archive" >&2
curl --fail --location --silent --show-error --retry 2 \
    --connect-timeout 15 --max-time 180 --proto '=https' --proto-redir '=https' \
    --output "$tmp_dir/$archive" "$url" ||
    fail 'official download failed; retain the reason and report 4.3 as unverified if unavailable.'
(
    cd -- "$tmp_dir"
    printf '%s  %s\n' "$expected_sha512" "$archive" | sha512sum --check --status
) || fail 'official ZIP SHA-512 mismatch; refusing to extract.'
printf 'Godot 4.3: official ZIP SHA-512 verified.\n' >&2
unzip -p "$tmp_dir/$archive" "$asset" > "$tmp_dir/$asset" || fail 'ZIP extraction failed.'
chmod u+x -- "$tmp_dir/$asset"
resolve_version "$tmp_dir/$asset" >/dev/null || fail 'downloaded executable did not report the pinned version.'
mv -fT -- "$tmp_dir/$asset" "$cache_bin" || fail 'cannot publish the verified executable.'
printf 'Godot 4.3: ready in the engine cache.\n' >&2
resolve_version "$cache_bin" || fail 'cached executable is not usable.'
