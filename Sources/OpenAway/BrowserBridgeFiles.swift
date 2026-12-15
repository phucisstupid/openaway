import Foundation
import OpenAwayCore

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

    init(date: Date, hostname: String, changedAt: Date? = nil) {
        self.date = date
        self.hostname = hostname
        self.changedAt = changedAt
    }
}

struct BrowserBridgeFiles {
    static let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    let directory: URL
    var state: URL { directory.appendingPathComponent("state.json") }
    var host: URL { directory.appendingPathComponent("host.json") }

    init(applicationSupport: URL = Self.applicationSupport) {
        self.init(dataDirectory: applicationSupport.appendingPathComponent("org.openaway.OpenAway", isDirectory: true))
    }

    init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("browser", isDirectory: true)
    }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func wrapper(for browser: SupportedBrowser) -> URL {
        directory.appendingPathComponent("openaway-\(browser.rawValue)")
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

    func reports(for browser: SupportedBrowser) -> [URL] {
        let paths =
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
        return paths.filter { url in
            let name = url.deletingPathExtension().lastPathComponent
            let prefix = "\(browser.rawValue)-"
            return url.pathExtension == "json" && name.hasPrefix(prefix)
                && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    static func write<T: Encodable>(_ payload: T, at url: URL) throws {
        try JSONEncoder().encode(payload).write(to: url, options: .atomic)
    }

    static func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let payload = try? handle.read(upToCount: 65_537), payload.count <= 65_536 else { return nil }
        return try? JSONDecoder().decode(type, from: payload)
    }
}

@MainActor
final class BrowserBridge {
    private let files: BrowserBridgeFiles?
    private var lastState: BrowserBridgeState?
    private var lastWrite = Date.distantPast
    private var lastHostWrite = Date.distantPast
    private var lastCleanup = Date.distantPast
    private var checkedInactiveState = false

    init(dataDirectory: URL?) {
        files = dataDirectory.map { BrowserBridgeFiles(dataDirectory: $0) }
    }

    func publish(
        preferences: BrowserPreferences, tracksScreenTime: Bool, resting: Bool,
        strict: Bool = false, strictDeadline: Date? = nil, now: Date = Date()
    ) {
        guard let files else { return }
        guard files.hasRegisteredBrowser else {
            if lastState != nil || lastHostWrite != .distantPast || !checkedInactiveState {
                try? FileManager.default.removeItem(at: files.state)
                try? FileManager.default.removeItem(at: files.host)
                lastState = nil
                lastWrite = .distantPast
                lastHostWrite = .distantPast
                checkedInactiveState = true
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
            if hadState || abs(now.timeIntervalSince(lastHostWrite)) >= 2 {
                let heartbeat = BrowserHostHeartbeat(expiresAt: now.addingTimeInterval(6).timeIntervalSince1970 * 1_000)
                do {
                    try files.prepare()
                    try BrowserBridgeFiles.write(heartbeat, at: files.host)
                    lastHostWrite = now
                } catch {
                    lastHostWrite = .distantPast
                }
            }
            if hadState {
                let shouldClearReports = lastState?.tracking != false || !checkedInactiveState
                try? FileManager.default.removeItem(at: files.state)
                lastState = nil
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
        guard changed || abs(now.timeIntervalSince(lastWrite)) >= 2 else { return }
        let state = BrowserBridgeState(
            tracking: tracking, blocking: blocking, blockAll: blockAll, domains: domains, expiresAt: expiresAt)
        do {
            let shouldClearReports = !tracking && lastState?.tracking != false
            try files.prepare()
            try BrowserBridgeFiles.write(state, at: files.state)
            if lastHostWrite != .distantPast || FileManager.default.fileExists(atPath: files.host.path) {
                try? FileManager.default.removeItem(at: files.host)
            }
            lastState = state
            checkedInactiveState = false
            lastHostWrite = .distantPast
            if shouldClearReports { clearReports() }
        } catch {
            if changed {
                try? FileManager.default.removeItem(at: files.state)
                lastState = nil
                clearReports()
            }
        }
        lastWrite = now
    }

    func activeDomain(bundleID: String, now: Date) -> String? {
        guard let files, let browser = SupportedBrowser.allCases.first(where: { $0.bundleIdentifier == bundleID })
        else {
            return nil
        }
        if abs(now.timeIntervalSince(lastCleanup)) >= 60 {
            lastCleanup = now
            for browser in SupportedBrowser.allCases {
                for url in files.reports(for: browser) {
                    if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate,
                        now.timeIntervalSince(modified) > 60
                    {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
        }
        return files.reports(for: browser).compactMap { BrowserBridgeFiles.read(BrowserDomainReport.self, at: $0) }
            .filter { abs(now.timeIntervalSince($0.date)) <= 3 }
            .max { ($0.changedAt ?? $0.date) < ($1.changedAt ?? $1.date) }
            .flatMap { BrowserDomain.normalize($0.hostname) }
    }

    func clearReports() {
        guard let files else { return }
        for browser in SupportedBrowser.allCases {
            for file in files.reports(for: browser) { try? FileManager.default.removeItem(at: file) }
        }
    }

    func stop() {
        if let files {
            try? FileManager.default.removeItem(at: files.state)
            try? FileManager.default.removeItem(at: files.host)
        }
        lastState = nil
        lastWrite = .distantPast
        lastHostWrite = .distantPast
        checkedInactiveState = false
        clearReports()
    }

    static func smokeCheck() -> Bool {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("OpenAway-browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: support) }
        let files = BrowserBridgeFiles(applicationSupport: support)
        let bridge = BrowserBridge(dataDirectory: files.directory.deletingLastPathComponent())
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
            guard !files.hasRegisteredBrowser, !FileManager.default.fileExists(atPath: files.directory.path),
                !FileManager.default.fileExists(atPath: files.host.path),
                !FileManager.default.fileExists(atPath: files.state.path)
            else { return false }

            for browser in [SupportedBrowser.chrome, .firefox] {
                try BrowserConnection.register(browser, applicationSupport: support)
                guard BrowserConnection.isRegistered(browser, applicationSupport: support),
                    BrowserConnection.registrationStatus(browser, applicationSupport: support) == .connected
                else { return false }
            }
            let movedExecutable = support.appendingPathComponent("MovedOpenAway")
            guard
                BrowserConnection.registrationStatus(
                    .chrome, applicationSupport: support, executable: movedExecutable) == .needsReconnect,
                !BrowserConnection.isRegistered(.chrome, applicationSupport: support, executable: movedExecutable)
            else { return false }
            try BrowserConnection.unregister(.firefox, applicationSupport: support)
            guard !BrowserConnection.isRegistered(.firefox, applicationSupport: support),
                BrowserConnection.registrationStatus(.firefox, applicationSupport: support) == .notConnected,
                BrowserConnection.isRegistered(.chrome, applicationSupport: support)
            else { return false }
            let now = Date()
            var preferences = BrowserPreferences()
            preferences.tracksDomains = true
            preferences.blocksDomains = true
            preferences.blockedDomains = ["example.com"]
            // Focus tracking never serializes blocked domains while blocking is off.
            bridge.publish(preferences: preferences, tracksScreenTime: true, resting: false, now: now)
            guard let focusingTracking = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                focusingTracking.tracking, !focusingTracking.blocking, focusingTracking.domains.isEmpty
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
                bridge.activeDomain(bundleID: SupportedBrowser.firefox.bundleIdentifier, now: now) == nil
            else { return false }
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, now: now)
            guard !FileManager.default.fileExists(atPath: files.state.path),
                let heartbeat = BrowserBridgeFiles.read(BrowserHostHeartbeat.self, at: files.host),
                heartbeat.isCurrent(at: now),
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
            // Unregistering the last browser cleans up active files and stops writing.
            try BrowserConnection.unregister(.chrome, applicationSupport: support)
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, now: now)
            guard !files.hasRegisteredBrowser, !FileManager.default.fileExists(atPath: files.state.path),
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
