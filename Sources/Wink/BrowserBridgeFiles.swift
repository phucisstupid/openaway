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

struct ActiveBrowserDomain: Equatable {
    let hostname: String
    let changedAt: Date?
}

struct BrowserFileStamp: Equatable, Sendable {
    let inode: UInt64
    let mtimeSec: Int
    let mtimeNsec: Int
    let size: Int64

    init(stat info: stat) {
        inode = info.st_ino
        mtimeSec = info.st_mtimespec.tv_sec
        mtimeNsec = info.st_mtimespec.tv_nsec
        size = info.st_size
    }

    var modificationDate: Date {
        Date(timeIntervalSince1970: Double(mtimeSec) + Double(mtimeNsec) / 1_000_000_000)
    }

    static func captureRegular(at url: URL) -> BrowserFileStamp? {
        BrowserBridgeFiles.withFileSystemPath(of: url) { path in
            guard let path else { return nil }
            var info = stat()
            guard lstat(path, &info) == 0,
                (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
            else { return nil }
            return BrowserFileStamp(stat: info)
        }
    }
}

private final class AtomicTempCounter: @unchecked Sendable {
    static let shared = AtomicTempCounter()
    private let lock = NSLock()
    private var counter: UInt64 = 0

    func next() -> UInt64 {
        lock.withLock {
            counter &+= 1
            return counter
        }
    }
}

struct BrowserBridgeFiles {
    static let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    let directory: URL
    let state: URL
    let host: URL

    init(applicationSupport: URL = Self.applicationSupport) {
        self.init(dataDirectory: applicationSupport.appendingPathComponent("org.wink.Wink", isDirectory: true))
    }

    init(dataDirectory: URL) {
        let dir = dataDirectory.appendingPathComponent("browser", isDirectory: true)
        directory = dir
        state = dir.appendingPathComponent("state.json", isDirectory: false)
        host = dir.appendingPathComponent("host.json", isDirectory: false)
    }

    static func withFileSystemPath<T>(of url: URL, _ body: (UnsafePointer<CChar>?) throws -> T) rethrows -> T {
        let path = url.path(percentEncoded: false)
        if !path.isEmpty, path.utf8.allSatisfy({ $0 < 0x80 }) {
            return try path.withCString { try body($0) }
        }
        return try autoreleasepool {
            try url.withUnsafeFileSystemRepresentation { try body($0) }
        }
    }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func wrapper(for browser: SupportedBrowser) -> URL {
        directory.appendingPathComponent("wink-\(browser.rawValue)")
    }

    var hasRegisteredBrowser: Bool {
        guard directoryModTime() != nil else { return false }
        return SupportedBrowser.allCases.contains {
            Self.isExecutableRegularFile(at: wrapper(for: $0))
        }
    }

    static func isExecutableRegularFile(at url: URL) -> Bool {
        withFileSystemPath(of: url) { path in
            guard let path else { return false }
            var info = stat()
            guard lstat(path, &info) == 0,
                (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
            else { return false }
            return Darwin.access(path, X_OK) == 0
        }
    }

    func report(for browser: SupportedBrowser, connection: UUID) -> URL {
        directory.appendingPathComponent("\(browser.rawValue)-\(connection.uuidString).json")
    }

    func reports() -> [(browser: SupportedBrowser, url: URL)] {
        let dirFD: Int32 = Self.withFileSystemPath(of: directory) { path in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard dirFD >= 0 else { return [] }
        guard let dir = fdopendir(dirFD) else {
            Darwin.close(dirFD)
            return []
        }
        defer { closedir(dir) }

        guard let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else { return [] }
        var results: [(browser: SupportedBrowser, url: URL)] = []
        while let entry = readdir(dir) {
            let fileType = Int32(entry.pointee.d_type)
            guard fileType == DT_REG || fileType == DT_UNKNOWN else { continue }
            let nameLen = Int(entry.pointee.d_namlen)
            // Shortest valid name: "edge-" (5) + UUID (36) + ".json" (5) = 46; longest: "chromium-" (9) + 41 = 50.
            guard nameLen >= 46, nameLen <= 50 else { continue }
            let rawName = UnsafeRawPointer(entry).advanced(by: nameOffset)
            let bytes = UnsafeBufferPointer(start: rawName.assumingMemoryBound(to: UInt8.self), count: nameLen)
            guard let browser = Self.parseReportBrowser(bytes) else { continue }
            let name = String(decoding: bytes, as: UTF8.self)
            let url = directory.appendingPathComponent(name, isDirectory: false)
            if fileType == DT_UNKNOWN, BrowserFileStamp.captureRegular(at: url) == nil {
                continue
            }
            results.append((browser, url))
        }
        return results
    }

    private static func parseReportBrowser(_ bytes: UnsafeBufferPointer<UInt8>) -> SupportedBrowser? {
        let len = bytes.count
        // Must end with ".json"
        guard bytes[len - 5] == 0x2E, bytes[len - 4] == 0x6A, bytes[len - 3] == 0x73,
            bytes[len - 2] == 0x6F, bytes[len - 1] == 0x6E
        else { return nil }
        let uuidStart = len - 41
        guard bytes[uuidStart - 1] == 0x2D else { return nil }
        let prefixLen = uuidStart - 1
        let browser: SupportedBrowser
        switch prefixLen {
        case 4 where bytes[0] == 0x65 && bytes[1] == 0x64 && bytes[2] == 0x67 && bytes[3] == 0x65:
            browser = .edge
        case 5
        where bytes[0] == 0x62 && bytes[1] == 0x72 && bytes[2] == 0x61 && bytes[3] == 0x76 && bytes[4] == 0x65:
            browser = .brave
        case 6
        where bytes[0] == 0x63 && bytes[1] == 0x68 && bytes[2] == 0x72 && bytes[3] == 0x6F && bytes[4] == 0x6D
            && bytes[5] == 0x65:
            browser = .chrome
        case 7
        where bytes[0] == 0x66 && bytes[1] == 0x69 && bytes[2] == 0x72 && bytes[3] == 0x65 && bytes[4] == 0x66
            && bytes[5] == 0x6F && bytes[6] == 0x78:
            browser = .firefox
        case 8
        where bytes[0] == 0x63 && bytes[1] == 0x68 && bytes[2] == 0x72 && bytes[3] == 0x6F && bytes[4] == 0x6D
            && bytes[5] == 0x69 && bytes[6] == 0x75 && bytes[7] == 0x6D:
            browser = .chromium
        default:
            return nil
        }
        // Validate 36-char ASCII UUID: 8-4-4-4-12
        for index in 0..<36 {
            let byte = bytes[uuidStart + index]
            if index == 8 || index == 13 || index == 18 || index == 23 {
                guard byte == 0x2D else { return nil }
            } else {
                let isHex =
                    (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x46)
                    || (byte >= 0x61 && byte <= 0x66)
                guard isHex else { return nil }
            }
        }
        return browser
    }

    func directoryModTime() -> (sec: Int, nsec: Int)? {
        Self.withFileSystemPath(of: directory) { path in
            guard let path else { return nil }
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            return (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
    }

    static func unlinkIfPresent(_ url: URL) {
        withFileSystemPath(of: url) { path in
            guard let path else { return }
            _ = Darwin.unlink(path)
        }
    }

    static func writeDataAtomically(_ data: Data, to url: URL, permissions: mode_t = 0o600) throws {
        try withFileSystemPath(of: url) { destPath in
            guard let destPath else {
                throw POSIXError(.EINVAL)
            }
            let destString = String(cString: destPath)
            let tempString: String
            if let slash = destString.lastIndex(of: "/") {
                let dir = destString[...slash]
                let name = destString[destString.index(after: slash)...]
                tempString = "\(dir).\(name).tmp.\(getpid()).\(AtomicTempCounter.shared.next())"
            } else {
                tempString = ".\(destString).tmp.\(getpid()).\(AtomicTempCounter.shared.next())"
            }
            try tempString.withCString { tempPath in
                let fd = Darwin.open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, permissions)
                guard fd >= 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                var closed = false
                func cleanup() {
                    if !closed {
                        Darwin.close(fd)
                        closed = true
                    }
                    _ = Darwin.unlink(tempPath)
                }
                if fchmod(fd, permissions) != 0 {
                    let err = errno
                    cleanup()
                    throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
                }
                if !data.isEmpty {
                    let writeErrno: Int32 = data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return 0 }
                        var written = 0
                        while written < raw.count {
                            let count = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                            if count > 0 {
                                written += count
                            } else if count < 0, errno == EINTR {
                                continue
                            } else {
                                return count < 0 ? errno : EIO
                            }
                        }
                        return 0
                    }
                    if writeErrno != 0 {
                        cleanup()
                        throw POSIXError(POSIXErrorCode(rawValue: writeErrno) ?? .EIO)
                    }
                }
                let closeResult = Darwin.close(fd)
                closed = true
                if closeResult != 0 {
                    let err = errno
                    _ = Darwin.unlink(tempPath)
                    throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
                }
                if Darwin.rename(tempPath, destPath) != 0 {
                    let err = errno
                    _ = Darwin.unlink(tempPath)
                    throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
                }
            }
        }
    }

    static func write<T: Encodable>(
        _ payload: T, at url: URL, encoder: JSONEncoder? = nil, permissions: mode_t = 0o600
    ) throws {
        let data = try (encoder ?? JSONEncoder()).encode(payload)
        try writeDataAtomically(data, to: url, permissions: permissions)
    }

    static func readBoundedRegularDataWithStamp(at url: URL, maxBytes: Int) -> (data: Data, stamp: BrowserFileStamp)? {
        guard maxBytes >= 0, maxBytes < Int.max else { return nil }
        let fd: Int32 = withFileSystemPath(of: url) { path in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
            (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
            info.st_size >= 0,
            info.st_size <= Int64(maxBytes)
        else { return nil }
        let stamp = BrowserFileStamp(stat: info)
        let expectedSize = Int(info.st_size)
        var data = Data(count: min(expectedSize + 1, maxBytes + 1))
        var totalRead = 0
        while true {
            if totalRead == data.count {
                let nextSize = min(maxBytes + 1, max(data.count * 2, 256))
                if nextSize <= data.count { return nil }
                data.count = nextSize
            }
            let count = data.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: totalRead), raw.count - totalRead)
            }
            if count > 0 {
                totalRead += count
                if totalRead > maxBytes { return nil }
            } else if count == 0 {
                data.count = totalRead
                return (data, stamp)
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
    }

    static func readBoundedRegularData(at url: URL, maxBytes: Int) -> Data? {
        readBoundedRegularDataWithStamp(at: url, maxBytes: maxBytes)?.data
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
            let fd = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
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
    private var hostFileMayExist = true
    private var cachedRegistration: (hasRegistered: Bool, generation: UInt64)?

    private struct DecodedReport {
        let date: Date
        let hostname: String
        let changedAt: Date?
        let fileName: String
    }

    private struct CachedReportFile {
        let stamp: BrowserFileStamp
        let report: DecodedReport?
    }

    private struct DomainCache {
        var mtime: (sec: Int, nsec: Int)?
        var urls: [SupportedBrowser: [URL]] = [:]
        var reports: [SupportedBrowser: [DecodedReport]] = [:]
        var files: [URL: CachedReportFile] = [:]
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
                BrowserBridgeFiles.unlinkIfPresent(files.state)
                BrowserBridgeFiles.unlinkIfPresent(files.host)
                lastState = nil
                lastWrite = .distantPast
                lastHostWrite = .distantPast
                lastHostAttempt = .distantPast
                checkedInactiveState = true
                directoryPrepared = false
                hostFileMayExist = false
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
            let lastHostActivity = lastHostWrite != .distantPast ? lastHostWrite : lastHostAttempt
            if hadState || abs(now.timeIntervalSince(lastHostActivity)) >= Self.heartbeatInterval {
                let heartbeat = BrowserHostHeartbeat(expiresAt: now.addingTimeInterval(6).timeIntervalSince1970 * 1_000)
                lastHostAttempt = now
                if writeFile(heartbeat, to: files.host, files: files) {
                    lastHostWrite = now
                    hostFileMayExist = true
                } else {
                    lastHostWrite = .distantPast
                }
            }
            if hadState {
                let shouldClearReports = lastState?.tracking != false || !checkedInactiveState
                BrowserBridgeFiles.unlinkIfPresent(files.state)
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
            if hostFileMayExist || lastHostWrite != .distantPast {
                BrowserBridgeFiles.unlinkIfPresent(files.host)
                hostFileMayExist = false
            }
            lastState = state
            checkedInactiveState = false
            lastHostWrite = .distantPast
            lastHostAttempt = .distantPast
            if shouldClearReports { clearReports() }
        } else if changed {
            BrowserBridgeFiles.unlinkIfPresent(files.state)
            lastState = nil
            lastHostWrite = .distantPast
            lastHostAttempt = now
            clearReports()
        }
        lastWrite = now
    }

    func activeDomainSample(bundleID: String, now: Date, recordedEnd: Date? = nil) -> ActiveBrowserDomain? {
        guard let files, let browser = SupportedBrowser.byBundleIdentifier[bundleID] else {
            return nil
        }
        guard let initialMTime = files.directoryModTime() else {
            if domainCache.mtime != nil || !domainCache.files.isEmpty || !domainCache.urls.isEmpty {
                domainCache = DomainCache()
            }
            return nil
        }
        let cleanup = abs(now.timeIntervalSince(lastCleanup)) >= 60
        let sameMTime: Bool =
            if let cachedMTime = domainCache.mtime {
                initialMTime == cachedMTime
            } else {
                false
            }
        if cleanup || !sameMTime || watcher.isDirty || !watcher.isWatching {
            watcher.clearDirty()
            if cleanup { lastCleanup = now }
            let previousFiles = domainCache.files
            var retainedFiles: [URL: CachedReportFile] = [:]
            var nextURLs: [SupportedBrowser: [URL]] = [:]
            var removedExpired = false
            // Share one directory listing across browsers and the periodic cleanup.
            for (candidate, url) in files.reports() {
                if cleanup,
                    let stamp = BrowserFileStamp.captureRegular(at: url),
                    now.timeIntervalSince(stamp.modificationDate) > 60
                {
                    BrowserBridgeFiles.unlinkIfPresent(url)
                    removedExpired = true
                    continue
                }
                nextURLs[candidate, default: []].append(url)
                if let cached = previousFiles[url] {
                    retainedFiles[url] = cached
                }
            }
            let effectiveMTime = removedExpired ? (files.directoryModTime() ?? initialMTime) : initialMTime
            domainCache = DomainCache(mtime: effectiveMTime, urls: nextURLs, files: retainedFiles)
        }
        // Other browsers' reports are often replaced before they ever become foreground.
        if domainCache.reports[browser] == nil {
            let urls = domainCache.urls.removeValue(forKey: browser) ?? []
            var decodedReports: [DecodedReport] = []
            decodedReports.reserveCapacity(urls.count)
            for url in urls {
                guard let stamp = BrowserFileStamp.captureRegular(at: url) else {
                    domainCache.files.removeValue(forKey: url)
                    continue
                }
                if let cached = domainCache.files[url], cached.stamp == stamp {
                    if let report = cached.report {
                        decodedReports.append(report)
                    }
                    continue
                }
                if let readResult = BrowserBridgeFiles.readBoundedRegularDataWithStamp(at: url, maxBytes: 65_536) {
                    let decoded: DecodedReport?
                    if let raw = try? decoder.decode(BrowserDomainReport.self, from: readResult.data),
                        raw.date.timeIntervalSinceReferenceDate.isFinite,
                        raw.changedAt?.timeIntervalSinceReferenceDate.isFinite ?? true,
                        let hostname = BrowserDomain.normalize(raw.hostname)
                    {
                        decoded = DecodedReport(
                            date: raw.date, hostname: hostname, changedAt: raw.changedAt,
                            fileName: url.lastPathComponent)
                    } else {
                        decoded = nil
                    }
                    domainCache.files[url] = CachedReportFile(stamp: readResult.stamp, report: decoded)
                    if let decoded {
                        decodedReports.append(decoded)
                    }
                } else {
                    domainCache.files.removeValue(forKey: url)
                }
            }
            domainCache.reports[browser] = decodedReports
        }

        let latest = (domainCache.reports[browser] ?? []).lazy
            .filter { abs(now.timeIntervalSince($0.date)) <= 3 }
            .max(by: Self.isEarlierReport)
        guard let latest else { return nil }
        // A fresh heartbeat can describe a tab opened at or after the idle cutoff.
        if let recordedEnd, recordedEnd < now {
            if let changedAt = latest.changedAt {
                if changedAt >= recordedEnd { return nil }
            } else if latest.date > recordedEnd {
                return nil
            }
        }
        return ActiveBrowserDomain(hostname: latest.hostname, changedAt: latest.changedAt)
    }

    func activeDomain(bundleID: String, now: Date, recordedEnd: Date? = nil) -> String? {
        activeDomainSample(bundleID: bundleID, now: now, recordedEnd: recordedEnd)?.hostname
    }

    private static func isEarlierReport(_ lhs: DecodedReport, _ rhs: DecodedReport) -> Bool {
        let lhsEffective = lhs.changedAt ?? lhs.date
        let rhsEffective = rhs.changedAt ?? rhs.date
        if lhsEffective != rhsEffective { return lhsEffective < rhsEffective }
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        let lhsHasChangedAt = lhs.changedAt != nil
        let rhsHasChangedAt = rhs.changedAt != nil
        if lhsHasChangedAt != rhsHasChangedAt { return !lhsHasChangedAt && rhsHasChangedAt }
        if lhs.hostname != rhs.hostname { return lhs.hostname < rhs.hostname }
        return lhs.fileName < rhs.fileName
    }

    func clearReports() {
        domainCache = DomainCache()
        guard let files else { return }
        for report in files.reports() { BrowserBridgeFiles.unlinkIfPresent(report.url) }
    }

    func stop() {
        watcher.stop()
        cachedRegistration = nil
        directoryPrepared = false
        hostFileMayExist = true
        if let files {
            BrowserBridgeFiles.unlinkIfPresent(files.state)
            BrowserBridgeFiles.unlinkIfPresent(files.host)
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
            // A symlink with a valid report filename is excluded from directory scans and activeDomain.
            let symlinkNamedReport = files.report(for: .edge, connection: UUID())
            try FileManager.default.createSymbolicLink(at: symlinkNamedReport, withDestinationURL: activeProfile)
            guard !files.reports().contains(where: { $0.url == symlinkNamedReport }),
                bridge.activeDomain(bundleID: SupportedBrowser.edge.bundleIdentifier, now: now) == nil
            else { return false }
            try FileManager.default.removeItem(at: symlinkNamedReport)
            // Oversized files are rejected by readBoundedRegularData.
            let oversized = files.directory.appendingPathComponent("oversized.bin")
            try Data(repeating: 0x41, count: 65_537).write(to: oversized)
            guard BrowserBridgeFiles.readBoundedRegularData(at: oversized, maxBytes: 65_536) == nil else {
                return false
            }
            try FileManager.default.removeItem(at: oversized)
            // Multi-profile tie-breaking is deterministic and ignores corrupt hostnames.
            let corruptProfile = files.report(for: .brave, connection: UUID())
            let tieEarlierHeartbeat = files.report(for: .brave, connection: UUID())
            let tieFresherHeartbeat = files.report(for: .brave, connection: UUID())
            let tieChangedAt = now.addingTimeInterval(-2)
            try BrowserBridgeFiles.write(
                BrowserDomainReport(date: now, hostname: "not valid/path", changedAt: now), at: corruptProfile)
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: now.addingTimeInterval(-1), hostname: "older-hb.example", changedAt: tieChangedAt),
                at: tieEarlierHeartbeat)
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: now.addingTimeInterval(-0.2), hostname: "fresher-hb.example", changedAt: tieChangedAt),
                at: tieFresherHeartbeat)
            guard
                bridge.activeDomainSample(bundleID: SupportedBrowser.brave.bundleIdentifier, now: now)
                    == ActiveBrowserDomain(hostname: "fresher-hb.example", changedAt: tieChangedAt)
            else { return false }
            // Publishing state.json does not discard cached report stamps for unchanged files.
            let stampBeforePublish = bridge.domainCache.files[tieFresherHeartbeat]?.stamp
            bridge.publish(preferences: preferences, tracksScreenTime: true, resting: false, now: now)
            guard
                bridge.activeDomain(bundleID: SupportedBrowser.brave.bundleIdentifier, now: now)
                    == "fresher-hb.example",
                stampBeforePublish != nil,
                bridge.domainCache.files[tieFresherHeartbeat]?.stamp == stampBeforePublish
            else { return false }
            // Website attribution uses actual overlap [max(start, changedAt), end] while preserving total+app time.
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let utcHour = utc.component(.hour, from: now)
            if utcHour == 0 || utcHour == 23 {
                utc.timeZone = TimeZone(secondsFromGMT: 12 * 3_600)!
            }
            let tracker = ScreenTimeTracker(directory: nil)
            let sampleNow = now
            let sampleEnd = sampleNow.addingTimeInterval(-5)
            // 1. Delayed idle sample (115-125s -> [t-10, t-5]), tab opened at t-6 -> 5s total/app, 1s website.
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: sampleNow, hostname: "delayed.example", changedAt: sampleNow.addingTimeInterval(-6)),
                at: activeProfile)
            tracker.sample(
                now: sampleNow, recordedEnd: sampleEnd, elapsed: 5, tracking: true, perApp: true,
                browser: bridge, calendar: utc,
                appOverride: (SupportedBrowser.chrome.bundleIdentifier, "Google Chrome"))
            let delayedDay = tracker.log.day(containing: sampleEnd, calendar: utc)
            guard abs(delayedDay.total - 5) < 0.001,
                abs((delayedDay.applications[SupportedBrowser.chrome.bundleIdentifier]?.seconds ?? 0) - 5) < 0.001,
                abs((delayedDay.websites["delayed.example"] ?? 0) - 1) < 0.001
            else { return false }
            // 2. Tab opened at exact idle cutoff (changedAt == recordedEnd) -> 0s website.
            try BrowserBridgeFiles.write(
                BrowserDomainReport(date: sampleNow, hostname: "at-cutoff.example", changedAt: sampleEnd),
                at: activeProfile)
            guard
                bridge.activeDomainSample(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: sampleNow, recordedEnd: sampleEnd) == nil
            else { return false }
            // 3. Non-idle mid-sample tab switch ([t-5, t], changedAt = t-2) -> 5s total/app, 2s website.
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: sampleNow, hostname: "mid-sample.example", changedAt: sampleNow.addingTimeInterval(-2)),
                at: activeProfile)
            tracker.sample(
                now: sampleNow, recordedEnd: sampleNow, elapsed: 5, tracking: true, perApp: true,
                browser: bridge, calendar: utc,
                appOverride: (SupportedBrowser.chrome.bundleIdentifier, "Google Chrome"))
            let midDay = tracker.log.day(containing: sampleNow, calendar: utc)
            guard abs(midDay.total - 10) < 0.001,
                abs((midDay.websites["mid-sample.example"] ?? 0) - 2) < 0.001
            else { return false }
            // 4. Legacy report (changedAt == nil): excluded when heartbeat > idle cutoff, credited otherwise.
            try BrowserBridgeFiles.write(
                BrowserDomainReport(date: sampleNow, hostname: "legacy-after.example", changedAt: nil),
                at: activeProfile)
            guard
                bridge.activeDomainSample(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: sampleNow, recordedEnd: sampleEnd) == nil,
                bridge.activeDomainSample(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: sampleNow, recordedEnd: sampleNow)
                    == ActiveBrowserDomain(hostname: "legacy-after.example", changedAt: nil)
            else { return false }
            try BrowserBridgeFiles.write(
                BrowserDomainReport(
                    date: sampleNow.addingTimeInterval(-2), hostname: "legacy-before.example", changedAt: nil),
                at: activeProfile)
            guard
                bridge.activeDomainSample(
                    bundleID: SupportedBrowser.chrome.bundleIdentifier, now: sampleNow,
                    recordedEnd: sampleNow.addingTimeInterval(-1))
                    == ActiveBrowserDomain(hostname: "legacy-before.example", changedAt: nil)
            else { return false }
            // Native host forwards refreshed leases immediately so extension leases never expire early.
            let leaseT0 = BrowserBridgeState(
                connected: true, tracking: true, blocking: true, blockAll: false, domains: ["example.com"],
                expiresAt: sampleNow.addingTimeInterval(6).timeIntervalSince1970 * 1_000)
            let leaseT1 = BrowserBridgeState(
                connected: true, tracking: true, blocking: true, blockAll: false, domains: ["example.com"],
                expiresAt: sampleNow.addingTimeInterval(10.8).timeIntervalSince1970 * 1_000)
            guard BrowserNativeHost.shouldForwardState(leaseT1, lastSent: leaseT0, forceSend: false),
                !BrowserNativeHost.shouldForwardState(leaseT0, lastSent: leaseT0, forceSend: false),
                BrowserNativeHost.shouldForwardState(leaseT0, lastSent: leaseT0, forceSend: true),
                BrowserNativeHost.nextWaitSeconds(
                    state: leaseT1, lastSent: leaseT0, domain: nil, lastReportWrite: .distantPast,
                    isWatching: true, now: sampleNow.addingTimeInterval(4.8)) <= 1.21
            else { return false }
            // Wrapper parser accepts paths with apostrophes and rejects unescaped single-quote tampering.
            let apostropheDir = support.appendingPathComponent("O'Brien Apps", isDirectory: true)
            try FileManager.default.createDirectory(at: apostropheDir, withIntermediateDirectories: true)
            let apostropheExec = apostropheDir.appendingPathComponent("Wink")
            try BrowserBridgeFiles.writeDataAtomically(Data("#!/bin/sh\n".utf8), to: apostropheExec, permissions: 0o700)
            try BrowserConnection.register(.brave, applicationSupport: support, executable: apostropheExec)
            guard
                BrowserConnection.registrationStatus(.brave, applicationSupport: support, executable: apostropheExec)
                    == .connected
            else { return false }
            let braveWrapper = files.wrapper(for: .brave)
            try BrowserBridgeFiles.writeDataAtomically(
                Data("#!/bin/sh\nexec '/tmp/a'; evil; ' --browser-bridge brave\n".utf8),
                to: braveWrapper, permissions: 0o700)
            guard
                BrowserConnection.registrationStatus(.brave, applicationSupport: support, executable: apostropheExec)
                    == .needsReconnect
            else { return false }
            try BrowserConnection.unregister(.brave, applicationSupport: support)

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
