import Darwin
import Foundation
import WinkCore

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

    static func frame(_ value: some Encodable, encoder: JSONEncoder? = nil) throws -> Data {
        let payload = try (encoder ?? JSONEncoder()).encode(value)
        guard payload.count <= 1_048_576 else { throw CocoaError(.coderInvalidValue) }
        var size = UInt32(payload.count).littleEndian
        var frame = Data()
        frame.reserveCapacity(4 + payload.count)
        withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }
}

enum BrowserNativeHost {
    private struct Input: Decodable {
        let type: String
        let domain: String?
    }

    /// Metadata snapshot of Wink-owned files so the native host avoids self-waking on its own report writes.
    private struct HostFilesStamp: Equatable, Sendable {
        let state: BrowserFileStamp?
        let host: BrowserFileStamp?
        let wrapper: BrowserFileStamp?

        static func capture(state: URL, host: URL, wrapper: URL) -> HostFilesStamp {
            HostFilesStamp(
                state: BrowserFileStamp.captureRegular(at: state),
                host: BrowserFileStamp.captureRegular(at: host),
                wrapper: BrowserFileStamp.captureRegular(at: wrapper)
            )
        }
    }

    private static func isExecutableFile(at url: URL) -> Bool {
        BrowserBridgeFiles.isExecutableRegularFile(at: url)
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
            lock.withLock {
                guard !wakeupPending else { return }
                wakeupPending = true
                wakeup.signal()
            }
        }

        func clearWakeup() {
            lock.withLock {
                while wakeup.wait(timeout: .now()) == .success {}
                wakeupPending = false
            }
        }

        func wait(timeout: DispatchTimeInterval) {
            let shouldWait: Bool = lock.withLock { !ended && !wakeupPending }
            guard shouldWait else { return }
            _ = wakeup.wait(timeout: .now() + timeout)
        }

        func requestSync() {
            lock.withLock {
                forceSend = true
                guard !wakeupPending else { return }
                wakeupPending = true
                wakeup.signal()
            }
        }

        func setDomain(_ domain: String?, at now: Date) {
            lock.withLock {
                guard tracking, domain != lastDomain else { return }
                lastDomain = domain
                domainChangedAt = domain == nil ? nil : now
                guard !wakeupPending else { return }
                wakeupPending = true
                wakeup.signal()
            }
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
            lock.withLock {
                ended = true
                guard !wakeupPending else { return }
                wakeupPending = true
                wakeup.signal()
            }
        }
    }

    private final class DirectoryWatcher: @unchecked Sendable {
        private let lock = NSLock()
        private let queue = DispatchQueue(label: "org.wink.browser.watch", qos: .utility)
        private var source: DispatchSourceFileSystemObject?
        private var generation: UInt64 = 0
        private var lastStamp: HostFilesStamp?

        var isWatching: Bool {
            lock.withLock { source != nil }
        }

        func recordStamp(_ stamp: HostFilesStamp) {
            lock.withLock { lastStamp = stamp }
        }

        func startIfNeeded(
            directory: URL,
            stateURL: URL,
            hostURL: URL,
            wrapperURL: URL,
            onChange: @escaping @Sendable () -> Void
        ) {
            lock.withLock {
                guard source == nil else { return }
                let fd: Int32 = BrowserBridgeFiles.withFileSystemPath(of: directory) { path in
                    guard let path else { return -1 }
                    return Darwin.open(path, O_EVTONLY | O_CLOEXEC)
                }
                guard fd >= 0 else { return }
                generation &+= 1
                let currentGeneration = generation
                let watch = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd,
                    eventMask: [.write, .delete, .rename],
                    queue: queue
                )
                watch.setEventHandler { [weak self] in
                    guard let self else { return }
                    var cancelledSource: DispatchSourceFileSystemObject?
                    var unlinked = false
                    var stillActive = false
                    self.lock.withLock {
                        guard self.generation == currentGeneration, let activeSource = self.source else { return }
                        stillActive = true
                        let events = activeSource.data
                        if events.contains(.delete) || events.contains(.rename) {
                            unlinked = true
                            cancelledSource = activeSource
                            self.source = nil
                            self.lastStamp = nil
                        }
                    }
                    guard stillActive else { return }
                    if let cancelledSource {
                        cancelledSource.cancel()
                    }
                    if unlinked {
                        onChange()
                        return
                    }
                    let current = HostFilesStamp.capture(state: stateURL, host: hostURL, wrapper: wrapperURL)
                    let hostFilesChanged: Bool = self.lock.withLock {
                        guard self.generation == currentGeneration, self.lastStamp != current else { return false }
                        self.lastStamp = current
                        return true
                    }
                    if hostFilesChanged {
                        onChange()
                    }
                }
                watch.setCancelHandler { Darwin.close(fd) }
                source = watch
                watch.resume()
            }
        }

        func stop() {
            let oldSource: DispatchSourceFileSystemObject? = lock.withLock {
                generation &+= 1
                let existing = source
                source = nil
                lastStamp = nil
                return existing
            }
            oldSource?.cancel()
        }

        deinit { stop() }
    }

    static func shouldForwardState(
        _ state: BrowserBridgeState,
        lastSent: BrowserBridgeState?,
        forceSend: Bool
    ) -> Bool {
        if forceSend { return true }
        let stateChanged =
            lastSent?.connected != state.connected || lastSent?.tracking != state.tracking
            || lastSent?.blocking != state.blocking || lastSent?.blockAll != state.blockAll
            || lastSent?.domains != state.domains
        let leaseUpdated = state.connected && state.expiresAt != lastSent?.expiresAt
        return stateChanged || leaseUpdated
    }

    static func nextWaitSeconds(
        state: BrowserBridgeState,
        lastSent: BrowserBridgeState?,
        domain: String?,
        lastReportWrite: Date,
        isWatching: Bool,
        now: Date
    ) -> Double {
        guard state.connected else {
            return isWatching ? 5.0 : 2.0
        }
        let activeExpiresAt =
            if let lastSent, lastSent.connected {
                min(state.expiresAt, lastSent.expiresAt)
            } else {
                state.expiresAt
            }
        let leaseExpiry = Date(timeIntervalSince1970: activeExpiresAt / 1_000)
        // Keep report heartbeats well within the 3-second freshness window while aligning with Wink's 2s cadence.
        let nextReport = domain != nil ? lastReportWrite.addingTimeInterval(2.0) : Date.distantFuture
        let target = min(leaseExpiry, nextReport)
        return min(5.0, max(0.05, target.timeIntervalSince(now)))
    }

    static func run(for browser: SupportedBrowser) {
        let files = BrowserBridgeFiles()
        let wrapper = files.wrapper(for: browser)
        guard isExecutableFile(at: wrapper) else { return }
        signal(SIGPIPE, SIG_IGN)
        let report = files.report(for: browser, connection: UUID())
        defer { BrowserBridgeFiles.unlinkIfPresent(report) }
        let inbox = Inbox()
        let watcher = DirectoryWatcher()
        defer { watcher.stop() }
        DispatchQueue(label: "org.wink.browser.input").async {
            let inputDecoder = JSONDecoder()
            defer { inbox.close() }
            let handle = FileHandle.standardInput
            while true {
                let keepReading: Bool = autoreleasepool {
                    guard let payload = try? BrowserNativeMessage.read(from: handle) else { return false }
                    if let input = try? inputDecoder.decode(Input.self, from: payload) {
                        if input.type == "hello" {
                            inbox.requestSync()
                        } else if input.type == "activeDomain" {
                            inbox.setDomain(input.domain.flatMap(BrowserDomain.normalize), at: Date())
                        }
                    }
                    return true
                }
                if !keepReading { break }
            }
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var cachedState: (stamp: BrowserFileStamp, value: BrowserBridgeState?)?
        var cachedHost: (stamp: BrowserFileStamp, value: BrowserHostHeartbeat?)?
        var lastSentState: BrowserBridgeState?
        var lastWrittenDomain: String?
        var lastReportWrite = Date.distantPast
        var reportWritten = false
        while inbox.isOpen && isExecutableFile(at: wrapper) {
            let keepRunning: Bool = autoreleasepool {
                inbox.clearWakeup()
                watcher.startIfNeeded(
                    directory: files.directory,
                    stateURL: files.state,
                    hostURL: files.host,
                    wrapperURL: wrapper
                ) {
                    inbox.signalWakeup()
                }
                let stamp = HostFilesStamp.capture(state: files.state, host: files.host, wrapper: wrapper)
                watcher.recordStamp(stamp)
                let now = Date()
                let publishedState: BrowserBridgeState?
                if let stateStamp = stamp.state {
                    if let cached = cachedState, cached.stamp == stateStamp {
                        publishedState = cached.value
                    } else if let readResult = BrowserBridgeFiles.readBoundedRegularDataWithStamp(
                        at: files.state, maxBytes: 65_536)
                    {
                        let decoded = try? decoder.decode(BrowserBridgeState.self, from: readResult.data)
                        cachedState = (readResult.stamp, decoded)
                        publishedState = decoded
                    } else {
                        cachedState = nil
                        publishedState = nil
                    }
                } else {
                    cachedState = nil
                    publishedState = nil
                }
                let state: BrowserBridgeState
                if let publishedState, publishedState.isCurrent(at: now) {
                    state = publishedState
                } else {
                    let hostHeartbeat: BrowserHostHeartbeat?
                    if let hostStamp = stamp.host {
                        if let cached = cachedHost, cached.stamp == hostStamp {
                            hostHeartbeat = cached.value
                        } else if let readResult = BrowserBridgeFiles.readBoundedRegularDataWithStamp(
                            at: files.host, maxBytes: 65_536)
                        {
                            let decoded = try? decoder.decode(BrowserHostHeartbeat.self, from: readResult.data)
                            cachedHost = (readResult.stamp, decoded)
                            hostHeartbeat = decoded
                        } else {
                            cachedHost = nil
                            hostHeartbeat = nil
                        }
                    } else {
                        cachedHost = nil
                        hostHeartbeat = nil
                    }
                    if let hostHeartbeat, hostHeartbeat.isCurrent(at: now) {
                        state = BrowserBridgeState(
                            connected: true, tracking: false, blocking: false, blockAll: false, domains: [],
                            expiresAt: hostHeartbeat.expiresAt)
                    } else {
                        state = BrowserBridgeState(
                            connected: false, tracking: false, blocking: false, blockAll: false, domains: [],
                            expiresAt: 0)
                    }
                }
                let (domain, changedAt, forceSend) = inbox.snapshot(tracking: state.tracking)
                if shouldForwardState(state, lastSent: lastSentState, forceSend: forceSend) {
                    do {
                        try FileHandle.standardOutput.write(
                            contentsOf: BrowserNativeMessage.frame(state, encoder: encoder))
                        lastSentState = state
                    } catch {
                        return false
                    }
                }
                if let domain {
                    if domain != lastWrittenDomain || abs(now.timeIntervalSince(lastReportWrite)) >= 1.5 {
                        lastReportWrite = now
                        if (try? BrowserBridgeFiles.write(
                            BrowserDomainReport(date: now, hostname: domain, changedAt: changedAt ?? now),
                            at: report,
                            encoder: encoder)) != nil
                        {
                            lastWrittenDomain = domain
                            reportWritten = true
                        }
                    }
                } else if reportWritten || lastWrittenDomain != nil {
                    BrowserBridgeFiles.unlinkIfPresent(report)
                    lastWrittenDomain = nil
                    lastReportWrite = .distantPast
                    reportWritten = false
                }
                let waitSeconds = nextWaitSeconds(
                    state: state, lastSent: lastSentState, domain: domain,
                    lastReportWrite: lastReportWrite, isWatching: watcher.isWatching, now: now)
                inbox.wait(timeout: .milliseconds(Int(ceil(waitSeconds * 1_000))))
                return true
            }
            if !keepRunning { return }
        }
    }
}
