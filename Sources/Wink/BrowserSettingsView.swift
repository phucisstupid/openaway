import AppKit
import SwiftUI
import WinkCore

struct BrowserSettingsView: View {
    private struct Slice: Equatable {
        let browser: BrowserPreferences
        let recordScreenTime: Bool
        let strictLockoutEnabled: Bool
        let settingsResetCount: Int

        @MainActor init(_ model: AppModel) {
            browser = model.settings.browser
            recordScreenTime = model.settings.recordScreenTime
            strictLockoutEnabled = model.settings.breakPresentation.strictLockoutEnabled
            settingsResetCount = model.settingsResetCount
        }
    }

    let model: AppModel
    @StateObject private var observer: ModelSliceObserver<Slice>
    @ViewState private var browser: SupportedBrowser = .chrome
    @ViewState private var showingDomains = false
    @ViewState private var registrationError: String?
    @ViewState private var registrationStatus: BrowserRegistrationStatus = .notConnected

    init(model: AppModel) {
        self.model = model
        _observer = StateObject(wrappedValue: ModelSliceObserver(model, select: Slice.init))
    }

    var body: some View {
        let state = observer.state
        connection
            .onAppear { loadConnection() }
            .onChange(of: browser) { _ in loadConnection() }
            .onChange(of: state.settingsResetCount) { _ in loadConnection() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                registrationStatus = BrowserConnection.registrationStatus(browser)
            }
        websites
            .sheet(isPresented: $showingDomains) {
                BlockedWebsitesEditor(domains: model.settingsBinding(\.browser.blockedDomains))
            }
    }

    private var connection: some View {
        Section {
            Picker("Browser", selection: $browser) {
                ForEach(SupportedBrowser.allCases) { Text($0.name).tag($0) }
            }
            LabeledContent("Extension") {
                switch registrationStatus {
                case .connected:
                    HStack {
                        Button("Show in Finder") { showExtension() }
                        Button("Disconnect", role: .destructive) { disconnect() }
                    }
                case .needsReconnect:
                    HStack {
                        Button("Reconnect…") { connect() }
                            .accessibilityHint("Updates the \(browser.name) bridge registration for this app location.")
                        Button("Disconnect", role: .destructive) { disconnect() }
                    }
                case .notConnected:
                    Button("Connect…") { connect() }
                        .accessibilityHint("Registers Wink with \(browser.name) and reveals the extension folder.")
                }
            }
            if registrationStatus == .needsReconnect {
                Text("Wink moved or its browser bridge is outdated. Reconnect to update \(browser.name).")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let registrationError {
                Text(registrationError).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Browser connection")
        } footer: {
            if registrationStatus == .connected {
                Text(
                    browser == .firefox
                        ? "In Firefox’s about:debugging page, load manifest.json as a temporary add-on."
                        : "On your browser’s Extensions page, turn on Developer mode and choose Load unpacked."
                )
            }
        }
    }

    private var websites: some View {
        let state = observer.state
        return Section {
            Toggle("Track website domains in Activity", isOn: model.settingsBinding(\.browser.tracksDomains))
                .disabled(!state.recordScreenTime)
            Toggle("Block selected websites during breaks", isOn: model.settingsBinding(\.browser.blocksDomains))
            LabeledContent("Blocked websites") {
                let count = state.browser.blockedDomains.count
                HStack {
                    Text("\(count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                    Button("Edit…") { showingDomains = true }
                        .accessibilityLabel("Edit blocked websites")
                        .accessibilityValue(count == 1 ? "1 domain" : "\(count) domains")
                }
            }
            .accessibilityElement(children: .contain)
            .disabled(!state.browser.blocksDomains)
        } header: {
            Text("Websites")
        } footer: {
            if !state.recordScreenTime {
                Text("Turn on screen time in Activity to track websites.")
            } else if state.browser.tracksDomains {
                Text("Grant access from the extension’s toolbar button. Domain totals stay on this Mac.")
            }
            if state.strictLockoutEnabled {
                Text("Strict Lockout blocks all new website visits.")
            }
        }
    }

    private var extensionFolder: URL? {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true),
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path)
        else { return nil }
        return folder
    }

    private func loadConnection() {
        registrationStatus = BrowserConnection.registrationStatus(browser)
        registrationError = nil
    }

    private func showExtension() {
        guard let folder = extensionFolder else {
            registrationError = "Open the packaged Wink app to find the extension."
            return
        }
        registrationError = nil
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    private func connect() {
        guard let folder = extensionFolder else {
            registrationError = "Open the packaged Wink app to find the extension."
            return
        }
        do {
            try BrowserConnection.register(browser)
            loadConnection()
            model.refreshBrowserBridge()
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            registrationStatus = BrowserConnection.registrationStatus(browser)
            registrationError = error.localizedDescription
        }
    }

    private func disconnect() {
        do {
            try BrowserConnection.unregister(browser)
            loadConnection()
            model.refreshBrowserBridge()
        } catch {
            registrationStatus = BrowserConnection.registrationStatus(browser)
            registrationError = error.localizedDescription
        }
    }
}

private struct BlockedWebsitesEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var domains: [String]
    @ViewState private var draft = ""
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            Text("Websites to block").font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Enter one domain per line, such as example.com. Subdomains are included.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $draft)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .accessibilityLabel("Blocked website domains")
                .accessibilityHint("Enter one domain per line.")
                .padding(4)
                .background(
                    Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(.separator))
                .frame(minHeight: 180)
            if let error {
                Text(error).foregroundStyle(.orange).font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .scenePadding()
        .frame(width: 430)
        .onAppear { draft = domains.joined(separator: "\n") }
        .onChange(of: draft) { _ in if error != nil { error = nil } }
    }

    private func save() {
        let lines = draft.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if let invalid = lines.first(where: { BrowserDomain.normalize($0) == nil }) {
            error = "Enter a domain such as example.com in place of \(invalid.prefix(50))."
            return
        }
        if Set(lines.compactMap(BrowserDomain.normalize)).count > 250 {
            error = "Enter up to 250 domains."
            return
        }
        domains = BrowserDomain.list(lines)
        dismiss()
    }
}
