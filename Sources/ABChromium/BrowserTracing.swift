internal import ABCDP
public import ABCore
internal import Foundation

/// What a finished trace wrote.
public struct TraceSummary: Sendable, Equatable {
    public var path: String
    public var events: Int
    public var bytes: Int
}

/// Browser-wide Chromium tracing over the browser target of the DevTools connection.
///
/// `start` sends `Tracing.start` with `ReportEvents`; `stop` subscribes to the connection's events
/// before it sends `Tracing.end`, so no `Tracing.dataCollected` chunk is missed, and collects chunks
/// until `Tracing.tracingComplete`. The file is Chrome Trace Event JSON: `{"traceEvents":[...]}`.
extension ChromiumBrowser {
    /// Used when the caller names no category.
    public static let defaultTraceCategories = [
        "-*", "devtools.timeline", "disabled-by-default-devtools.timeline",
        "disabled-by-default-devtools.timeline.frame", "toplevel", "blink.console", "blink.user_timing",
        "loading", "latencyInfo", "v8.execute"
    ]

    /// Starts tracing. Returns the categories in use.
    public func startTracing(categories: [String]) async throws(ABError) -> [String] {
        for category in categories where category.isEmpty || category.count > 200 || category.contains(",") {
            throw ABError(.invalidArguments, "invalid trace category \(String(category.prefix(64)))")
        }
        let used = categories.isEmpty ? Self.defaultTraceCategories : categories
        let config: JSONValue = [
            "includedCategories": .array(used.map(JSONValue.string)),
            "recordMode": "recordAsMuchAsPossible"
        ]
        do {
            _ = try await connection.send(
                "Tracing.start", params: ["traceConfig": config, "transferMode": "ReportEvents"])
        } catch {
            throw ABError(.engineError, "Tracing.start failed: \(error)")
        }
        return used
    }

    /// Ends tracing and writes every collected event to `path` with mode 0600.
    public func stopTracing(
        writingTo path: String,
        timeout: Duration = .seconds(60)
    ) async throws(ABError) -> TraceSummary {
        let events = await connection.events()
        do {
            _ = try await connection.send("Tracing.end")
        } catch {
            throw ABError(.engineError, "Tracing.end failed: \(error)")
        }
        let chunks: [[UInt8]]
        do {
            chunks = try await withDeadline(timeout, clock: ContinuousClock(), what: "trace collection") {
                try await Self.collectTraceEvents(from: events)
            }
        } catch let error as ABError {
            throw error
        } catch {
            throw ABError(.engineError, "trace collection failed: \(error)")
        }
        var bytes = Array(#"{"traceEvents":["#.utf8)
        for (index, chunk) in chunks.enumerated() {
            if index > 0 { bytes.append(UInt8(ascii: ",")) }
            bytes.append(contentsOf: chunk)
        }
        bytes.append(contentsOf: Array("]}\n".utf8))
        try ArtifactFile.writePrivate(bytes, to: path, what: "trace")
        return TraceSummary(path: path, events: chunks.count, bytes: bytes.count)
    }

    /// Encoded trace events, in arrival order, until `Tracing.tracingComplete`.
    private static func collectTraceEvents(from events: AsyncStream<CDPEvent>) async throws -> [[UInt8]] {
        var encoded: [[UInt8]] = []
        for await event in events {
            switch event.method {
            case "Tracing.dataCollected":
                for traceEvent in event.params["value"]?.arrayValue ?? [] {
                    encoded.append(try JSONCoding.encode(traceEvent))
                }
            case "Tracing.tracingComplete":
                return encoded
            default:
                continue
            }
        }
        throw ABError(.browserCrashed, "the browser connection closed before the trace completed")
    }
}

/// Writes artifacts that may hold private data: owner-only (0600), replaced atomically.
public enum ArtifactFile {
    public static func writePrivate(_ bytes: [UInt8], to destination: String, what: String) throws(ABError) {
        let url = URL(fileURLWithPath: destination)
        let parent = url.deletingLastPathComponent().path
        let temporary = parent + "/." + url.lastPathComponent + ".\(UUID().uuidString.prefix(8)).tmp"
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw ABError(.actionFailed, "cannot create \(parent) for the \(what): \(error.localizedDescription)")
        }
        guard manager.createFile(atPath: temporary, contents: Data(bytes), attributes: [.posixPermissions: 0o600])
        else {
            throw ABError(.actionFailed, "cannot write the \(what) to \(destination)")
        }
        guard rename(temporary, destination) == 0 else {
            try? manager.removeItem(atPath: temporary)
            throw ABError(.actionFailed, "cannot move the \(what) into place at \(destination)")
        }
    }
}
