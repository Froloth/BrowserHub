# Independent Chromium runtime

## Automatic setup on macOS

The [standalone installer](AGENT_SETUP.md) chooses the stable arm64 or x86_64 disk image from [ungoogled-software/ungoogled-chromium-macos](https://github.com/ungoogled-software/ungoogled-chromium-macos/releases/latest). It matches the repository, tag, asset name, size and SHA-256 before mounting read-only. GitHub supplies the digest and download together. The independent publisher check pins the Developer ID team `B9A88FL5XJ` and the bundle identifier `io.ungoogled-software.ungoogled-chromium`. A signing team change requires code review.

The installer copies the app, removes only FinderInfo metadata from the staged copy, verifies its architecture, version and nested signatures, then requests a macOS execution assessment. It does not remove existing quarantine attributes, but a `curl` download adds none, so the assessment does not rely on quarantine. It never re-signs the browser. macOS 27 and later mount with `diskutil image attach`; earlier versions use `hdiutil attach` read-only, which has not been tested. It refuses automatic downgrades and keeps previous runtime directories for explicit rollback. No image or executable is redistributed in this repository.

Run `python3 -B scripts/check-chromium-runtime.py` to check metadata selection and failure before mounting a corrupt image. For the manual ZIP workflow below, use an independently verified archive.

## Manual ZIP provisioning

A fresh daemon inherits `BROWSERHUB_AUTOMATED_CHROME` from the client that starts it. An already running daemon retains the old setting. The [provisioner](../scripts/provision-chromium.py) accepts a local macOS ZIP containing `chrome-mac/Chromium.app`, an independently trusted SHA-256 and a four-part version. It does not fetch "latest", alter Gatekeeper, copy user profiles or change a Chrome installation. It keeps each version and digest in a separate directory, writes a runtime lock, and compares the installed files to the ZIP on reuse. Standard installs also require a valid code signature and macOS execution assessment.

## Provision

Supply the path, version and digest from the trusted distribution channel. Use a new, short, private home for the first run. The check below uses its own temporary home.

```sh
runtime=$(python3 scripts/provision-chromium.py "$zip" \
  --root "$HOME/.local/share/browserhub/runtimes" \
  --version "$version" --sha256 "$pin") || exit 1
export BROWSERHUB_AUTOMATED_CHROME="$runtime"
export BROWSERHUB_HOME="$HOME/.local/share/browserhub/state"
```

Start the MCP client and CLI with the same environment. Preserve the explicit path on every startup. A missing path must fail before any browser starts. An unset variable can select a different browser on the legacy `automated_chrome` route. The daemon itself does not re-hash the ZIP. Re-run the provisioner before use after moving files or updating a version.

## Reproduce AB-03 on an unlocked Apple silicon Mac

For a development fixture only, the exact [upstream Mac_Arm snapshot 1770929](https://storage.googleapis.com/chromium-browser-snapshots/Mac_Arm/1770929/chrome-mac.zip) is pinned below. Its executable is linker-signed. It fails full bundle verification and is ineligible for production. The digest provides reproducibility, not publisher authentication. The test option accepts only this version and digest. If macOS blocks launch, stop and record the failure. Never disable quarantine or other checks. Use no real accounts.

```sh
version=161.0.8217.0
pin=fff3aa15a23b2ad472f03cb2c357e002ba7dd4e20d51702dcb31487294c093c2
runtime=$(python3 scripts/provision-chromium.py "$zip" --root "$fixture_dir" \
  --version "$version" --sha256 "$pin" --fixture-snapshot) || exit 1
python3 scripts/chromium-profile-check.py --bin "$browserctl" --chromium "$runtime"
```

Set `zip` to the local snapshot ZIP, `fixture_dir` to an isolated output directory, and `browserctl` to a built standalone CLI. The [runner](../scripts/chromium-profile-check.py) shares the [AB-01 watchdog](../scripts/agent-browser-check.py). It verifies refusal of a missing executable, launch through the exact selected path, no supplied extension, two named profiles with different cookie and local storage markers, and an unnamed session that loses its marker on close. It repeats the named checks after restarting the daemon. The headless automation signals remain visible to pages.

## Update and roll back

1. Keep the old archive, pin, executable and browser home. Validate a new runtime in a separate directory with the profile check. Reject an incorrect digest, version, signature or failed runtime check.
2. Close owned sessions gracefully. Start the new daemon with a fresh home and new executable. Never share an active profile directory between versions. Sign in separately when required.
3. To roll back, close only the new sessions, stop their daemon and revalidate the old archive and digest. Restore its executable and previous home together. Do not open a profile written by a newer Chromium build in the older runtime. Repeat the fixture check before restoring callers.
