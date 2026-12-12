# ADR 0002: CDP over the debugging pipe

- Status: Accepted (2026-12-05)

## Context

Chrome offers two CDP transports. `--remote-debugging-port` opens a WebSocket endpoint on localhost that
any local process can use to read cookies and drive the browser. `--remote-debugging-pipe` uses two
inherited descriptors (3 and 4) that only the parent process holds.

## Decision

Launch Chrome with `--remote-debugging-pipe`. Use WebSocket only for attaching to a browser that something
else started (`connect`, Phase 3).

## Consequences

- No listening port, no port discovery, and no WebSocket code in the default path.
- The daemon cannot reattach to a browser after the daemon itself has crashed. Recovery is a relaunch on
  the same profile.
- The browser exits when the pipe closes, so a dead daemon leaves no browser behind. Measured with
  Chrome 159, this takes 0.1 to 0.7 seconds for a browser that has been up for three seconds, but 3 to 9
  seconds, and once more than 29 seconds, when the pipe closes right after startup. A janitor that kills
  recorded leftover browsers when a daemon starts is therefore required before persistent profiles ship.
- Starting the browser needs `posix_spawn` with explicit descriptor mapping. The mapped descriptors are
  first duplicated to high numbers, because `dup2` onto the same number keeps close-on-exec set and two
  mappings could otherwise overwrite each other.
