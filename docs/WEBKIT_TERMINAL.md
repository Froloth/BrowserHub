# WebKit terminal handoff

Start with an existing WebKit session. Sessions are offscreen by default; taking control shows the window and handback hides it again. Use the same `BROWSERHUB_HOME` and standalone `browserctl` executable as its MCP client. Do not switch profiles, backends or daemons during handoff. For Chromium sessions use the native `browserctl tui` instead.

```sh
python3 scripts/webkit-terminal.py --bin "$browserctl" --session live
```

The [terminal viewer](../scripts/webkit-terminal.py) uses one CLI batch connection with a per-run owner name. It reads the full page on attachment, on request and after a successful handback. A view is a snapshot and may be out of date. Refresh before acting.

| Key | Result |
| --- | --- |
| ↑ / ↓ | Scroll the current text. |
| r | Refresh while viewing. |
| t | Request control. Wait for **LOCAL CONTROL** before entering private data in the WebKit window. |
| h, then Enter | Confirm handback to the agent. Esc cancels confirmation. Re-read the page in the agent before a new action. |
| q | Detach the viewer without closing the browser. An active human lease stays in force. |

The viewer accepts no page input or shell commands. It clears the displayed page before takeover and sends no page requests while it holds control. Enter credentials only in the actual WebKit window. Navigating away from private content before handback reduces exposure when page reads resume. Use a trusted, private terminal since its own capture settings can retain previously visible content.

If interrupted or if the result is unknown, inspect the session with `browserctl browser --backend webkit --session live control status` in the same home. Never repeat the action blindly. Only the controlling person should decide whether an orphaned lease needs explicit recovery. The viewer never forces release. Run `python3 scripts/check-webkit-terminal.py` for an isolated PTY test with a stub CLI. Verify real backend support separately.
