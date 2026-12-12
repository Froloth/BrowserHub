#!/usr/bin/env bash
# Builds release froloth-browser and browserctl (which hosts the daemon) and packs them, with README.md and the frozen
# schema-v1.json, into a versioned tarball plus a SHA-256 manifest.
#
# Build products and staging stay in eyebuild-managed directories; nothing is written inside the repository.
#
# Usage: scripts/package-release.sh [--version X.Y.Z] [--output DIR] [--keep-build]
#   --version     Release version. Defaults to BuildIdentity.version in Sources/ABSystem/BuildIdentity.swift.
#   --output      Directory for the tarball and manifest. Defaults to `eyebuild dir release-dist`.
#   --keep-build  Keep the release-pkg build directory instead of removing it afterwards.
set -euo pipefail

readonly BUILD_PURPOSE="release-pkg"
readonly DIST_PURPOSE="release-dist"
readonly STAGING_PURPOSE="release-staging"

# The engine folder holds the sources, README and schema; the BrowserHub root package builds them (BH-7.3).
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package_root="$(cd "$repo_root/.." && pwd)"
version=""
output=""
keep_build=0

fail() {
    echo "package-release: $*" >&2
    exit 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) [[ $# -ge 2 ]] || fail "--version needs a value"; version="$2"; shift 2 ;;
        --output) [[ $# -ge 2 ]] || fail "--output needs a value"; output="$2"; shift 2 ;;
        --keep-build) keep_build=1; shift ;;
        -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) fail "unknown argument: $1" ;;
    esac
done

command -v eyebuild >/dev/null || fail "eyebuild is not on PATH"

if [[ -z "$version" ]]; then
    version="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$repo_root/Sources/ABSystem/BuildIdentity.swift")"
fi
[[ "$version" =~ ^[0-9A-Za-z.+-]+$ ]] || fail "invalid version: '$version'"

platform="$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m)"
name="froloth-browser-${version}-${platform}"
schema="$repo_root/Tests/Fixtures/schema-v1.json"
[[ -f "$schema" ]] || fail "missing $schema"

# eyebuild refuses to run when its build volume is missing, so nothing falls back to the internal disk.
TMPDIR="$(cd "$repo_root" && eyebuild dir "$STAGING_PURPOSE")"
export TMPDIR
staging="$(mktemp -d "$TMPDIR/ab-release.XXXXXX")"

cleanup() {
    rm -rf "$staging"
    (cd "$repo_root" && eyebuild rm "$STAGING_PURPOSE" >/dev/null 2>&1) || true
    if [[ $keep_build -eq 0 ]]; then
        (cd "$repo_root" && eyebuild rm "$BUILD_PURPOSE" >/dev/null 2>&1) || true
    fi
}
trap cleanup EXIT

cd "$package_root"
eyebuild swift "$BUILD_PURPOSE" -- build -c release --product froloth-browser
eyebuild swift "$BUILD_PURPOSE" -- build -c release --product browserctl
bin_dir="$(eyebuild swift "$BUILD_PURPOSE" -- build -c release --show-bin-path | tail -1)"
for binary in froloth-browser browserctl; do
    [[ -x "$bin_dir/$binary" ]] || fail "missing release binary $bin_dir/$binary"
done
[[ ! -e "$package_root/.build" && ! -e "$repo_root/.build" ]] || fail "a .build directory appeared inside the repository"

# The packed binary must print exactly the frozen schema.
"$bin_dir/froloth-browser" schema | cmp -s - "$schema" \
    || fail "froloth-browser schema differs from Tests/Fixtures/schema-v1.json"

package="$staging/$name"
mkdir -p "$package"
install -m 0755 "$bin_dir/froloth-browser" "$bin_dir/browserctl" "$package/"
install -m 0644 "$repo_root/README.md" "$schema" "$package/"

if [[ -z "$output" ]]; then
    output="$(eyebuild dir "$DIST_PURPOSE")"
fi
mkdir -p "$output"
output="$(cd "$output" && pwd)"
tarball="$output/$name.tar.gz"
manifest="$output/$name.sha256"

# COPYFILE_DISABLE keeps macOS resource-fork entries out of the archive.
COPYFILE_DISABLE=1 tar -czf "$tarball" -C "$staging" "$name"

if command -v sha256sum >/dev/null; then
    sha256=(sha256sum)
else
    sha256=(shasum -a 256)
fi
# One manifest for the archive and every file in it; check with `shasum -a 256 -c` next to the
# archive after extracting it there.
{
    (cd "$staging" && "${sha256[@]}" "$name/froloth-browser" "$name/browserctl" "$name/README.md" \
        "$name/schema-v1.json")
    (cd "$output" && "${sha256[@]}" "$name.tar.gz")
} > "$manifest"

echo "package-release: wrote $tarball"
echo "package-release: wrote $manifest"
