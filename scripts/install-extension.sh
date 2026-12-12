#!/bin/zsh
# Sets up the BrowserHub Chrome extension (migration plan BH-4): installs browserctl in a stable folder, copies
# chrome-extension/ next to it and registers the native messaging host dev.browserhub.host for one Chrome data folder.
# It does not install the extension in Chrome and changes no Chrome setting; the user loads the copied folder once in
# chrome://extensions. A file it replaces is kept as <name>.bak-<time> when it differs, and replaced by rename, so a
# running browserctl keeps its file.
#
# Usage: scripts/install-extension.sh [--browserctl PATH] [--bin-dir DIR] [--chrome-dir DIR] [--extension-dir DIR]
#                                     [--uninstall] [--dry-run]
#   --browserctl     the browserctl to install. Default: a release build of this checkout (with eyebuild when it is
#                    installed, so nothing is built inside the repository).
#   --bin-dir        where browserctl is installed. Chrome starts it from there as the host, and your MCP server must
#                    run the same file (`browserctl mcp`): the host serves only that executable.
#                    Default: ~/Library/Application Support/BrowserHub/bin.
#   --chrome-dir     the Chrome data folder. Default: ~/Library/Application Support/Google/Chrome. Chrome reads host
#                    manifests from <chrome-dir>/NativeMessagingHosts, also for a --user-data-dir profile folder.
#   --extension-dir  where the extension files go. Default: ~/Library/Application Support/BrowserHub/chrome-extension.
set -eu
root=${0:A:h:h}
host=dev.browserhub.host
origin=chrome-extension://mkdhchfcbldgnifojkannikdicnnakmd/
browserctl= chrome_dir="$HOME/Library/Application Support/Google/Chrome"
bin_dir="$HOME/Library/Application Support/BrowserHub/bin"
extension_dir="$HOME/Library/Application Support/BrowserHub/chrome-extension"
uninstall=0 dry=0 stamp=$(date +%Y%m%d%H%M%S)
while (( $# )); do
  case $1 in
    --browserctl) browserctl=${2:A}; shift 2 ;;
    --bin-dir) bin_dir=${2:A}; shift 2 ;;
    --chrome-dir) chrome_dir=${2:A}; shift 2 ;;
    --extension-dir) extension_dir=${2:A}; shift 2 ;;
    --uninstall) uninstall=1; shift ;;
    --dry-run) dry=1; shift ;;
    *) print -u2 "Unknown option $1"; sed -n '2,17p' $0 >&2; exit 64 ;;
  esac
done
manifest="$chrome_dir/NativeMessagingHosts/$host.json"
installed=$bin_dir/browserctl
# In BrowserHub.app the script lives beside chrome-extension/ in Resources.
# Chrome, MCP and the daemon must use the exact same executable. Never write inside the signed bundle.
bundled=0
if [[ ${0:t} == install-extension.command ]]; then
  root=${0:A:h}
  installed=$root:h/MacOS/browserctl
  [[ -x $installed && -f $root/chrome-extension/manifest.json ]] || { print -u2 "Incomplete BrowserHub.app"; exit 1; }
  browserctl=$installed
  bundled=1
fi

# Puts file $1 at $2 by rename; a different file already at $2 is kept as a backup first.
place() {
  if [[ -e $2 ]] && ! cmp -s "$1" "$2"; then
    cp -p "$2" "$2.bak-$stamp"
    print "Kept the previous ${2:t} as $2.bak-$stamp"
  fi
  cp -p "$1" "$2.new-$stamp"
  mv -f "$2.new-$stamp" "$2"
}

if (( uninstall )); then
  # Only the files this script installs. Backups and anything else in those folders stay; a folder goes only when
  # it is empty afterwards (rmdir, never a recursive delete).
  files=("$manifest" "$extension_dir/manifest.json" "$extension_dir/background.js")
  if (( ! bundled )); then files+=("$installed"); fi
  if (( dry )); then print -l "Would remove:" $files; exit 0; fi
  rm -f -- $files
  if (( ! bundled )); then rmdir -- "$bin_dir" 2>/dev/null || true; fi
  rmdir -- "$extension_dir" 2>/dev/null || true
  print "Removed the BrowserHub native messaging host registration and extension files. Remove BrowserHub in chrome://extensions too."
  exit 0
fi

[[ -d $chrome_dir ]] || { print -u2 "No Chrome data folder at $chrome_dir. Open Chrome once, or pass --chrome-dir."; exit 1; }
# The manifest is JSON written by hand: refuse paths that would need escaping (quotes, backslashes, control characters).
[[ $installed != *[[:cntrl:]\"\\]* ]] || { print -u2 "The install path must not contain quotes, backslashes or control characters."; exit 1; }
if (( dry )); then
  if (( ! bundled )); then print "Would install ${browserctl:-a release build of $root} as $installed"; fi
  print "Would copy $root/chrome-extension to $extension_dir"
  print "Would write $manifest (path $installed, allowed origin $origin)"
  exit 0
fi
if [[ -z $browserctl ]]; then
  if command -v eyebuild >/dev/null; then
    (cd "$root" && eyebuild swift install-extension -- build -c release --product browserctl >/dev/null) \
      || { print -u2 "browserctl did not build."; exit 1; }
    browserctl=$(cd "$root" && eyebuild swift install-extension -- build -c release --show-bin-path | tail -1)/browserctl
  else
    swift build -c release --package-path "$root" --product browserctl >/dev/null || { print -u2 "browserctl did not build."; exit 1; }
    browserctl=$root/.build/release/browserctl
  fi
fi
[[ -x $browserctl ]] || { print -u2 "$browserctl is not an executable."; exit 1; }

mkdir -p "$extension_dir" "${manifest:h}"
if (( ! bundled )); then
  mkdir -p "$bin_dir"
  place "$browserctl" "$installed"
fi
place "$root/chrome-extension/manifest.json" "$extension_dir/manifest.json"
place "$root/chrome-extension/background.js" "$extension_dir/background.js"
written=$(mktemp)
cat > "$written" <<EOF
{
  "name": "$host",
  "description": "BrowserHub native messaging host",
  "path": "$installed",
  "type": "stdio",
  "allowed_origins": ["$origin"]
}
EOF
place "$written" "$manifest"
rm -f "$written"
print "Using $installed, copied the BrowserHub extension to $extension_dir and registered $host."
print "Once, in the Chrome profile you want BrowserHub to use:"
print "  1. Open chrome://extensions and turn on Developer mode (top right)."
print "  2. Click Load unpacked and choose $extension_dir"
print "  3. Check that BrowserHub has the ID ${origin:19:32}."
print "The MCP server must run the same browserctl: claude mcp add browserhub -- \"$installed\" mcp"
print "When BrowserHub first works in a tab, Chrome shows a bar that BrowserHub is debugging the browser. Cancel there stops BrowserHub in that tab."
