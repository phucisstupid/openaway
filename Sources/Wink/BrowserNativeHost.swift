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

    private struct FileStamp: Equatable, Sendable {
        let inode: UInt64
        let mtimeSec: Int
        let mtimeNsec: Int
        let size: Int64

        static func capture(at url: URL) -> FileStamp? {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            return FileStamp(
                inode: info.st_ino,
                mtimeSec: info.st_mtimespec.tv_sec,
                mtimeNsec: info.st_mtimespec.tv_nsec,
                size: info.st_size
            )
        }
    }

    /// Metadata snapshot of Wink-owned files so the native host avoids self-waking on its own report writes.
    private struct HostFilesStamp: Equatable, Sendable {
        let state: FileStamp?
        let host: FileStamp?
        let wrapper: FileStamp?

        static func capture(state: URL, host: URL, wrapper: URL) -> HostFilesStamp {
            HostFilesStamp(
                state: FileStamp.capture(at: state),
                host: FileStamp.capture(at: host),
                wrapper: FileStamp.capture(at: wrapper)
            )
        }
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
                let fd = Darwin.open(directory.path, O_EVTONLY)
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

    static func run(for browser: SupportedBrowser) {
        let files = BrowserBridgeFiles()
        let wrapper = files.wrapper(for: browser)
        guard FileManager.default.isExecutableFile(atPath: wrapper.path) else { return }
        signal(SIGPIPE, SIG_IGN)
        let report = files.report(for: browser, connection: UUID())
        defer { try? FileManager.default.removeItem(at: report) }
        let inbox = Inbox()
        let watcher = DirectoryWatcher()
        defer { watcher.stop() }
        DispatchQueue(label: "org.wink.browser.input").async {
            let inputDecoder = JSONDecoder()
            defer { inbox.close() }
            let handle = FileHandle.standardInput
            while let payload = try? BrowserNativeMessage.read(from: handle) {
                guard let input = try? inputDecoder.decode(Input.self, from: payload) else { continue }
                if input.type == "hello" {
                    inbox.requestSync()
                } else if input.type == "activeDomain" {
                    inbox.setDomain(input.domain.flatMap(BrowserDomain.normalize), at: Date())
                }
            }
        }

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var lastSentState: BrowserBridgeState?
        var lastStateWrite = Date.distantPast
        var lastWrittenDomain: String?
        var lastReportWrite = Date.distantPast
        while inbox.isOpen && FileManager.default.isExecutableFile(atPath: wrapper.path) {
            inbox.clearWakeup()
            let stamp = HostFilesStamp.capture(state: files.state, host: files.host, wrapper: wrapper)
            watcher.recordStamp(stamp)
            watcher.startIfNeeded(
                directory: files.directory,
                stateURL: files.state,
                hostURL: files.host,
                wrapperURL: wrapper
            ) {
                inbox.signalWakeup()
            }
            let now = Date()
            let state: BrowserBridgeState
            if let published = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state, decoder: decoder),
                published.isCurrent(at: now)
            {
                state = published
            } else if let host = BrowserBridgeFiles.read(BrowserHostHeartbeat.self, at: files.host, decoder: decoder),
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
                    try FileHandle.standardOutput.write(
                        contentsOf: BrowserNativeMessage.frame(state, encoder: encoder))
                    lastSentState = state
                    lastStateWrite = now
                } catch {
                    return
                }
            }
            if let domain {
                if domain != lastWrittenDomain || abs(now.timeIntervalSince(lastReportWrite)) >= 1.5 {
                    try? BrowserBridgeFiles.write(
                        BrowserDomainReport(date: now, hostname: domain, changedAt: changedAt ?? now),
                        at: report,
                        encoder: encoder)
                    lastWrittenDomain = domain
                    lastReportWrite = now
                }
            } else if lastWrittenDomain != nil || FileManager.default.fileExists(atPath: report.path) {
                try? FileManager.default.removeItem(at: report)
                lastWrittenDomain = nil
                lastReportWrite = .distantPast
            }
            let waitSeconds: Double
            if state.connected {
                let leaseExpiry = Date(timeIntervalSince1970: state.expiresAt / 1_000)
                let nextHeartbeat = lastStateWrite.addingTimeInterval(1.5)
                let nextReport = domain != nil ? lastReportWrite.addingTimeInterval(1.5) : Date.distantFuture
                let target = min(leaseExpiry, min(nextHeartbeat, nextReport))
                waitSeconds = min(5.0, max(0.05, target.timeIntervalSince(now)))
            } else {
                waitSeconds = watcher.isWatching ? 5.0 : 2.0
            }
            inbox.wait(timeout: .milliseconds(Int(waitSeconds * 1_000)))
        }
    }
}
