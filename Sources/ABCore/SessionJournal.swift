/// One tab as the session journal records it.
public struct JournalTabEntry: Sendable, Equatable, Codable {
    public var id: TabID
    public var url: String
    public var title: String

    public init(id: TabID, url: String, title: String = "") {
        self.id = id
        self.url = url
        self.title = title
    }
}

/// What `session resume` needs to bring a session back: its profile, policy, browser mode, and tabs.
///
/// The daemon keeps it in `sessions/<id>/state.json` (mode 0600) and rewrites it, whole and atomically,
/// whenever the session opens, relaunches, or changes or navigates a tab. Pure: reading and writing the
/// file is the daemon's job.
public struct SessionJournal: Sendable, Equatable, Codable {
    public static let currentVersion = 1
    public static let fileName = "state.json"

    public var version: Int
    public var session: SessionID
    /// The named profile, or nil for a session whose profile is deleted when it closes.
    public var profile: ProfileName?
    public var headless: Bool
    public var policy: PolicyConfig
    /// Open tabs in tab order.
    public var tabs: [JournalTabEntry]
    public var activeTab: TabID?
    public var updatedAtEpochSeconds: Int64

    public init(
        session: SessionID,
        headless: Bool,
        profile: ProfileName? = nil,
        policy: PolicyConfig = .permissive,
        tabs: [JournalTabEntry] = []
    ) {
        self.version = Self.currentVersion
        self.session = session
        self.profile = profile
        self.headless = headless
        self.policy = policy
        self.tabs = tabs
        self.activeTab = nil
        self.updatedAtEpochSeconds = 0
    }

    /// Where the journal of `session` lives: `sessions/<id>/state.json`.
    public static func path(in paths: AppPaths, session: SessionID) -> String {
        paths.sessionDirectory(session) + "/" + fileName
    }

    public func encoded() throws(ABError) -> [UInt8] {
        do {
            return try JSONCoding.encode(self)
        } catch {
            throw ABError(.internalError, "cannot encode the session journal")
        }
    }

    /// Decodes a journal. A journal of another version or of another session is rejected.
    public static func decode(_ bytes: [UInt8], expecting session: SessionID) throws(ABError) -> Self {
        let journal: Self
        do {
            journal = try JSONCoding.decode(Self.self, from: bytes)
        } catch {
            throw ABError(.internalError, "the session journal is not valid JSON of the expected shape")
        }
        guard journal.version == currentVersion else {
            throw ABError(.internalError, "the session journal has version \(journal.version), not \(currentVersion)")
        }
        guard journal.session == session else {
            throw ABError(.internalError, "the session journal belongs to session \(journal.session)")
        }
        return journal
    }

    /// The URLs to reopen, in tab order, and the position of the active tab among them.
    ///
    /// A URL that is not http, https, or `about:blank`, or that `policy` blocks, becomes `about:blank` so tab
    /// positions stay as they were. A journal without tabs gives one blank tab.
    public func restorePlan(policy: PolicyEngine) -> RestorePlan {
        guard !tabs.isEmpty else { return RestorePlan(urls: ["about:blank"], activeIndex: 0, skipped: []) }
        var urls: [String] = []
        var skipped: [String] = []
        for tab in tabs {
            if (try? PageURL(parsing: tab.url)) != nil, policy.violation(forURL: tab.url) == nil {
                urls.append(tab.url)
            } else {
                urls.append("about:blank")
                skipped.append(tab.url)
            }
        }
        let active = activeTab.flatMap { id in tabs.firstIndex { $0.id == id } } ?? 0
        return RestorePlan(urls: urls, activeIndex: active, skipped: skipped)
    }
}

/// How to reopen the tabs of a journal or of a browser that is relaunched.
public struct RestorePlan: Sendable, Equatable {
    /// One URL per tab, in tab order. Never empty.
    public var urls: [String]
    /// The position in `urls` of the tab to make active.
    public var activeIndex: Int
    /// Recorded URLs that are not reopened (blocked by the policy or not openable).
    public var skipped: [String]

    public init(urls: [String], activeIndex: Int, skipped: [String] = []) {
        self.urls = urls.isEmpty ? ["about:blank"] : urls
        self.activeIndex = self.urls.indices.contains(activeIndex) ? activeIndex : 0
        self.skipped = skipped
    }
}
