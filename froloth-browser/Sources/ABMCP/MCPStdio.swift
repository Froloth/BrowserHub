internal import ABCore
internal import Foundation

/// Where reply lines go.
public protocol MCPOutput: Sendable {
    /// Writes one reply followed by a newline.
    func send(_ line: [UInt8]) async
}

/// Writes replies to standard output, one whole line at a time. Diagnostics never go there.
public actor StandardOutputSink: MCPOutput {
    public init() {}

    public func send(_ line: [UInt8]) {
        FileHandle.standardOutput.write(Data(line + [DelimitedFramer.newline]))
    }
}

/// The stdio transport of MCP: newline-delimited JSON-RPC messages in, one reply line per answer out.
public enum MCPStdio {
    /// The longest input line accepted.
    public static let maxLineLength = 64 * 1024 * 1024

    /// Serves until `input` ends, then waits for the requests still running.
    ///
    /// Requests run concurrently, so a `ping` is answered while a slow tool call is still waiting.
    /// A line over `maxLineLength` gets a parse error and ends the session: the stream position is lost.
    public static func serve(_ server: MCPServer, input: AsyncStream<[UInt8]>, output: some MCPOutput) async {
        var framer = DelimitedFramer(delimiter: DelimitedFramer.newline, maxFrameLength: maxLineLength)
        await withTaskGroup(of: Void.self) { group in
            for await chunk in input {
                let lines: [[UInt8]]
                do {
                    lines = try framer.append(chunk)
                } catch {
                    await output.send(MCPServer.encode(MCPServer.errorReply(id: .null, .parseError)))
                    log("an input line is longer than \(maxLineLength) bytes; stopping")
                    break
                }
                for line in lines {
                    schedule(line, on: server, output: output, in: &group)
                }
            }
            // A last message without its newline still counts.
            if framer.bufferedByteCount > 0, let lines = try? framer.append([DelimitedFramer.newline]) {
                for line in lines {
                    schedule(line, on: server, output: output, in: &group)
                }
            }
        }
    }

    private static func schedule(
        _ line: [UInt8],
        on server: MCPServer,
        output: some MCPOutput,
        in group: inout TaskGroup<Void>
    ) {
        let trimmed = line.last == 0x0D ? Array(line.dropLast()) : line
        guard trimmed.contains(where: { ![0x20, 0x09].contains($0) }) else { return }
        group.addTask {
            if let reply = await server.handle(line: trimmed) {
                await output.send(reply)
            }
        }
    }

    /// Standard input as a stream of byte chunks. A dedicated thread blocks on the reads, so no task of
    /// the cooperative pool does; the stream ends at end of file.
    public static func standardInputChunks() -> AsyncStream<[UInt8]> {
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        let reader = Thread {
            while true {
                let data = FileHandle.standardInput.availableData
                if data.isEmpty { break }
                continuation.yield([UInt8](data))
            }
            continuation.finish()
        }
        reader.start()
        return stream
    }

    /// Writes a diagnostic line to standard error.
    public static func log(_ message: String) {
        FileHandle.standardError.write(Data("froloth-browser mcp: \(message)\n".utf8))
    }
}
