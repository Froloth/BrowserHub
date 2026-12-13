# BrowserHub agent setup and rollback

Use BrowserHub for desktop web browsing on macOS via the browser MCP tool, browserctl CLI and terminal handoff. The standalone setup uses an independent daemon and data directory. It never modifies a Chrome extension, native messaging manifest, shell profile or existing CLI. Websites can detect automated Chromium. A fresh profile requires a new sign-in. Choose a different profile only with the person's agreement.

## Install the standalone runtime

Install or upgrade from a trusted standalone `browserctl` build. Set `binary` to its absolute path and `binary_sha256` to its expected SHA-256 from a trusted build or release record. Do not extract an executable from a menu app. Close active standalone sessions before switching.

```sh
python3 scripts/install-standalone.py --binary "$binary" --sha256 "$binary_sha256"
hub="$HOME/.local/share/browserhub/bin/browserctl"
"$hub" --version
```

Each installation checks the latest stable [ungoogled-chromium macOS release](https://github.com/ungoogled-software/ungoogled-chromium-macos/releases/latest) and automatically provisions a matching Chromium.app. This is a separately maintained Chromium distribution. Some Google services may be unavailable. To check and update just the managed runtime between CLI releases, run `python3 scripts/install-standalone.py --update-runtime`. No background job runs while you browse. If the download or verification fails the current launcher stays active.

For an offline installation append `--chromium "$runtime"` with an absolute path to a [verified Chromium executable](CHROMIUM_RUNTIME.md). That explicit pin opts out of managed updates, and later `--binary` upgrades keep it. To return to the managed runtime, run `--binary "$binary" --sha256 "$binary_sha256" --managed`. The installer records its path and executable hash but cannot establish the publisher of a manually supplied bundle. Never use development snapshots with personal accounts.

Keep the printed release IDs. The launcher supplies the same explicit `BROWSERHUB_AUTOMATED_CHROME` and `BROWSERHUB_HOME` to both terminal and agent clients. It pins the Chromium location even for older builds. It also sets `BROWSERHUB_DEFAULT_BACKEND=chromium`, so a `browser` call that names neither `backend` nor `engine` uses the pinned Chromium backend instead of reaching a desktop browser. Request `backend=webkit` explicitly. The legacy engines run only when a call names them. Without the launcher the variable is unset and older callers keep the previous default. Builds before AB-04 ignore this variable, and omitting the selector there can still target a desktop browser.

On a backend, `presentation` (`offscreen` by default on both, headless for Chromium, or `visible`) and `profile` are fixed when a session opens. By default a session uses its own persistent profile named `bh-auto-` and the first 24 hex digits of the SHA-256 of the session name's UTF-8 bytes, on both backends. Session `live` keeps its sign-ins there and session `work` cannot see them. Generated names are lower case, so sessions `Live` and `live` never share a folder on a case-insensitive volume, and a profile name someone passes cannot start with `bh-auto-` in any case. Nothing is copied from Chrome or from older profiles. Pass `profile=private` for a context removed with the session. Later calls and `browserctl tui --session live` reuse the open session as it is; an explicit different profile or presentation is refused, and a profile can be open in one session at a time. Chromium profiles are directories under `$BROWSERHUB_HOME/profiles/`, private ones under `$BROWSERHUB_HOME/sessions/<session>/` and removed on quit. Explicit names a person chose earlier, such as `live`, stay separate and are used only when named. The MCP schema does not advertise them; the CLI takes `--presentation` and `--profile`. The MCP schema adds exactly two optional properties to the existing tool, `backend` and `ref`, measured at 316 bytes of the 2008-byte definition. `scripts/check-mcp-tools.py` checks them separately (limit 320) and still holds the earlier additions to 256 bytes. The cookies action on backend routes lists names, domains and flags only. After handback JavaScript can still read page-accessible data, including non-HttpOnly cookies. A WebKit named profile is stored by WebKit under `~/Library/WebKit` of the macOS home, keyed by the canonical `BROWSERHUB_HOME`. A temporary `BROWSERHUB_HOME` alone never opens the user's data, but it leaves a store in the real home; use `private` there. A regression test that also sets `CFFIXED_USER_HOME` to a temporary directory keeps the WebKit stores in that directory and removes them with it.

## Load the skill and MCP together

Use a clean checkout. The local plugin includes the [skill](../skills/browserhub/SKILL.md) and a [stdio configuration](../browserhub.mcp.json) that invokes the standalone launcher. The setup does not require Chrome. The standalone launcher has its own data directory. The existing menu app will not display sessions from a different daemon. Avoid duplicate MCP registrations in the same client. Choose the appropriate command for the intended host.

- **Claude Code**. Open a separate session with `claude --plugin-dir "$PWD"`. The plugin lasts for this invocation.
- **Codex**. To opt in to a persistent local installation, run `codex plugin marketplace add "$PWD"` followed by `codex plugin add browserhub@browserhub`. Start a fresh Codex process. Use an isolated Codex home instead for experiments.

Look for the skill `browserhub:browserhub` and the BrowserHub server's `browser` tool. A plugin cache can outlive the source checkout. After a manifest change refresh the plugin and restart the client. If discovery fails, check the launcher path and version, then the server's `tools/list` schema. Do not switch to a signed-in browser silently.

Ask the agent to read a public page in session `live`. To inspect the same Chromium page run `"$hub" tui --session live` without a URL. Take control with `t`, return it with `h` and re-read before the next write. Never assume a headed relaunch preserves drafts. Check the [ledger](CAPABILITY_LEDGER.md) for backend limits.

## Upgrade or restore

Finish browser work and close the agent clients. Stop only the standalone daemon using `"$hub" daemon stop` if it is still active. The installer refuses an active daemon lock. Re-run installation with the new trusted build and runtime. An atomic symlink switches the pair. The old release stays available. The `state` directory remains shared across versions. Check profile format compatibility and back up user data before a real upgrade. A rollback changes executables only. It cannot undo data migrations, submissions or account effects.

To restore the previous pair, keep its runtime available and run the following with the previous release ID from the upgrade.

```sh
python3 scripts/install-standalone.py --activate "$previous"
"$hub" --version
```

Restart clients. If a pin fails, re-verify the archive and recover the expected release. Do not redirect a missing executable to the system Chrome. For plugin changes also restore the matching plugin checkout or cached version.

## Caller inventory before retirement

| Caller | Current dependency | Migration gate |
| --- | --- | --- |
| Standalone CLI, TUI and MCP | One named session per backend, one launcher per installation | Check both clients see the same draft and respect takeover and handback. |
| Existing `automated_chrome` calls | Named Chrome session and CLI schema | Preserve old arguments and test older clients before retiring a selector. |
| `apple_events` and `devtools` | Desktop permissions or separate debug profile | Compare supported tasks and obtain consent before changing identity or visible behavior. |
| `extension`, Chrome host and menu app | Host registration and matching executable path | Keep existing registrations and profiles. Require explicit migration, a verified rollback and owner review before removal. |
| MacPilot and agent catalogs | Existing browser references, tool registration and installed caches | Keep MP-1 separate. Verify newly started clients and publish migration notices before changing defaults. |

## Repeatable checks

Supply two different trusted standalone builds and a local runtime. This test uses temporary homes, copies only plugin resources into a local marketplace, and starts the real local clients. It sends no model prompt or browser action.

```sh
python3 scripts/check-agent-plugin.py --binary "$binary" --previous "$prior_binary" --chromium "$runtime"
```

The check verifies checksum rejection, the busy daemon lock, repeated install, MCP initialization and schema, fresh Claude Code and Codex skill and tool discovery, and rollback with a retained data marker. `--legacy-only` skips only the new backend enumeration for pre-migration baselines. The check cannot establish which tool a model chooses, actual website behavior, compatibility with every profile format, or public release readiness. Keep the previous routes available while those checks and owner review are pending.
