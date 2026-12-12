public import ABCore

public struct DownloadListResult: Sendable, Equatable, Codable {
    public var downloads: [DownloadRecord]

    public init(downloads: [DownloadRecord]) {
        self.downloads = downloads
    }
}

public struct DownloadWaitParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var timeoutMs: Int?
    /// Absolute path the finished file is moved to.
    public var saveAs: String?

    public init(session: SessionID, tab: TabID? = nil, timeoutMs: Int? = nil, saveAs: String? = nil) {
        self.session = session
        self.tab = tab
        self.timeoutMs = timeoutMs
        self.saveAs = saveAs
    }
}

public struct DownloadWaitResult: Sendable, Equatable, Codable {
    public var download: DownloadRecord

    public init(download: DownloadRecord) {
        self.download = download
    }
}

public struct PageUploadParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    public var target: ActionTarget
    /// Absolute paths of readable regular files.
    public var files: [String]
    public var expectedGeneration: Int?
    public var timeoutMs: Int?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        target: ActionTarget,
        files: [String],
        expectedGeneration: Int? = nil,
        timeoutMs: Int? = nil
    ) {
        self.session = session
        self.tab = tab
        self.target = target
        self.files = files
        self.expectedGeneration = expectedGeneration
        self.timeoutMs = timeoutMs
    }
}

public struct PageUploadResult: Sendable, Equatable, Codable {
    public var tab: String
    public var url: String
    public var generation: Int
    public var files: [String]

    public init(tab: String, url: String, generation: Int, files: [String]) {
        self.tab = tab
        self.url = url
        self.generation = generation
        self.files = files
    }
}

public struct PagePDFParams: Sendable, Equatable, Codable {
    public var session: SessionID
    public var tab: TabID?
    /// Absolute destination path. Without it the PDF goes to the session's artifacts directory.
    public var outputPath: String?
    public var landscape: Bool?
    public var background: Bool?
    public var inline: Bool?

    public init(
        session: SessionID,
        tab: TabID? = nil,
        outputPath: String? = nil,
        landscape: Bool? = nil,
        background: Bool? = nil,
        inline: Bool? = nil
    ) {
        self.session = session
        self.tab = tab
        self.outputPath = outputPath
        self.landscape = landscape
        self.background = background
        self.inline = inline
    }
}
