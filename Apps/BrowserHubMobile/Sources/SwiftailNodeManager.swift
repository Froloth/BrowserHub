import Observation
import Swiftail
import UIKit

@MainActor @Observable
final class SwiftailNodeManager {
    enum State {
        case stopped, starting, needsLogin(URL), needsMachineAuth
        case running(fqdn: String?, addresses: [String], peerCount: Int)
        case failed(String)
    }

    private(set) var state: State = .stopped
    private(set) var tailnetLock = TailnetLockStatus()
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BrowserHubMobile/swiftail", isDirectory: true)
    private var node: TailnetNode?
    private var resetting = false
    private var supervisor: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    var isLockedOut: Bool { tailnetLock.isLockedOut }
    var lockedOutNodeKey: String? { tailnetLock.signingRequest?.nodeKey }

    func start(authKey: String? = nil) {
        guard !resetting, supervisor == nil else { return }
        state = .starting
        supervisor = Task {
            defer {
                node = nil
                supervisor = nil
            }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                var url = directory
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try url.setResourceValues(values)
                let model = UIDevice.current.model.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
                let config = NodeConfiguration(stateDirectory: directory,
                                               hostname: "browserhub-" + (model.isEmpty ? "ios" : String(model.prefix(52))),
                                               authKey: authKey)
                let current = try TailnetNode(configuration: config, device: .inProcess)
                node = current
                async let run: Void = current.run()
                for await event in current.events {
                    switch event {
                    case .stateChanged, .statusChanged:
                        let status = await current.status
                        guard !Task.isCancelled else { return }
                        update(status)
                    case .tailnetLockChanged(let lock):
                        guard !Task.isCancelled else { return }
                        tailnetLock = lock
                    default: break
                    }
                }
                try await run
                if !Task.isCancelled { state = .failed("Swiftail 연결이 종료되었습니다.") }
            } catch {
                if !Task.isCancelled { state = .failed("Swiftail 네트워크에 연결하지 못했습니다.") }
            }
        }
    }

    private func update(_ status: NodeStatus) {
        tailnetLock = status.tailnetLock
        switch status.state {
        case .starting: state = .starting
        case .needsLogin(let url): state = .needsLogin(url)
        case .needsMachineAuth: state = .needsMachineAuth
        case .running:
            state = .running(fqdn: status.fqdn, addresses: status.addresses.map(\.description),
                             peerCount: status.peerCount)
        }
    }

    func connect(to host: String, port: UInt16) async throws -> TailnetConnection {
        if isLockedOut { throw BridgeError.tailnetLocked(lockedOutNodeKey) }
        guard isRunning, let node else { throw BridgeError.offline }
        return try await withThrowingTaskGroup(of: TailnetConnection.self) { group in
            group.addTask {
                do {
                    return try await node.connect(to: host, port: port)
                } catch {
                    throw BridgeError.tailnetFailed(String(describing: error))
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw BridgeError.tailnetFailed("연결 시간 초과 (15초)")
            }
            defer { group.cancelAll() }
            guard let connection = try await group.next() else { throw BridgeError.offline }
            return connection
        }
    }

    func resetIdentity() async {
        guard !resetting else { return }
        resetting = true
        defer { resetting = false }
        state = .stopped
        tailnetLock = TailnetLockStatus()
        supervisor?.cancel()
        await supervisor?.value
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            state = .failed("Swiftail 기기 정보를 삭제하지 못했습니다.")
        }
    }
}
