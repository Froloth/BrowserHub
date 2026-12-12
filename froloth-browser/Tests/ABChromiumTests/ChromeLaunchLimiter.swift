/// Limits how many real-Chrome integration suites launch browsers at the same time so macOS
/// does not terminate startups under resource pressure.
actor ChromeLaunchLimiter {
    static let shared = ChromeLaunchLimiter(limit: 2)

    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
            return
        }
        active = max(0, active - 1)
    }
}
