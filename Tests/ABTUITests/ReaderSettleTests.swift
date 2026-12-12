import ABCore
import ABProtocol
@testable import ABTUI
import Synchronization
import Testing

/// Readings and events the settle tests start from.
private enum Settle {
    static let article = "https://wiki.example/wiki/Swift"

    static func reading(url: String = article, nodes: [SnapshotNode] = [], markdown: String? = nil) -> TUIReading {
        var snapshot = Snapshot(tab: "t1", url: url, title: "", generation: 2, nodes: nodes)
        snapshot.markdown = markdown
        var reading = TUIReading()
        reading.snapshot = snapshot
        return reading
    }

    static let content = [SnapshotNode(role: "heading", name: "Swift", level: 1)]

    /// A document record of `url` that finished with `status`.
    static func document(_ url: String, status: Int = 200, type: String = "Document", tab: TabID = .first)
        -> SessionEvent {
        var record = NetworkRecord(requestId: "9", url: url, method: "GET", timestampMs: 1, tab: tab)
        record.status = status
        record.resourceType = type
        record.finished = true
        var event = TUIFixtures.event(.networkRecorded, seq: 9)
        event.tab = tab
        event.network = record
        return event
    }
}

/// Counts the waits and the re-reads of one settle round.
private final class SettleProbe: Sendable {
    private let waits = Mutex<[Duration]>([])
    private let reads = Mutex(0)

    var waited: [Duration] { waits.withLock { $0 } }
    var readCount: Int { reads.withLock { $0 } }

    func sleep(_ delay: Duration) {
        waits.withLock { $0.append(delay) }
    }

    /// The reading of the `n`th re-read.
    func read(_ answer: (Int) -> TUIReading) -> TUIReading {
        let number = reads.withLock { count in
            count += 1
            return count
        }
        return answer(number)
    }
}

/// #12: a page that is still arriving is read again a bounded number of times.
@Suite struct ReaderSettleTests {

    @Test func onlyABlankSnapshotOfAPageIsUnsettled() {
        #expect(TUISettle.isUnsettled(Settle.reading()))
        #expect(!TUISettle.isUnsettled(Settle.reading(url: "about:blank")))
        #expect(!TUISettle.isUnsettled(Settle.reading(url: "")))
        #expect(!TUISettle.isUnsettled(Settle.reading(nodes: Settle.content)))
        #expect(!TUISettle.isUnsettled(Settle.reading(markdown: "# Swift")))
        #expect(TUISettle.isUnsettled(Settle.reading(markdown: "")))
        #expect(!TUISettle.isUnsettled(TUIReading()))
        var failed = Settle.reading()
        failed.failure = ABError(.timeout, "slow")
        #expect(!TUISettle.isUnsettled(failed))
    }

    @Test func aBlankPageIsReadAgainUntilItsContentArrives() async {
        let probe = SettleProbe()
        let settled = await TUISettle.settle(
            Settle.reading(), sleep: { probe.sleep($0) }, isCurrent: { true },
            readAgain: { probe.read { $0 < 2 ? Settle.reading() : Settle.reading(nodes: Settle.content) } })
        #expect(settled.attempts == 2)
        #expect(settled.reading.snapshot?.nodes == Settle.content)
        #expect(probe.waited == [.milliseconds(250), .milliseconds(500)])
    }

    @Test func aPageThatStaysEmptyEndsAfterThreeReadsAndIsNotBusy() async {
        let probe = SettleProbe()
        var state = TUIFixtures.state(.reader)
        state.isBusy = true
        let settled = await TUISettle.settle(
            Settle.reading(), sleep: { probe.sleep($0) }, isCurrent: { true },
            readAgain: { probe.read { _ in Settle.reading() } })
        #expect(settled.attempts == 3 && probe.readCount == 3)
        #expect(probe.waited == TUISettle.delays)
        state.apply(reading: settled.reading)
        #expect(!state.isBusy)
        #expect(state.rows.isEmpty && state.url == Settle.article)
    }

    @Test func aBlankPageIsNotReadAgain() async {
        let probe = SettleProbe()
        var state = TUIFixtures.state(.reader)
        state.isBusy = true
        let settled = await TUISettle.settle(
            Settle.reading(url: "about:blank"), sleep: { probe.sleep($0) }, isCurrent: { true },
            readAgain: { probe.read { _ in Settle.reading() } })
        #expect(settled.attempts == 0 && probe.readCount == 0 && probe.waited.isEmpty)
        state.apply(reading: settled.reading)
        #expect(!state.isBusy && state.url == "about:blank")
    }

    @Test func newerWorkStopsTheReadsAtOnce() async {
        let probe = SettleProbe()
        let current = Mutex(true)
        let stopped = await TUISettle.settle(
            Settle.reading(), sleep: { probe.sleep($0) }, isCurrent: { false },
            readAgain: { probe.read { _ in Settle.reading() } })
        #expect(stopped.attempts == 0 && probe.waited.isEmpty)
        // Newer work arriving during the wait cancels the read that would follow it.
        let late = await TUISettle.settle(
            Settle.reading(), sleep: { delay in
                probe.sleep(delay)
                current.withLock { $0 = false }
            },
            isCurrent: { current.withLock { $0 } }, readAgain: { probe.read { _ in Settle.reading() } })
        #expect(late.attempts == 0 && probe.readCount == 0)
    }

    @Test func aFailedReadEndsTheRoundWithItsFailure() async {
        let probe = SettleProbe()
        let settled = await TUISettle.settle(
            Settle.reading(), sleep: { probe.sleep($0) }, isCurrent: { true },
            readAgain: {
                probe.read { _ in
                    var failed = TUIReading()
                    failed.failure = ABError(.daemonUnreachable, "gone")
                    return failed
                }
            })
        #expect(settled.attempts == 1)
        #expect(settled.reading.failure?.code == .daemonUnreachable)
    }

    @Test func aDocumentOfTheActiveTabAtAnotherURLAsksForThePage() {
        var state = TUIFixtures.state(.reader)
        #expect(state.apply(event: Settle.document(Settle.article)) == .page)
        // The hop of a redirect, a picture, a document of another tab or of the page shown ask for nothing.
        #expect(state.apply(event: Settle.document(Settle.article, status: 302)).isEmpty)
        #expect(state.apply(event: Settle.document(Settle.article, type: "Image")).isEmpty)
        #expect(state.apply(event: Settle.document(Settle.article, tab: TUIFixtures.tab(2))).isEmpty)
        #expect(state.apply(event: Settle.document(TUIFixtures.loginURL + "#top")).isEmpty)
        #expect(state.networkLog.last?.text == "GET 200 \(TUIFixtures.loginURL)#top")
    }
}
