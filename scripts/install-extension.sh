#!/bin/zsh
# Sets up the BrowserHub Chrome extension (migration plan BH-4): copies chrome-extension/ to a stable folder and
# registers the native messaging host dev.browserhub.host for one Chrome data folder. It does not install the extension
# in Chrome and changes no Chrome setting; the user loads the copied folder once in chrome://extensions.
#
# Usage: scripts/install-extension.sh [--browserctl PATH] [--chrome-dir DIR] [--extension-dir DIR] [--uninstall] [--dry-run]
#   --browserctl     the browserctl that Chrome starts as the host. It must be the same file your MCP server runs
#                    (`browserctl mcp`): the host serves only that executable. Default: builds .build/release/browserctl.
#   --chrome-dir     the Chrome data folder. Default: ~/Library/Application Support/Google/Chrome. Chrome reads host
#                    manifests from <chrome-dir>/NativeMessagingHosts, also for a --user-data-dir profile folder.
#   --extension-dir  where the extension files go. Default: ~/Library/Application Support/BrowserHub/chrome-extension.
set -eu
root=${0:A:h:h}
host=dev.browserhub.host
origin=chrome-extension://mkdhchfcbldgnifojkannikdicnnakmd/
browserctl= chrome_dir="$HOME/Library/Application Support/Google/Chrome"
extension_dir="$HOME/Library/Application Support/BrowserHub/chrome-extension"
uninstall=0 dry=0
while (( $# )); do
  case $1 in
    --browserctl) browserctl=${2:A}; shift 2 ;;
    --chrome-dir) chrome_dir=${2:A}; shift 2 ;;
    --extension-dir) extension_dir=${2:A}; shift 2 ;;
    --uninstall) uninstall=1; shift ;;
    --dry-run) dry=1; shift ;;
    *) print -u2 "Unknown option $1"; sed -n '2,12p' $0 >&2; exit 64 ;;
  esac
done
manifest="$chrome_dir/NativeMessagingHosts/$host.json"

if (( uninstall )); then
  if (( dry )); then print "Would remove $manifest and $extension_dir."; exit 0; fi
  rm -f "$manifest"; rm -rf "$extension_dir"
  print "Removed the BrowserHub native messaging host and extension files. Remove BrowserHub in chrome://extensions too."
  exit 0
fi

[[ -d $chrome_dir ]] || { print -u2 "No Chrome data folder at $chrome_dir. Open Chrome once, or pass --chrome-dir."; exit 1; }
if [[ -z $browserctl ]]; then
  if (( dry )); then browserctl=$root/.build/release/browserctl
  else
    swift build -c release --package-path "$root" --product browserctl >/dev/null || { print -u2 "browserctl did not build."; exit 1; }
    browserctl=$root/.build/release/browserctl
  fi
fi
(( dry )) || [[ -x $browserctl ]] || { print -u2 "$browserctl is not an executable."; exit 1; }
# The manifest is JSON written by hand: refuse paths that would need escaping.
[[ $browserctl != *[\"\\]* ]] || { print -u2 "The browserctl path must not contain quotes or backslashes."; exit 1; }

if (( dry )); then
  print "Would copy $root/chrome-extension to $extension_dir"
  print "Would write $manifest (path $browserctl, allowed origin $origin)"
  exit 0
fi
mkdir -p "$extension_dir" "${manifest:h}"
cp "$root/chrome-extension/manifest.json" "$root/chrome-extension/background.js" "$extension_dir/"
cat > "$manifest" <<EOF
{
  "name": "$host",
  "description": "BrowserHub native messaging host",
  "path": "$browserctl",
  "type": "stdio",
  "allowed_origins": ["$origin"]
}
EOF
print "Copied the BrowserHub extension to $extension_dir and registered $host ($browserctl)."
print "Once, in the Chrome profile you want BrowserHub to use:"
print "  1. Open chrome://extensions and turn on Developer mode (top right)."
print "  2. Click Load unpacked and choose $extension_dir"
print "  3. Check that BrowserHub has the ID ${origin:19:32}."
print "The MCP server must run the same browserctl: claude mcp add browserhub -- \"$browserctl\" mcp"
print "When BrowserHub first works in a tab, Chrome shows a bar that BrowserHub is debugging the browser. Cancel there stops BrowserHub in that tab."
