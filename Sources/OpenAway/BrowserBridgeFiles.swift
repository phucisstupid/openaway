import Foundation
import OpenAwayCore

struct BrowserBridgeState: Codable {
    var type = "state"
    let tracking: Bool
    let blocking: Bool
    var blockAll = false
    let domains: [String]
    let expiresAt: Double

    func isCurrent(at date: Date) -> Bool {
        let remaining = expiresAt - date.timeIntervalSince1970 * 1_000
        return type == "state" && remaining > 0 && remaining <= 8_000
    }
}

extension BrowserBridgeState {
    private enum CodingKeys: String, CodingKey {
        case type, tracking, blocking, blockAll, domains, expiresAt
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            type: try values.decode(String.self, forKey: .type),
            tracking: try values.decode(Bool.self, forKey: .tracking),
            blocking: try values.decode(Bool.self, forKey: .blocking),
            blockAll: try values.decodeIfPresent(Bool.self, forKey: .blockAll) ?? false,
            domains: try values.decode([String].self, forKey: .domains),
            expiresAt: try values.decode(Double.self, forKey: .expiresAt))
    }
}

struct BrowserDomainReport: Codable {
    let date: Date
    let hostname: String
}

struct BrowserBridgeFiles {
    static let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]

    let directory: URL
    var state: URL { directory.appendingPathComponent("state.json") }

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
        let tracking = preferences.tracksDomains && tracksScreenTime
        let domains = preferences.blocksDomains ? preferences.blockedDomains : []
        let blockAll = resting && strict && (strictDeadline.map { $0 > now } ?? true)
        guard tracking || !domains.isEmpty || blockAll else {
            if !checkedInactiveState || lastState != nil {
                stop()
                checkedInactiveState = true
            }
            return
        }
        let blocking = resting && !domains.isEmpty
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
            lastState = state
            if shouldClearReports { clearReports() }
        } catch {
            if changed { stop() }
        }
        lastWrite = now
    }

    func activeDomain(bundleID: String, now: Date) -> String? {
        guard let files, let browser = SupportedBrowser.allCases.first(where: { $0.bundleIdentifier == bundleID })
        else {
            return nil
        }
        if now.timeIntervalSince(lastCleanup) >= 60 {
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
            .max { $0.date < $1.date }.flatMap { BrowserDomain.normalize($0.hostname) }
    }

    func clearReports() {
        guard let files else { return }
        for browser in SupportedBrowser.allCases {
            for file in files.reports(for: browser) { try? FileManager.default.removeItem(at: file) }
        }
    }

    func stop() {
        if let files { try? FileManager.default.removeItem(at: files.state) }
        lastState = nil
        clearReports()
    }

    static func smokeCheck() -> Bool {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("OpenAway-browser-\(UUID())")
        defer { try? FileManager.default.removeItem(at: support) }
        let files = BrowserBridgeFiles(applicationSupport: support)
        let bridge = BrowserBridge(dataDirectory: files.directory.deletingLastPathComponent())
        do {
            for browser in [SupportedBrowser.chrome, .firefox] {
                try BrowserConnection.register(browser, applicationSupport: support)
                guard BrowserConnection.isRegistered(browser, applicationSupport: support) else { return false }
            }
            try BrowserConnection.unregister(.firefox, applicationSupport: support)
            guard !BrowserConnection.isRegistered(.firefox, applicationSupport: support),
                BrowserConnection.isRegistered(.chrome, applicationSupport: support)
            else { return false }
            let now = Date()
            var preferences = BrowserPreferences()
            preferences.tracksDomains = true
            preferences.blocksDomains = true
            preferences.blockedDomains = ["example.com"]
            bridge.publish(preferences: preferences, tracksScreenTime: true, resting: true, now: now)
            guard let onBreak = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                onBreak.tracking && onBreak.blocking && onBreak.domains == ["example.com"], onBreak.isCurrent(at: now),
                !onBreak.isCurrent(at: now.addingTimeInterval(7))
            else { return false }
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: BrowserNativeMessage.frame(onBreak))
            try pipe.fileHandleForWriting.close()
            guard let message = try BrowserNativeMessage.read(from: pipe.fileHandleForReading),
                try JSONDecoder().decode(BrowserBridgeState.self, from: message).blocking
            else { return false }
            let report = files.report(for: .chrome, connection: UUID())
            try BrowserBridgeFiles.write(BrowserDomainReport(date: now, hostname: "example.com"), at: report)
            guard bridge.activeDomain(bundleID: SupportedBrowser.chrome.bundleIdentifier, now: now) == "example.com",
                bridge.activeDomain(bundleID: SupportedBrowser.firefox.bundleIdentifier, now: now) == nil
            else { return false }
            bridge.publish(preferences: preferences, tracksScreenTime: false, resting: false, now: now)
            guard let focusing = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state), !focusing.tracking,
                !focusing.blocking, !FileManager.default.fileExists(atPath: report.path)
            else { return false }
            let legacy = Data(#"{"type":"state","tracking":false,"blocking":true,"domains":[],"expiresAt":4000}"#.utf8)
            guard try !JSONDecoder().decode(BrowserBridgeState.self, from: legacy).blockAll else { return false }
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
            return !FileManager.default.fileExists(atPath: files.state.path)
        } catch {
            return false
        }
    }
}
