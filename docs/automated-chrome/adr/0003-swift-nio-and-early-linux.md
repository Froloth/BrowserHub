# ADR 0003: swift-nio for I/O, Linux from Phase 2

- Status: Accepted (2026-12-05). The owner chose this over the architect's recommendation of an in-house
  POSIX layer with Linux deferred to Phase 4.

## Context

The daemon needs a Unix domain socket server, a pipe connection to Chrome, a WebSocket client later, and
an HTTP server for test fixtures. Options were an in-house POSIX layer (one dependency in total),
swift-nio, or Network.framework (macOS only).

## Decision

Use swift-nio for every socket and pipe. Run Linux CI from Phase 2.

Keep NIO out of the pure targets: `ABCore` and `ABProtocol` do not depend on it, framing logic is the pure
`DelimitedFramer`, and channel handlers only adapt it. `EventLoopFuture` does not appear in public APIs;
code reaches NIO through `NIOAsyncChannel`.

## Consequences

- Two direct dependencies: swift-nio and swift-argument-parser.
- `ABSystem` shrinks to what NIO does not do: process spawning, child reaping, file locks, signals.
- Measured cost in the CLI: a command that connects and makes one call takes 10.7 ms (p50), against
  7.2 ms for `--help`, which opens no socket. A clean release build takes 27 seconds.
- Linux cannot be verified on the development machine. Until Linux CI exists, the Linux branches of
  `ABSystem` are unverified.
- `froloth-browser install` (pinned Chrome for Testing) becomes a prerequisite of Linux CI and moves to the
  front of Phase 2.
