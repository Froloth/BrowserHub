public import ABCore
internal import Foundation

/// File uploads, PDF export, and the frame lookup that attributes downloads to this tab.
extension BrowserPage {
    private static let fileInputScript = """
        function() {
          if ((this.tagName || '').toUpperCase() !== 'INPUT' || (this.type || '').toLowerCase() !== 'file') {
            return 'other';
          }
          return this.multiple ? 'multiple' : 'single';
        }
        """

    /// True when `frameID` is the main frame or a known child frame of this tab.
    func ownsFrame(_ frameID: String) -> Bool {
        frameID == mainFrameID || frameDocuments[frameID] != nil
    }

    /// Sets the files of an `<input type=file>`. The paths must already be checked: absolute, readable files.
    /// The input may be hidden, as file inputs often are; it must exist and be a file input.
    public func upload(
        target: ActionTarget,
        files: [String],
        expectedGeneration: Int? = nil,
        timeout: Duration = .seconds(10)
    ) async throws(ABError) -> UploadOutcome {
        try await ensureAttached()
        let deadline = clock.now + timeout
        if case .css(let selector) = target {
            try await PageInspector.assertValidCSSSelector(
                selector, sessionID: mainSessionID, frameID: mainFrameID, on: self)
        }
        let element = try await resolveExisting(target, expectedGeneration: expectedGeneration, deadline: deadline)
        let kind = try await PageInspector.callElementFunction(
            element.objectID, Self.fileInputScript, sessionID: element.sessionID, on: self)
        switch kind.stringValue {
        case "multiple":
            break
        case "single" where files.count <= 1:
            break
        case "single":
            throw ABError(
                .invalidArguments, "the file input takes one file, not \(files.count)",
                details: ["target": .string(target.description)])
        default:
            throw ABError(
                .actionFailed, "the target is not a file input",
                hint: "target an <input type=file> element", details: ["target": .string(target.description)])
        }
        _ = try await send(
            "DOM.setFileInputFiles",
            params: [
                "files": .array(files.map(JSONValue.string)),
                "backendNodeId": .number(Double(element.backendNodeID))
            ],
            sessionID: element.sessionID)
        let summary = await readPageSummary()
        return UploadOutcome(tab: tabID.rawValue, url: summary.url, generation: refs.generation, files: files)
    }

    /// Prints the page with `Page.printToPDF` and writes it to `outputPath`, or to a numbered file in
    /// `defaultDirectory`.
    public func printPDF(
        options: PDFOptions,
        outputPath: String?,
        defaultDirectory: String,
        timeout: Duration = .seconds(30)
    ) async throws(ABError) -> PDFResult {
        try await ensureAttached()
        let deadline = clock.now + timeout
        let result = try await sendWithDeadline(deadline, what: "pdf") { [self] in
            try await self.send(
                "Page.printToPDF",
                params: [
                    "landscape": .bool(options.landscape),
                    "printBackground": .bool(options.background),
                    "transferMode": "ReturnAsBase64"
                ],
                sessionID: self.mainSessionID)
        }
        guard let encoded = result["data"]?.stringValue, let data = Data(base64Encoded: encoded) else {
            throw ABError(.engineError, "Page.printToPDF did not return PDF data")
        }
        let destination: String
        if let outputPath {
            destination = outputPath
        } else {
            nextPDFIndex += 1
            destination = defaultDirectory + "/page-\(tabID.rawValue)-\(nextPDFIndex).pdf"
        }
        try Self.writeArtifact(data, to: destination, what: "PDF")
        let summary = await readPageSummary()
        return PDFResult(
            tab: tabID.rawValue, url: summary.url, path: destination, bytes: data.count,
            base64: options.inline ? encoded : nil)
    }

    /// Resolves a target that must exist, retrying until `deadline`; it need not be visible.
    private func resolveExisting(
        _ target: ActionTarget,
        expectedGeneration: Int?,
        deadline: ContinuousClock.Instant
    ) async throws(ABError) -> ResolvedElement {
        while true {
            if let element = try await TargetResolver.resolveOnce(
                target, expectedGeneration: expectedGeneration, on: self) {
                return element
            }
            guard clock.now < deadline else {
                throw ABError(
                    .targetNotFound, "no element matches \(target)", details: ["target": .string(target.description)])
            }
            try? await clock.sleep(for: .milliseconds(40))
        }
    }

    static func writeArtifact(_ data: Data, to destination: String, what: String) throws(ABError) {
        let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(
                atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: URL(fileURLWithPath: destination), options: .atomic)
        } catch {
            throw ABError(.actionFailed, "cannot write the \(what) to \(destination): \(error.localizedDescription)")
        }
    }
}
