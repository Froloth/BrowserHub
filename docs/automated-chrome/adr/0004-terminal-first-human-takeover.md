# ADR 0004: Human takeover inside the terminal first

- Status: Accepted (2026-12-05)

## Context

Logins, 2FA and CAPTCHAs need a person. Chrome cannot switch between headless and headed while running, so
showing a real window means relaunching the browser, which loses in-page script state and half-filled
forms. Three takeover paths were compared: semantic control in the terminal, a pixel view in the terminal,
and a headed window.

## Decision

The first takeover path is semantic control in the TUI: the person moves focus across element refs, types
(masked for password fields) and clicks, on the same running browser. A headed relaunch is the fallback.
A pixel view with mouse forwarding comes in Phase 4.

Control is modelled as a lease in `ABCore`. While a person holds it, mutating commands from other clients
wait and then fail with exit code 7. On release the ref table is cleared.

## Consequences

- Takeover keeps all page state and works over SSH.
- Image CAPTCHAs and passkeys cannot be handled in the terminal before Phase 4; they need the headed
  fallback, with its state loss.
- Takeover must also work without the TUI: `takeover`, `handback` and exit code 7 serve CLI and MCP agents.
- What a person types is never recorded; the action log notes only that input happened.
