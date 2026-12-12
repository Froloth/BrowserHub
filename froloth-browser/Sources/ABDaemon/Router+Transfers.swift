internal import ABChromium
internal import ABCore
internal import ABProtocol
internal import Foundation

/// Download, upload, and PDF commands. Every path from a request goes through `PathSandbox`.
extension Router {
    func routeTransfer(_ method: RPCMethod, _ request: RPCRequest) async throws(ABError) -> Reply {
        switch method {
        case .downloadList:
            let params = try decode(PageTabParams.self, from: request)
            let downloads = try await withTabs(
                of: params.session, timeout: .seconds(10)
            ) { tabs async throws(ABError) in
                try await tabs.downloadList(tab: params.tab)
            }
            return try reply(request, DownloadListResult(downloads: downloads))
        case .downloadWait:
            return try reply(request, try await waitForDownload(try decode(DownloadWaitParams.self, from: request)))
        case .pageUpload:
            return try reply(request, try await upload(try decode(PageUploadParams.self, from: request)))
        default:
            return try reply(request, try await printPDF(try decode(PagePDFParams.self, from: request)))
        }
    }

    private func waitForDownload(_ params: DownloadWaitParams) async throws(ABError) -> DownloadWaitResult {
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(30)
        let saveAs = try params.saveAs.map { path throws(ABError) in
            try PathSandbox().validate(path, purpose: "--save-as")
        }
        let record = try await withTabs(of: params.session, timeout: timeout) { tabs async throws(ABError) in
            try await tabs.waitForDownload(tab: params.tab, timeout: timeout, saveAs: saveAs)
        }
        return DownloadWaitResult(download: record)
    }

    private func upload(_ params: PageUploadParams) async throws(ABError) -> PageUploadResult {
        try Self.validateGeneration(params.expectedGeneration)
        let timeout = try Self.validateTimeout(params.timeoutMs) ?? .seconds(10)
        guard !params.files.isEmpty else {
            throw ABError(.invalidArguments, "upload needs at least one file")
        }
        var files: [String] = []
        for path in params.files {
            files.append(try Self.readableFile(path))
        }
        let checkedFiles = files
        let outcome = try await withPage(
            of: params.session, tab: params.tab, timeout: timeout
        ) { page async throws(ABError) in
            try await page.upload(
                target: params.target, files: checkedFiles, expectedGeneration: params.expectedGeneration,
                timeout: timeout)
        }
        return PageUploadResult(
            tab: outcome.tab, url: outcome.url, generation: outcome.generation, files: outcome.files)
    }

    /// Checks an upload path: sandbox rules, then an existing, readable regular file.
    static func readableFile(_ path: String) throws(ABError) -> String {
        let checked = try PathSandbox().validate(path, purpose: "upload")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: checked, isDirectory: &isDirectory) else {
            throw ABError(.invalidArguments, "no file at \(checked)", details: ["path": .string(checked)])
        }
        let isRegular = (try? FileManager.default.attributesOfItem(atPath: checked)[.type] as? FileAttributeType)
            == .typeRegular
        guard !isDirectory.boolValue, isRegular else {
            throw ABError(.invalidArguments, "\(checked) is not a regular file", details: ["path": .string(checked)])
        }
        guard FileManager.default.isReadableFile(atPath: checked) else {
            throw ABError(.invalidArguments, "\(checked) is not readable", details: ["path": .string(checked)])
        }
        return checked
    }

    private func printPDF(_ params: PagePDFParams) async throws(ABError) -> PDFResult {
        let artifacts = configuration.paths.sessionArtifactsDirectory(params.session)
        let output = try params.outputPath.map { path throws(ABError) in
            try PathSandbox().validate(path, purpose: "PDF output")
        }
        let options = PDFOptions(
            landscape: params.landscape ?? false, background: params.background ?? false,
            inline: params.inline ?? false)
        return try await withPage(
            of: params.session, tab: params.tab, timeout: .seconds(30)
        ) { page async throws(ABError) in
            try await page.printPDF(
                options: options, outputPath: output, defaultDirectory: artifacts, timeout: .seconds(30))
        }
    }
}
