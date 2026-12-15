import Foundation

enum SupportedBrowser: String, CaseIterable, Identifiable {
    case chrome, chromium, brave, edge, firefox

    var id: String { rawValue }
    var name: String {
        switch self {
        case .chrome: "Google Chrome"
        case .chromium: "Chromium"
        case .brave: "Brave"
        case .edge: "Microsoft Edge"
        case .firefox: "Firefox"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .chromium: "org.chromium.Chromium"
        case .brave: "com.brave.Browser"
        case .edge: "com.microsoft.edgemac"
        case .firefox: "org.mozilla.firefox"
        }
    }

    private var supportFolder: String {
        switch self {
        case .chrome: "Google/Chrome"
        case .chromium: "Chromium"
        case .brave: "BraveSoftware/Brave-Browser"
        case .edge: "Microsoft Edge"
        case .firefox: "Mozilla"
        }
    }

    func manifestURL(in applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent(supportFolder, isDirectory: true)
            .appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            .appendingPathComponent("org.openaway.browser.json")
    }
}

enum BrowserConnection {
    private struct Manifest: Encodable {
        let name = "org.openaway.browser"
        let description = "Connect OpenAway with your browser"
        let type = "stdio"
        let path: String
        let allowedOrigins: [String]?
        let allowedExtensions: [String]?

        private enum CodingKeys: String, CodingKey {
            case name, description, type, path
            case allowedOrigins = "allowed_origins"
            case allowedExtensions = "allowed_extensions"
        }
    }

    private struct InstalledManifest: Decodable {
        let path: String
    }

    private enum ConnectionError: LocalizedError {
        case conflictingManifest, missingApp

        var errorDescription: String? {
            switch self {
            case .conflictingManifest: "This browser already has a different registration named org.openaway.browser."
            case .missingApp: "Open the packaged OpenAway app to connect a browser."
            }
        }
    }

    static func isRegistered(
        _ browser: SupportedBrowser, applicationSupport: URL = BrowserBridgeFiles.applicationSupport
    )
        -> Bool
    {
        let manifest = browser.manifestURL(in: applicationSupport)
        let wrapper = BrowserBridgeFiles(applicationSupport: applicationSupport).wrapper(for: browser)
        return BrowserBridgeFiles.read(InstalledManifest.self, at: manifest)?.path == wrapper.path
            && FileManager.default.isExecutableFile(atPath: wrapper.path)
    }

    static func register(
        _ browser: SupportedBrowser, applicationSupport: URL = BrowserBridgeFiles.applicationSupport,
        executable: URL? = Bundle.main.executableURL
    ) throws {
        guard let executable else { throw ConnectionError.missingApp }
        let files = BrowserBridgeFiles(applicationSupport: applicationSupport)
        let wrapper = files.wrapper(for: browser)
        let destination = browser.manifestURL(in: applicationSupport)
        if FileManager.default.fileExists(atPath: destination.path),
            BrowserBridgeFiles.read(InstalledManifest.self, at: destination)?.path != wrapper.path
        {
            throw ConnectionError.conflictingManifest
        }
        try files.prepare()
        let quotedExecutable = "'" + executable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let command = "#!/bin/sh\nexec \(quotedExecutable) --browser-bridge \(browser.rawValue)\n"
        try Data(command.utf8).write(to: wrapper, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let manifest = Manifest(
            path: wrapper.path,
            allowedOrigins: browser == .firefox ? nil : ["chrome-extension://ondlkkgoojehpidcppniiegplknkaioa/"],
            allowedExtensions: browser == .firefox ? ["browser@openaway.org"] : nil)
        try BrowserBridgeFiles.write(manifest, at: destination)
    }

    static func unregister(
        _ browser: SupportedBrowser, applicationSupport: URL = BrowserBridgeFiles.applicationSupport
    ) throws {
        let destination = browser.manifestURL(in: applicationSupport)
        let wrapper = BrowserBridgeFiles(applicationSupport: applicationSupport).wrapper(for: browser)
        guard BrowserBridgeFiles.read(InstalledManifest.self, at: destination)?.path == wrapper.path else {
            throw ConnectionError.conflictingManifest
        }
        if FileManager.default.fileExists(atPath: wrapper.path) { try FileManager.default.removeItem(at: wrapper) }
        try FileManager.default.removeItem(at: destination)
    }
}
