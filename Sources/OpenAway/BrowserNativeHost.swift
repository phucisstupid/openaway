import Darwin
import Foundation
import OpenAwayCore

enum BrowserNativeMessage {
    static func read(from handle: FileHandle) throws -> Data? {
        guard let size = try read(4, from: handle) else { return nil }
        let count = size.enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset * 8)) }
        guard (1...4_096).contains(count) else { return nil }
        return try read(count, from: handle)
    }

    private static func read(_ count: Int, from handle: FileHandle) throws -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else { return nil }
            data.append(chunk)
        }
        return data
    }

    static func frame(_ value: some Encodable) throws -> Data {
        let payload = try JSONEncoder().encode(value)
        guard payload.count <= 1_048_576 else { throw CocoaError(.coderInvalidValue) }
        var size = UInt32(payload.count).littleEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }
        frame.append(payload)
        return frame
    }
}

enum BrowserNativeHost {
    private struct Input: Decodable {
        let type: String
        let domain: String?
    }

    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private let wakeup = DispatchSemaphore(value: 0)
        private var tracking = false
        private var lastDomain: String?
        private var domainChangedAt: Date?
        private var ended = false
        private var forceSend = true
        private var wakeupPending = false

        var isOpen: Bool { lock.withLock { !ended } }

        func signalWakeup() {
            let shouldSignal: Bool = lock.withLock {
                guard !wakeupPending else { return false }
                wakeupPending = true
                return true
            }
            if shouldSignal { wakeup.signal() }
        }

        func clearWakeup() {
            lock.withLock { wakeupPending = false }
        }

        func wait(timeout: DispatchTimeInterval) {
            _ = wakeup.wait(timeout: .now() + timeout)
        }

        func requestSync() {
            let shouldSignal: Bool = lock.withLock {
                forceSend = true
                guard !wakeupPending else { return false }
                wakeupPending = true
                return true
            }
            if shouldSignal { wakeup.signal() }
        }

        func setDomain(_ domain: String?, at now: Date) {
            let shouldSignal: Bool = lock.withLock {
                guard tracking, domain != lastDomain else { return false }
                lastDomain = domain
                domainChangedAt = domain == nil ? nil : now
                guard !wakeupPending else { return false }
                wakeupPending = true
                return true
            }
            if shouldSignal { wakeup.signal() }
        }

        func snapshot(tracking: Bool) -> (domain: String?, changedAt: Date?, forceSend: Bool) {
            lock.withLock {
                self.tracking = tracking
                if !tracking {
                    lastDomain = nil
                    domainChangedAt = nil
                }
                let force = forceSend
                forceSend = false
                return (lastDomain, domainChangedAt, force)
            }
        }

        func close() {
            let shouldSignal: Bool = lock.withLock {
                ended = true
                guard !wakeupPending else { return false }
                wakeupPending = true
                return true
            }
            if shouldSignal { wakeup.signal() }
        }
    }

    private final class DirectoryWatcher {
        private var source: DispatchSourceFileSystemObject?
        private let queue = DispatchQueue(label: "org.openaway.browser.watch")

        func startIfNeeded(directory: URL, onChange: @escaping @Sendable () -> Void) {
            guard source == nil else { return }
            let fd = Darwin.open(directory.path, O_EVTONLY)
            guard fd >= 0 else { return }
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: queue)
            watch.setEventHandler(handler: onChange)
            watch.setCancelHandler { Darwin.close(fd) }
            watch.resume()
            source = watch
        }

        func stop() {
            source?.cancel()
            source = nil
        }

        deinit { stop() }
    }

    static func run(for browser: SupportedBrowser, files: BrowserBridgeFiles = BrowserBridgeFiles()) {
        let wrapper = files.wrapper(for: browser)
        guard FileManager.default.isExecutableFile(atPath: wrapper.path) else { return }
        signal(SIGPIPE, SIG_IGN)
        let report = files.report(for: browser, connection: UUID())
        defer { try? FileManager.default.removeItem(at: report) }
        let inbox = Inbox()
        let watcher = DirectoryWatcher()
        defer { watcher.stop() }
        DispatchQueue(label: "org.openaway.browser.input").async {
            defer { inbox.close() }
            let handle = FileHandle.standardInput
            while let payload = try? BrowserNativeMessage.read(from: handle) {
                guard let input = try? JSONDecoder().decode(Input.self, from: payload) else { continue }
                if input.type == "hello" {
                    inbox.requestSync()
                } else if input.type == "activeDomain" {
                    inbox.setDomain(input.domain.flatMap(BrowserDomain.normalize), at: Date())
                }
            }
        }

        var lastSentState: BrowserBridgeState?
        var lastStateWrite = Date.distantPast
        var lastWrittenDomain: String?
        var lastReportWrite = Date.distantPast
        while inbox.isOpen && FileManager.default.isExecutableFile(atPath: wrapper.path) {
            inbox.clearWakeup()
            watcher.startIfNeeded(directory: files.directory) { inbox.signalWakeup() }
            let now = Date()
            let state: BrowserBridgeState
            if let published = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                published.isCurrent(at: now)
            {
                state = published
            } else if let host = BrowserBridgeFiles.read(BrowserHostHeartbeat.self, at: files.host),
                host.isCurrent(at: now)
            {
                state = BrowserBridgeState(
                    connected: true, tracking: false, blocking: false, blockAll: false, domains: [],
                    expiresAt: host.expiresAt)
            } else {
                state = BrowserBridgeState(
                    connected: false, tracking: false, blocking: false, blockAll: false, domains: [], expiresAt: 0)
            }
            let (domain, changedAt, forceSend) = inbox.snapshot(tracking: state.tracking)
            let stateChanged =
                lastSentState?.connected != state.connected || lastSentState?.tracking != state.tracking
                || lastSentState?.blocking != state.blocking || lastSentState?.blockAll != state.blockAll
                || lastSentState?.domains != state.domains
            let leaseShortened = state.connected && state.expiresAt < (lastSentState?.expiresAt ?? state.expiresAt)
            let needsLeaseRefresh = state.connected && abs(now.timeIntervalSince(lastStateWrite)) >= 1.5
            if forceSend || stateChanged || leaseShortened || needsLeaseRefresh {
                do {
                    try FileHandle.standardOutput.write(contentsOf: BrowserNativeMessage.frame(state))
                    lastSentState = state
                    lastStateWrite = now
                } catch {
                    return
                }
            }
            if let domain {
                if domain != lastWrittenDomain || abs(now.timeIntervalSince(lastReportWrite)) >= 1.5 {
                    try? BrowserBridgeFiles.write(
                        BrowserDomainReport(date: now, hostname: domain, changedAt: changedAt ?? now), at: report)
                    lastWrittenDomain = domain
                    lastReportWrite = now
                }
            } else if lastWrittenDomain != nil || FileManager.default.fileExists(atPath: report.path) {
                try? FileManager.default.removeItem(at: report)
                lastWrittenDomain = nil
                lastReportWrite = .distantPast
            }
            let waitInterval: DispatchTimeInterval = state.connected ? .milliseconds(500) : .seconds(1)
            inbox.wait(timeout: waitInterval)
        }
    }
}
