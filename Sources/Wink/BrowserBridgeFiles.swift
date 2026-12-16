import Darwin
import Foundation
import WinkCore

struct BrowserBridgeState: Codable, Equatable {
    var type = "state"
    var connected = true
    let tracking: Bool
    let blocking: Bool
    var blockAll = false
    let domains: [String]
    let expiresAt: Double

    func isCurrent(at date: Date) -> Bool {
        let remaining = expiresAt - date.timeIntervalSince1970 * 1_000
        return type == "state" && connected && remaining > 0 && remaining <= 8_000
    }
}

extension BrowserBridgeState {
    private enum CodingKeys: String, CodingKey {
        case type, connected, tracking, blocking, blockAll, domains, expiresAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            type: try values.decode(String.self, forKey: .type),
            connected: try values.decodeIfPresent(Bool.self, forKey: .connected) ?? true,
            tracking: try values.decode(Bool.self, forKey: .tracking),
            blocking: try values.decode(Bool.self, forKey: .blocking),
            blockAll: try values.decodeIfPresent(Bool.self, forKey: .blockAll) ?? false,
            domains: try values.decode([String].self, forKey: .domains),
            expiresAt: try values.decode(Double.self, forKey: .expiresAt))
    }
}

struct BrowserHostHeartbeat: Codable, Equatable {
    let expiresAt: Double

    func isCurrent(at date: Date) -> Bool {
        let remaining = expiresAt - date.timeIntervalSince1970 * 1_000
        return remaining > 0 && remaining <= 8_000
    }
}

struct BrowserDomainReport: Codable {
    let date: Date
    let hostname: String
    let changedAt: Date?
}

struct BrowserBridgeFiles {
    static let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    let directory: URL
    var state: URL { directory.appendingPathComponent("state.json") }
    var host: URL { directory.appendingPathComponent("host.json") }

    init(applicationSupport: URL = Self.applicationSupport) {
        self.init(dataDirectory: applicationSupport.appendingPathComponent("org.wink.Wink", isDirectory: true))
    }

    init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("browser", isDirectory: true)
    }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func wrapper(for browser: SupportedBrowser) -> URL {
        directory.appendingPathComponent("wink-\(browser.rawValue)")
    }

    var hasRegisteredBrowser: Bool {
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        return SupportedBrowser.allCases.contains {
            FileManager.default.isExecutableFile(atPath: wrapper(for: $0).path)
        }
    }

    func report(for browser: SupportedBrowser, connection: UUID) -> URL {
        directory.appendingPathComponent("\(browser.rawValue)-\(connection.uuidString).json")
    }

    func reports() -> [(browser: SupportedBrowser, url: URL)] {
        let paths =
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return paths.compactMap { url in
            let name = url.lastPathComponent
            guard name.hasSuffix(".json"), let dash = name.firstIndex(of: "-"),
                let browser = SupportedBrowser(rawValue: String(name[..<dash])),
                UUID(uuidString: String(name[name.index(after: dash)...].dropLast(5))) != nil,
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { return nil }
            return (browser, url)
        }
    }

    func directoryModTime() -> (sec: Int, nsec: Int)? {
        var info = stat()
        guard stat(directory.path, &info) == 0 else { return nil }
        return (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }

    static func write<T: Encodable>(_ payload: T, at url: URL, encoder: JSONEncoder? = nil) throws {
        let data = try (encoder ?? JSONEncoder()).encode(payload)
        try data.write(to: url, options: .atomic)
    }

    static func readBoundedRegularData(at url: URL, maxBytes: Int) -> Data? {
        guard maxBytes >= 0, maxBytes < Int.max else { return nil }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
            (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
            info.st_size >= 0,
            info.st_size <= Int64(maxBytes)
        else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let payload = try? handle.read(upToCount: maxBytes + 1), payload.count <= maxBytes else {
            return nil
        }
        return payload
    }

    static func read<T: Decodable>(_ type: T.Type, at url: URL, decoder: JSONDecoder? = nil) -> T? {
        guard let payload = readBoundedRegularData(at: url, maxBytes: 65_536) else { return nil }
        return try? (decoder ?? JSONDecoder()).decode(type, from: payload)
    }
}

/// Tracks browser registration mutations across `BrowserConnection` and directory delete/rename events.
final class BrowserRegistrationTracker: @unchecked Sendable {
    static let shared = BrowserRegistrationTracker()

    private let lock = NSLock()
    private var generation: UInt64 = 0

    var current: UInt64 {
        lock.withLock { generation }
    }

    func bump() {
        lock.withLock { generation &+= 1 }
    }
}

/// Watches the browser bridge directory for domain-report writes and directory delete/rename events.
private final class BrowserDirectoryWatcher: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "org.wink.browser.dir", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var generation: UInt64 = 0
    private var isDirtyFlag = true

    var isWatching: Bool {
        lock.withLock { source != nil }
    }

    var isDirty: Bool {
        lock.withLock { isDirtyFlag }
    }

    func clearDirty() {
        lock.withLock { isDirtyFlag = false }
    }

    func start(path: String, onDeleteOrRename: @escaping @Sendable () -> Void) {
        lock.withLock {
            guard source == nil else { return }
            let fd = Darwin.open(path, O_EVTONLY)
            guard fd >= 0 else { return }
            generation &+= 1
            let currentGeneration = generation
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename],
                queue: queue
            )
            watcher.setEventHandler { [weak self] in
                guard let self else { return }
                var cancelledSource: DispatchSourceFileSystemObject?
                var unlinked = false
                self.lock.withLock {
                    guard self.generation == currentGeneration, let activeSource = self.source else { return }
                    self.isDirtyFlag = true
                    let events = activeSource.data
                    if events.contains(.delete) || events.contains(.rename) {
                        unlinked = true
                        cancelledSource = activeSource
                        self.source = nil
                    }
                }
                if let cancelledSource {
                    cancelledSource.cancel()
                }
                if unlinked {
                    onDeleteOrRename()
                }
            }
            watcher.setCancelHandler {
                Darwin.close(fd)
            }
            source = watcher
            watcher.resume()
        }
    }

    func stop() {
        let oldSource: DispatchSourceFileSystemObject? = lock.withLock {
            generation &+= 1
            let existing = source
            source = nil
            isDirtyFlag = true
            return existing
        }
        oldSource?.cancel()
    }

    deinit {
        stop()
    }
}

@MainActor
final class BrowserBridge {
    private static let heartbeatInterval: TimeInterval = 2.0

    private let files: BrowserBridgeFiles?
    private let watcher = BrowserDirectoryWatcher()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var lastState: BrowserBridgeState?
    private var lastWrite = Date.distantPast
    private var lastHostWrite = Date.distantPast
    private var lastHostAttempt = Date.distantPast
    private var lastCleanup = Date.distantPast
    private var checkedInactiveState = false
    private var directoryPrepared = false
    private var cachedRegistration: (hasRegistered: Bool, generation: UInt64)?
    private struct DomainCache {
        var mtime: (sec: Int, nsec: Int)?
        var urls: [SupportedBrowser: [URL]] = [:]
        var reports: [SupportedBrowser: [BrowserDomainReport]] = [:]
    }
    private var domainCache = DomainCache()

    init(dataDirectory: URL?) {
        files = dataDirectory.map { BrowserBridgeFiles(dataDirectory: $0) }
    }

    var hasRegisteredBrowser: Bool {
        checkHasRegisteredBrowser()
    }

    func invalidateRegistrationCache() {
        cachedRegistration = nil
    }

    /// Returns the next heartbeat write deadline derived from the actual last write timestamp,
    /// or `nil` when no browser is registered.
    func nextHeartbeatDate(now: Date = Date()) -> Date? {
        guard files != nil, hasRegisteredBrowser else { return nil }
        let base: Date
        if lastState != nil {
            base = lastWrite
        } else if lastHostWrite != .distantPast {
            base = lastHostWrite
        } else if lastHostAttempt != .distantPast {
            base = lastHostAttempt
        } else if lastWrite != .distantPast {
            base = lastWrite
        } else {
            return now
        }
        if base == .distantPast || abs(now.timeIntervalSince(base)) >= Self.heartbeatInterval {
            return now
        }
        return base.addingTimeInterval(Self.heartbeatInterval)
    }

    private func checkHasRegisteredBrowser() -> Bool {
        guard let files else { return false }
        let generation = BrowserRegistrationTracker.shared.current
        if let cached = cachedRegistration, cached.generation == generation {
            return cached.hasRegistered
        }
        let hasRegistered = files.hasRegisteredBrowser
        cachedRegistration = (hasRegistered, generation)
        if hasRegistered {
            watcher.start(path: files.directory.path) {
                BrowserRegistrationTracker.shared.bump()
            }
        } else {
            watcher.stop()
            directoryPrepared = false
        }
        return hasRegistered
    }

    private func writeFile<T: Encodable>(_ payload: T, to url: URL, files: BrowserBridgeFiles) -> Bool {
        if directoryPrepared, (try? BrowserBridgeFiles.write(payload, at: url, encoder: encoder)) != nil {
            return true
        }
        do {
            try files.prepare()
            try BrowserBridgeFiles.write(payload, at: url, encoder: encoder)
            directoryPrepared = true
            return true
        } catch {
            directoryPrepared = false
            return false
        }
    }

    func publish(
        preferences: BrowserPreferences, tracksScreenTime: Bool, resting: Bool,
        strict: Bool = false, strictDeadline: Date? = nil, now: Date = Date()
    ) {
        guard let files else { return }
        guard checkHasRegisteredBrowser() else {
            if lastState != nil || lastHostWrite != .distantPast || !checkedInactiveState {
                try? FileManager.default.removeItem(at: files.state)
                try? FileManager.default.removeItem(at: files.host)
                lastState = nil
                lastWrite = .distantPast
                lastHostWrite = .distantPast
                lastHostAttempt = .distantPast
                checkedInactiveState = true
                directoryPrepared = false
                clearReports()
            }
            return
        }
        let tracking = preferences.tracksDomains && tracksScreenTime
        let blocking = resting && preferences.blocksDomains && !preferences.blockedDomains.isEmpty
        let domains = blocking ? preferences.blockedDomains : []
        let blockAll = resting && strict && (strictDeadline.map { $0 > now } ?? true)
        guard tracking || blocking || blockAll else {
            let hadState = lastState != nil || !checkedInactiveState
            if hadState || abs(now.timeIntervalSince(lastHostWrite)) >= Self.heartbeatInterval {
                let heartbeat = BrowserHostHeartbeat(expiresAt: now.addingTimeInterval(6).timeIntervalSince1970 * 1_000)
                lastHostAttempt = now
                if writeFile(heartbeat, to: files.host, files: files) {
                    lastHostWrite = now
                } else {
                    lastHostWrite = .distantPast
                }
            }
            if hadState {
                let shouldClearReports = lastState?.tracking != false || !checkedInactiveState
                try? FileManager.default.removeItem(at: files.state)
                lastState = nil
                lastWrite = .distantPast
                checkedInactiveState = true
                if shouldClearReports { clearReports() }
            }
            return
        }
        let heartbeatDeadline = now.addingTimeInterval(6)
        let leaseDeadline = blockAll ? min(heartbeatDeadline, strictDeadline ?? heartbeatDeadline) : heartbeatDeadline
        let expiresAt = leaseDeadline.timeIntervalSince1970 * 1_000
        let shortenedStrictLease = blockAll && expiresAt < (lastState?.expiresAt ?? expiresAt)
        let changed =
            lastState?.tracking != tracking || lastState?.blocking != blocking || lastState?.domains != domains
            || lastState?.blockAll != blockAll || shortenedStrictLease
        guard changed || abs(now.timeIntervalSince(lastWrite)) >= Self.heartbeatInterval else { return }
        let state = BrowserBridgeState(
            tracking: tracking, blocking: blocking, blockAll: blockAll, domains: domains, expiresAt: expiresAt)
        let shouldClearReports = !tracking && lastState?.tracking != false
        if writeFile(state, to: files.state, files: files) {
            if lastHostWrite != .distantPast || FileManager.default.fileExists(atPath: files.host.path) {
                try? FileManager.default.removeItem(at: files.host)
            }
            lastState = state
            checkedInactiveState = false
            lastHostWrite = .distantPast
            lastHostAttempt = .distantPast
            if shouldClearReports { clearReports() }
        } else if changed {
            try? FileManager.default.removeItem(at: files.state)
            lastState = nil
            lastHostWrite = .distantPast
            lastHostAttempt = now
            clearReports()
        }
        lastWrite = now
    }

    func activeDomain(bundleID: String, now: Date, recordedEnd: Date? = nil) -> String? {
        guard let files, let browser = SupportedBrowser.allCases.first(where: { $0.bundleIdentifier == bundleID })
        else {
            return nil
        }
        let cleanup = abs(now.timeIntervalSince(lastCleanup)) >= 60
        let currentMTime = files.directoryModTime()
        let sameMTime: Bool =
            if let currentMTime, let cachedMTime = domainCache.mtime {
                currentMTime == cachedMTime
            } else {
                false
            }
        if cleanup || !sameMTime || watcher.isDirty || !watcher.isWatching {
            watcher.clearDirty()
            if cleanup { lastCleanup = now }
            // Share one directory listing across browsers and the periodic cleanup.
            domainCache = DomainCache(mtime: currentMTime)
            for (candidate, url) in files.reports() {
                if cleanup,
                    let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate, now.timeIntervalSince(modified) > 60
                {
                    try? FileManager.default.removeItem(at: url)
                    continue
                }
                domainCache.urls[candidate, default: []].append(url)
            }
        }
        // Other browsers' reports are often replaced before they ever become foreground.
        if domainCache.reports[browser] == nil {
            domainCache.reports[browser] = domainCache.urls.removeValue(forKey: browser)?.compactMap {
                BrowserBridgeFiles.read(BrowserDomainReport.self, at: $0, decoder: decoder)
            }
        }

        let latest = (domainCache.reports[browser] ?? []).lazy
            .filter { abs(now.timeIntervalSince($0.date)) <= 3 }
            .max { ($0.changedAt ?? $0.date) < ($1.changedAt ?? $1.date) }
        guard let latest else { return nil }
        // A fresh heartbeat can describe a tab opened after the idle cutoff.
        if let recordedEnd, recordedEnd < now, (latest.changedAt ?? latest.date) > recordedEnd { return nil }
        return BrowserDomain.normalize(latest.hostname)
    }

    func clearReports() {
        domainCache = DomainCache()
        guard let files else { return }
        for report in files.reports() { try? FileManager.default.removeItem(at: report.url) }
    }

    func stop() {
        watcher.stop()
        cachedRegistration = nil
        directoryPrepared = false
        if let files {
            try? FileManager.default.removeItem(at: files.state)
            try? FileManager.default.removeItem(at: files.host)
        }
        lastState = nil
        lastWrite = .distantPast
        lastHostWrite = .distantPast
        lastHostAttempt = .distantPast
        checkedInactiveState = false
        clearReports()
    }

    static func smokeCheck() -> Bool {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("Wink-browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: support) }
        let files = BrowserBridgeFiles(applicationSupport: support)
        let bridge = BrowserBridge(dataDirectory: files.directory.deletingLastPathComponent())
        defer { bridge.stop() }
        do {
            // Publishing without any registered browser creates neither directory nor files.
            let initialNow = Date()
            var unregisteredPreferences = BrowserPreferences()
            unregisteredPreferences.tracksDomains = true
            bridge.publish(
                preferences: unregisteredPreferences, tracksScreenTime: false, resting: false, now: initialNow)
            bridge.publish(
                preferences: unregisteredPreferences, tracksScreenTime: true, resting: true, strict: true,
                now: initialNow)
            guard !files.hasRegisteredBrowser, !bridge.hasRegisteredBrowser,
                bridge.nextHeartbeatDate(now: initialNow) == nil,
                !FileManager.default.fileExists(atPath: files.directory.path),
                !FileManager.default.fileExists(atPath: files.host.path),
                !FileManager.default.fileExists(atPath: files.state.path)
            else { return false }

            for browser in [SupportedBrowser.chrome, .firefox] {
                try BrowserConnection.register(browser, applicationSupport: support)
                guard BrowserConnection.registrationStatus(browser, applicationSupport: support) == .connected
                else { return false }
            }
            guard bridge.hasRegisteredBrowser else { return false }
            let movedExecutable = support.appendingPathComponent("MovedWink")
            guard
                BrowserConnection.registrationStatus(
                    .chrome, applicationSupport: support, executable: movedExecutable) == .needsReconnect
            else { return false }
            try BrowserConnection.unregister(.firefox, applicationSupport: support)
            guard BrowserConnection.registrationStatus(.firefox, applicationSupport: support) == .notConnected,
                BrowserConnection.registrationStatus(.chrome, applicationSupport: support) == .connected
            else { return false }
            let now = Date()
            var preferences = BrowserPreferences()
            preferences.tracksDomains = true
            preferences.blocksDomains = true
            preferences.blockedDomains = ["example.com"]
            // Focus tracking never serializes blocked domains while blocking is off.
            bridge.publish(preferences: preferences, tracksScreenTime: true, resting: false, now: now)
            guard let focusingTracking = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                focusingTracking.tracking, !focusingTracking.blocking, focusingTracking.domains.isEmpty,
                bridge.nextHeartbeatDate(now: now.addingTimeInterval(1.5)) == now.addingTimeInterval(2.0)
            else { return false }
            bridge.publish(preferences: preferences, tracksScreenTime: true, resting: true, now: now)
            guard let onBreak = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                onBreak.connected && onBreak.tracking && onBreak.blocking && onBreak.domains == ["example.com"],
                onBreak.isCurrent(at: now), !onBreak.isCurrent(at: now.addingTimeInterval(7))
            else { return false }
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: BrowserNativeMessage.frame(onBreak))
            try pipe.fileHandleForWriting.close()
            guard let message = try BrowserNativeMessage.read(from: pipe.fileHandleForReading),
                try JSONDecoder().decode(BrowserBridgeState.self, from: message).blocking
            else { return false }
            let oldProfile = files.report(for: .chrome, connection: UUID())
            let activeProfile = files.report(for: .chrome, connection: UUID())
            let otherBrowser = files.report(for: .chromium, connection: UUID())
            let expiredFile = files.report(for: .firefox, connection: UUID())
            let unrelated = files.directory.appendingPathComponent("chrome-invalid.json")
            for url in [otherBrowser, expiredFile, unrelated] {
                try BrowserBridgeFiles.write(
                    BrowserDomainReport(date: now, hostname: "other.example", changedAt: now), at: url)
            }
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-61)], ofItemAtPath: expiredFile.path)
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: now, hostname: "stale.example", changedAt: now.addingTimeInterval(-10)),
                at: oldProfile)
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: now.addingTimeInterval(-0.5), hostname: "example.com",
                    changedAt: now.addingTimeInterval(-1)),
                at: activeProfile)
            guard bridge.activeDomain(bundleID: SupportedBrowser.chrome.bundleIdentifier, now: now) == "example.com",
                bridge.activeDomain(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: now,
                    recordedEnd: now.addingTimeInterval(-2)) == nil,
                bridge.domainCache.reports[.chromium] == nil,
                !FileManager.default.fileExists(atPath: expiredFile.path),
                bridge.activeDomain(bundleID: SupportedBrowser.chromium.bundleIdentifier, now: now) == "other.example",
                bridge.activeDomain(bundleID: SupportedBrowser.firefox.bundleIdentifier, now: now) == nil
            else { return false }
            try BrowserBridgeFiles.write(
                BrowserDomainReport(date: now, hostname: "new.example", changedAt: now), at: activeProfile)
            guard bridge.activeDomain(bundleID: SupportedBrowser.chrome.bundleIdentifier, now: now) == "new.example",
                bridge.activeDomain(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: now.addingTimeInterval(4)) == nil
            else { return false }
            // Symlinks are rejected by regular-file readers for reports, wrappers, and manifests.
            let symlinkReport = files.directory.appendingPathComponent("symlink-report.json")
            try FileManager.default.createSymbolicLink(at: symlinkReport, withDestinationURL: activeProfile)
            guard BrowserBridgeFiles.read(BrowserDomainReport.self, at: symlinkReport) == nil else { return false }
            try FileManager.default.removeItem(at: symlinkReport)
            let symlinkWrapper = files.wrapper(for: .edge)
            try FileManager.default.createSymbolicLink(
                at: symlinkWrapper, withDestinationURL: files.wrapper(for: .chrome))
            guard BrowserBridgeFiles.readBoundedRegularData(at: symlinkWrapper, maxBytes: 4_096) == nil else {
                return false
            }
            try FileManager.default.removeItem(at: symlinkWrapper)
            let edgeManifest = SupportedBrowser.edge.manifestURL(in: support)
            try FileManager.default.createDirectory(
                at: edgeManifest.deletingLastPathComponent(), withIntermediateDirectories: true)
            let chromeManifest = SupportedBrowser.chrome.manifestURL(in: support)
            try FileManager.default.createSymbolicLink(at: edgeManifest, withDestinationURL: chromeManifest)
            guard BrowserConnection.registrationStatus(.edge, applicationSupport: support) == .notConnected else {
                return false
            }
            try FileManager.default.removeItem(at: edgeManifest)

            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, now: now)
            guard !FileManager.default.fileExists(atPath: files.state.path),
                let heartbeat = BrowserBridgeFiles.read(BrowserHostHeartbeat.self, at: files.host),
                heartbeat.isCurrent(at: now),
                bridge.nextHeartbeatDate(now: now.addingTimeInterval(1.5)) == now.addingTimeInterval(2.0),
                FileManager.default.fileExists(atPath: unrelated.path),
                !FileManager.default.fileExists(atPath: otherBrowser.path),
                !FileManager.default.fileExists(atPath: oldProfile.path),
                !FileManager.default.fileExists(atPath: activeProfile.path)
            else { return false }
            let legacy = Data(#"{"type":"state","tracking":false,"blocking":true,"domains":[],"expiresAt":4000}"#.utf8)
            let decodedLegacy = try JSONDecoder().decode(BrowserBridgeState.self, from: legacy)
            guard decodedLegacy.connected && !decodedLegacy.blockAll else { return false }
            preferences = BrowserPreferences()
            let strictDeadline = now.addingTimeInterval(1)
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: true, strict: true, now: now)
            bridge.publish(
                preferences: preferences, tracksScreenTime: false, resting: true,
                strict: true, strictDeadline: strictDeadline, now: now)
            guard let strict = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                strict.blockAll, !strict.blocking, !strict.tracking, strict.domains.isEmpty, strict.isCurrent(at: now),
                !strict.isCurrent(at: strictDeadline)
            else { return false }
            bridge.publish(
                preferences: preferences, tracksScreenTime: false, resting: true,
                strict: true, strictDeadline: strictDeadline, now: strictDeadline)
            guard !FileManager.default.fileExists(atPath: files.state.path) else { return false }
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, strict: true, now: now)
            guard !FileManager.default.fileExists(atPath: files.state.path),
                FileManager.default.fileExists(atPath: files.host.path)
            else { return false }
            // Writing active state removes stale host heartbeat so expiry stays tight.
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: true, strict: true, now: now)
            guard FileManager.default.fileExists(atPath: files.state.path),
                !FileManager.default.fileExists(atPath: files.host.path)
            else { return false }

            // Directory watcher cleanly handles repeated start/stop and unlinked directory recreation.
            let watchedDir = support.appendingPathComponent("watch-rearm", isDirectory: true)
            try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
            let unlinked = DispatchSemaphore(value: 0)
            let testWatcher = BrowserDirectoryWatcher()
            defer { testWatcher.stop() }
            testWatcher.start(path: watchedDir.path) { unlinked.signal() }
            testWatcher.start(path: watchedDir.path) {}
            guard testWatcher.isWatching else { return false }
            try FileManager.default.removeItem(at: watchedDir)
            guard unlinked.wait(timeout: .now() + .seconds(1)) == .success, !testWatcher.isWatching else {
                return false
            }
            try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
            testWatcher.start(path: watchedDir.path) {}
            guard testWatcher.isWatching else { return false }
            testWatcher.stop()
            bridge.invalidateRegistrationCache()
            guard bridge.hasRegisteredBrowser else { return false }

            // Unregistering the last browser cleans up active files and stops writing.
            try BrowserConnection.unregister(.chrome, applicationSupport: support)
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, now: now)
            guard !files.hasRegisteredBrowser, !bridge.hasRegisteredBrowser,
                bridge.nextHeartbeatDate(now: now) == nil,
                !FileManager.default.fileExists(atPath: files.state.path),
                !FileManager.default.fileExists(atPath: files.host.path)
            else { return false }
            bridge.stop()
            return !FileManager.default.fileExists(atPath: files.state.path)
                && !FileManager.default.fileExists(atPath: files.host.path)
        } catch {
            return false
        }
    }
}
