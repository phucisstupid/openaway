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
        private var tracking = false
        private var lastDomain: String?
        private var ended = false

        var isOpen: Bool { lock.withLock { !ended } }

        func setDomain(_ domain: String?) {
            lock.withLock { if tracking { lastDomain = domain } }
        }

        func activeDomain(tracking: Bool) -> String? {
            lock.withLock {
                self.tracking = tracking
                if !tracking { lastDomain = nil }
                return lastDomain
            }
        }

        func close() { lock.withLock { ended = true } }
    }

    static func run(for browser: SupportedBrowser, files: BrowserBridgeFiles = BrowserBridgeFiles()) {
        let wrapper = files.wrapper(for: browser)
        guard FileManager.default.isExecutableFile(atPath: wrapper.path) else { return }
        signal(SIGPIPE, SIG_IGN)
        let report = files.report(for: browser, connection: UUID())
        defer { try? FileManager.default.removeItem(at: report) }
        let inbox = Inbox()
        DispatchQueue(label: "org.openaway.browser.input").async {
            defer { inbox.close() }
            let handle = FileHandle.standardInput
            while let payload = try? BrowserNativeMessage.read(from: handle) {
                if let input = try? JSONDecoder().decode(Input.self, from: payload), input.type == "activeDomain" {
                    inbox.setDomain(input.domain.flatMap(BrowserDomain.normalize))
                }
            }
        }

        while inbox.isOpen && FileManager.default.isExecutableFile(atPath: wrapper.path) {
            let now = Date()
            let state: BrowserBridgeState
            if let published = BrowserBridgeFiles.read(BrowserBridgeState.self, at: files.state),
                published.isCurrent(at: now)
            {
                state = published
            } else {
                state = BrowserBridgeState(
                    tracking: false, blocking: false, blockAll: false, domains: [],
                    expiresAt: now.timeIntervalSince1970 * 1_000 + 2_000)
            }
            let domain = inbox.activeDomain(tracking: state.tracking)
            do {
                try FileHandle.standardOutput.write(contentsOf: BrowserNativeMessage.frame(state))
            } catch {
                return
            }
            if let domain {
                try? BrowserBridgeFiles.write(BrowserDomainReport(date: now, hostname: domain), at: report)
            } else if FileManager.default.fileExists(atPath: report.path) {
                try? FileManager.default.removeItem(at: report)
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }
}
