import AVFoundation
import AppKit
import CoreAudio
import CoreGraphics
import CoreMediaIO
import WinkCore

/// Caches the active application via `NSWorkspace` notifications to avoid per-tick LaunchServices XPC.
@MainActor
final class FrontmostAppCache {
    struct AppInfo: Equatable, Sendable {
        let pid: pid_t
        let bundleIdentifier: String?
        let localizedName: String?
        let bundleURL: URL?

        init(pid: pid_t, bundleIdentifier: String?, localizedName: String?, bundleURL: URL?) {
            self.pid = pid
            self.bundleIdentifier = bundleIdentifier
            self.localizedName = localizedName
            self.bundleURL = bundleURL
        }

        nonisolated init(application: NSRunningApplication?) {
            self.pid = application?.processIdentifier ?? 0
            self.bundleIdentifier = application?.bundleIdentifier
            self.localizedName = application?.localizedName
            self.bundleURL = application?.bundleURL
        }
    }

    static let shared = FrontmostAppCache()

    private var cachedCurrent: AppInfo?
    private(set) var previous: AppInfo?
    nonisolated(unsafe) private var observerTokens: [NSObjectProtocol] = []

    var current: AppInfo {
        ensureObservers()
        if let cachedCurrent { return cachedCurrent }
        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            return AppInfo(application: nil)
        }
        let fresh = AppInfo(application: frontmost)
        if fresh.pid != 0 {
            cachedCurrent = fresh
        }
        return fresh
    }

    private func ensureObservers() {
        guard observerTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observerTokens = [
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let activated = app.map(AppInfo.init(application:))
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = activated ?? NSWorkspace.shared.frontmostApplication.map(AppInfo.init(application:))
                    self.recordActivation(next)
                }
            },
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let terminatedPID =
                    (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.recordTermination(pid: terminatedPID)
                }
            },
        ]
    }

    func recordActivation(_ next: AppInfo?) {
        let validNext = (next?.pid ?? 0) != 0 ? next : nil
        if let existing = cachedCurrent, existing.pid != 0, existing != validNext {
            previous = existing
        }
        cachedCurrent = validNext
    }

    func recordTermination(pid terminatedPID: pid_t?) {
        if terminatedPID == nil || terminatedPID == cachedCurrent?.pid {
            if let existing = cachedCurrent, existing.pid != 0 {
                previous = existing
            }
            cachedCurrent = nil
        }
    }

    static func smokeCheck() -> Bool {
        let cache = FrontmostAppCache()
        let appA = AppInfo(pid: 101, bundleIdentifier: "com.example.a", localizedName: "A", bundleURL: nil)
        let appB = AppInfo(pid: 202, bundleIdentifier: "com.example.b", localizedName: "B", bundleURL: nil)
        let sentinel = AppInfo(pid: 0, bundleIdentifier: nil, localizedName: nil, bundleURL: nil)

        // Never cache pid == 0 or copy it into previous.
        cache.recordActivation(sentinel)
        guard cache.cachedCurrent == nil, cache.previous == nil else { return false }

        // Normal switch A -> B sets previous = A.
        cache.recordActivation(appA)
        cache.recordActivation(appB)
        guard cache.cachedCurrent == appB, cache.previous == appA else { return false }

        // Re-activating B preserves previous = A.
        cache.recordActivation(appB)
        guard cache.cachedCurrent == appB, cache.previous == appA else { return false }

        // Terminating B sets previous = B, clears current; then activating A sets current = A, previous = B.
        cache.recordTermination(pid: appB.pid)
        guard cache.cachedCurrent == nil, cache.previous == appB else { return false }
        cache.recordActivation(appA)
        guard cache.cachedCurrent == appA, cache.previous == appB else { return false }

        // Activating nil/sentinel after A clears current and records previous = A without caching pid == 0.
        cache.recordActivation(nil)
        return cache.cachedCurrent == nil && cache.previous == appA
    }

    deinit {
        let center = NSWorkspace.shared.notificationCenter
        for token in observerTokens {
            center.removeObserver(token)
        }
    }
}

/// Caches display bounds and invalidates them when macOS reports a screen parameter change.
@MainActor
private final class DisplayBoundsCache {
    static let shared = DisplayBoundsCache()

    private var cachedBounds: [CGRect]?
    nonisolated(unsafe) private var observerToken: NSObjectProtocol?

    var bounds: [CGRect] {
        if let cachedBounds { return cachedBounds }
        if observerToken == nil {
            observerToken = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.cachedBounds = nil
                }
            }
        }
        let fresh = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return CGDisplayBounds(id.uint32Value)
        }
        cachedBounds = fresh
        return fresh
    }

    deinit {
        if let observerToken {
            NotificationCenter.default.removeObserver(observerToken)
        }
    }
}

private enum MediaBundleClassifier {
    static let browsers = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
        "org.chromium.Chromium", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera",
        "net.imput.helium",
    ]
    static let videoApps = [
        "com.apple.TV", "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina",
    ]
    static let meetingApps = [
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp", "com.webex.meetingmanager", "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
    ]

    static func matchesPrefix(_ bundleID: String, target: String) -> Bool {
        let idBytes = bundleID.utf8
        let targetBytes = target.utf8
        guard idBytes.count >= targetBytes.count, idBytes.starts(with: targetBytes) else { return false }
        return idBytes.count == targetBytes.count
            || idBytes[idBytes.index(idBytes.startIndex, offsetBy: targetBytes.count)] == 0x2E
    }

    static func matches(_ bundleID: String, apps: [String]) -> Bool {
        apps.contains { matchesPrefix(bundleID, target: $0) }
    }

    static func isRelevantOutput(_ bundleID: String, meetings: Bool, video: Bool) -> Bool {
        if meetings && matches(bundleID, apps: meetingApps) { return true }
        if video {
            if bundleID.hasPrefix("com.apple.WebKit.") || matches(bundleID, apps: browsers)
                || matches(bundleID, apps: videoApps)
            {
                return true
            }
        }
        return false
    }
}

private struct MediaSnapshot: Equatable, Sendable {
    var microphoneRunning = false
    var cameraRunning = false
    var usesProcessList = false
    var outputBundleIDs: Set<String> = []
    var fallbackOutputRunning = false
}

/// Routes CoreAudio and CoreMediaIO C-proc callbacks to registered utility-queue handlers via opaque integer IDs.
private final class MediaListenerRegistry: @unchecked Sendable {
    static let shared = MediaListenerRegistry()

    private struct Entry {
        let queue: DispatchQueue
        let handler: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var nextID = 1
    private var entries: [Int: Entry] = [:]

    func register(queue: DispatchQueue, handler: @escaping @Sendable () -> Void) -> Int {
        lock.withLock {
            let id = nextID
            nextID += 1
            entries[id] = Entry(queue: queue, handler: handler)
            return id
        }
    }

    func unregister(_ id: Int) {
        lock.withLock {
            _ = entries.removeValue(forKey: id)
        }
    }

    func isRegistered(_ id: Int) -> Bool {
        lock.withLock { entries[id] != nil }
    }

    func dispatch(_ id: Int) {
        let entry: Entry? = lock.withLock { entries[id] }
        guard let entry else { return }
        entry.queue.async { [weak self] in
            guard let self, self.isRegistered(id) else { return }
            entry.handler()
        }
    }
}

private let audioPropertyListenerProc: AudioObjectPropertyListenerProc = { _, _, _, clientData in
    guard let clientData else { return noErr }
    MediaListenerRegistry.shared.dispatch(Int(bitPattern: clientData))
    return noErr
}

private let cmioPropertyListenerProc: CMIOObjectPropertyListenerProc = { _, _, _, clientData in
    guard let clientData else { return noErr }
    MediaListenerRegistry.shared.dispatch(Int(bitPattern: clientData))
    return noErr
}

/// Event-driven CoreAudio and passive CoreMediaIO sensor running on a dedicated utility queue.
/// Uses C function pointers (`AudioObjectAddPropertyListener` / `CMIOObjectAddPropertyListener`) rather than
/// block APIs, because Swift bridges new block copies on every call and prevents removal by block identity.
private final class MediaSensor: @unchecked Sendable {
    private struct DesiredState: Equatable {
        var active = false
        var meetings = false
        var video = false
    }

    private struct QueueState {
        var active = false
        var meetings = false
        var video = false
        var usesProcessList = false
    }

    private struct ProcessSignal {
        var listenerID: Int?
        var running: Bool?
        var needsRetry: Bool { listenerID == nil || running == nil }

        mutating func refresh(register: () -> Int?, read: () -> UInt32?) {
            guard needsRetry else { return }
            // Subscribe before reading to avoid missing an edge during registration.
            // A failed subscription still needs a fresh value on every retry.
            if listenerID == nil { listenerID = register() }
            running = read().map { $0 == 1 }
        }
    }

    private struct ProcessEntry {
        var bundleID: String?
        var input = ProcessSignal()
        var output = ProcessSignal()
    }

    private struct FallbackDeviceEntry {
        var isInput: Bool
        var isOutput: Bool
        var listenerID: Int
    }

    private struct CameraEntry {
        var isRunning: Bool
        var listenerID: Int
    }

    private let queue = DispatchQueue(label: "org.wink.media-monitor", qos: .utility)
    private let lock = NSLock()
    private var currentSnapshot = MediaSnapshot()
    private var desired = DesiredState()
    private var configGeneration: UInt64 = 0
    private var onChange: (@MainActor @Sendable (MediaSnapshot) -> Void)?

    // Queue-owned state (and torn down in deinit once uniquely owned).
    private var queueState = QueueState()
    private var queueGeneration: UInt64 = 0
    private var systemAudioListeners: [(selector: AudioObjectPropertySelector, id: Int)] = []
    private var processMap: [AudioObjectID: ProcessEntry] = [:]
    private var processRetry: DispatchSourceTimer?
    private var fallbackDeviceMap: [AudioObjectID: FallbackDeviceEntry] = [:]
    private var cmioDeviceListListenerID: Int?
    private var cameraMap: [CMIODeviceID: CameraEntry] = [:]

    deinit {
        tearDownAudio()
        tearDownCMIO()
    }

    func setHandler(_ handler: @escaping @MainActor @Sendable (MediaSnapshot) -> Void) {
        lock.withLock { onChange = handler }
    }

    func snapshot() -> MediaSnapshot {
        lock.withLock { currentSnapshot }
    }

    func configure(active: Bool, meetings: Bool, video: Bool) {
        let next = DesiredState(
            active: active && (meetings || video),
            meetings: active && meetings,
            video: active && video
        )
        let (changed, needsSyncRefresh, generation): (Bool, Bool, UInt64) = lock.withLock {
            guard desired != next else { return (false, false, configGeneration) }
            let wasActive = desired.active
            let wasMeetings = desired.meetings
            let wasVideo = desired.video
            desired = next
            configGeneration &+= 1
            if !next.active {
                currentSnapshot = MediaSnapshot()
            }
            let shouldRefresh =
                next.active && (!wasActive || (next.meetings && !wasMeetings) || (next.video && !wasVideo))
            return (true, shouldRefresh, configGeneration)
        }
        guard changed else { return }

        // Synchronously seed the snapshot when transitioning active (or enabling meetings/video) so
        // unlock/wake/resume does not momentarily see an empty snapshot and spuriously unpause.
        if needsSyncRefresh {
            let fresh = Self.readSnapshot(meetings: next.meetings, video: next.video)
            lock.withLock {
                if configGeneration == generation && desired.active {
                    currentSnapshot = fresh
                }
            }
        }

        queue.async { [weak self] in
            guard let self else { return }
            let (target, latestGeneration) = self.lock.withLock { (self.desired, self.configGeneration) }
            self.apply(target, generation: latestGeneration)
        }
    }

    func stop() {
        configure(active: false, meetings: false, video: false)
    }

    // MARK: - CoreAudio / CoreMediaIO C-Proc Registration

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func cmioAddress(
        _ selector: UInt32,
        scope: UInt32 = UInt32(kCMIOObjectPropertyScopeGlobal)
    ) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(scope),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private func addAudioListener(
        object: AudioObjectID,
        selector: AudioObjectPropertySelector,
        handler: @escaping @Sendable () -> Void
    ) -> Int? {
        let id = MediaListenerRegistry.shared.register(queue: queue, handler: handler)
        var address = Self.audioAddress(selector)
        let status = AudioObjectAddPropertyListener(
            object, &address, audioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
        guard status == noErr else {
            MediaListenerRegistry.shared.unregister(id)
            return nil
        }
        return id
    }

    private func removeAudioListener(
        object: AudioObjectID,
        selector: AudioObjectPropertySelector,
        id: Int?
    ) {
        guard let id else { return }
        MediaListenerRegistry.shared.unregister(id)
        var address = Self.audioAddress(selector)
        _ = AudioObjectRemovePropertyListener(
            object, &address, audioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
    }

    private func addCMIOListener(
        object: CMIOObjectID,
        selector: UInt32,
        handler: @escaping @Sendable () -> Void
    ) -> Int? {
        let id = MediaListenerRegistry.shared.register(queue: queue, handler: handler)
        var address = Self.cmioAddress(selector)
        let status = CMIOObjectAddPropertyListener(
            object, &address, cmioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
        guard status == noErr else {
            MediaListenerRegistry.shared.unregister(id)
            return nil
        }
        return id
    }

    private func removeCMIOListener(
        object: CMIOObjectID,
        selector: UInt32,
        id: Int?
    ) {
        guard let id else { return }
        MediaListenerRegistry.shared.unregister(id)
        var address = Self.cmioAddress(selector)
        _ = CMIOObjectRemovePropertyListener(
            object, &address, cmioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
    }

    // MARK: - Passive HAL Queries

    private static func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = audioAddress(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func defaultDeviceRunning(_ selector: AudioObjectPropertySelector) -> Bool {
        guard let device = readUInt32(AudioObjectID(kAudioObjectSystemObject), selector),
            device != kAudioObjectUnknown
        else { return false }
        return readUInt32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    @available(macOS 14.2, *)
    private static func audioProcesses() -> [AudioObjectID]? {
        var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        guard Int(size) >= stride else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        var dataSize: UInt32 = 0
        let status = processes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return OSStatus(kAudioHardwareUnspecifiedError) }
            dataSize = UInt32(buffer.count)
            return AudioObjectGetPropertyData(system, &address, 0, nil, &dataSize, baseAddress)
        }
        guard status == noErr else { return nil }
        return Array(processes.prefix(min(processes.count, Int(dataSize) / stride)))
    }

    @available(macOS 14.2, *)
    private static func bundleID(for process: AudioObjectID) -> String? {
        var address = audioAddress(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        // CoreAudio explicitly transfers ownership of this CFString to the caller.
        return value.map { $0.takeRetainedValue() as String }
    }

    private static func cmioInputDevices() -> [CMIODeviceID]? {
        var address = cmioAddress(UInt32(kCMIOHardwarePropertyDevices))
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        let stride = MemoryLayout<CMIODeviceID>.stride
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        guard Int(size) >= stride else { return [] }
        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / stride)
        var used: UInt32 = 0
        let status = devices.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let baseAddress = buffer.baseAddress else { return OSStatus(kCMIOHardwareUnspecifiedError) }
            let dataSize = UInt32(buffer.count)
            return CMIOObjectGetPropertyData(system, &address, 0, nil, dataSize, &used, baseAddress)
        }
        guard status == noErr else { return nil }
        let count = min(devices.count, Int(used) / stride)
        return devices.prefix(count).filter { device in
            var streamAddress = cmioAddress(
                UInt32(kCMIODevicePropertyStreams),
                scope: UInt32(kCMIODevicePropertyScopeInput)
            )
            var streamSize: UInt32 = 0
            return CMIOObjectGetPropertyDataSize(device, &streamAddress, 0, nil, &streamSize) == noErr
                && streamSize > 0
        }
    }

    private static func isCameraRunning(_ device: CMIODeviceID) -> Bool {
        var address = cmioAddress(UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere))
        var value: UInt32 = 0
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &value) == noErr && value != 0
    }

    private static func readSnapshot(meetings: Bool, video: Bool) -> MediaSnapshot {
        var snapshot = MediaSnapshot()
        if #available(macOS 14.2, *), let processes = audioProcesses() {
            snapshot.usesProcessList = true
            for process in processes {
                if meetings && !snapshot.microphoneRunning
                    && readUInt32(process, kAudioProcessPropertyIsRunning) == 0
                {
                    continue
                }
                if meetings && !snapshot.microphoneRunning
                    && readUInt32(process, kAudioProcessPropertyIsRunningInput) == 1
                {
                    snapshot.microphoneRunning = true
                }
                if readUInt32(process, kAudioProcessPropertyIsRunningOutput) == 1,
                    let bundleID = bundleID(for: process),
                    MediaBundleClassifier.isRelevantOutput(bundleID, meetings: meetings, video: video)
                {
                    snapshot.outputBundleIDs.insert(bundleID)
                }
            }
        } else {
            snapshot.usesProcessList = false
            if meetings {
                snapshot.microphoneRunning = defaultDeviceRunning(kAudioHardwarePropertyDefaultInputDevice)
            }
            snapshot.fallbackOutputRunning = defaultDeviceRunning(kAudioHardwarePropertyDefaultOutputDevice)
        }
        if meetings, !snapshot.microphoneRunning, let cameras = cmioInputDevices() {
            snapshot.cameraRunning = cameras.contains(where: isCameraRunning)
        }
        return snapshot
    }

    // MARK: - Queue-Owned Lifecycle

    private func apply(_ target: DesiredState, generation: UInt64) {
        queueGeneration = generation
        guard target.active else {
            if queueState.active { tearDownAll() }
            return
        }
        if queueState.active && queueState.meetings == target.meetings && queueState.video == target.video {
            publish()
            return
        }
        let wasActive = queueState.active
        let wasMeetings = queueState.meetings
        let wasVideo = queueState.video
        queueState.active = true
        queueState.meetings = target.meetings
        queueState.video = target.video

        if !wasActive {
            startAudio()
        } else if queueState.usesProcessList, wasMeetings != target.meetings || wasVideo != target.video {
            if #available(macOS 14.2, *) {
                syncProcesses()
            }
        } else if !queueState.usesProcessList, wasMeetings != target.meetings {
            syncFallbackDevices()
        }

        if target.meetings && cmioDeviceListListenerID == nil {
            startCMIO()
        } else if !target.meetings && (cmioDeviceListListenerID != nil || !cameraMap.isEmpty) {
            tearDownCMIO()
        }

        publish()
    }

    private func tearDownAll() {
        tearDownAudio()
        tearDownCMIO()
        queueState = QueueState()
        publish()
    }

    private func startAudio() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        if let restartID = addAudioListener(
            object: system,
            selector: kAudioHardwarePropertyServiceRestarted,
            handler: { [weak self] in
                guard let self, self.queueState.active else { return }
                self.tearDownAudio()
                self.startAudio()
                self.publish()
            }
        ) {
            systemAudioListeners.append((kAudioHardwarePropertyServiceRestarted, restartID))
        }

        if #available(macOS 14.2, *) {
            let listID = addAudioListener(
                object: system,
                selector: kAudioHardwarePropertyProcessObjectList,
                handler: { [weak self] in
                    guard let self, self.queueState.active, self.queueState.usesProcessList else { return }
                    self.syncProcesses()
                    self.publish()
                }
            )
            if let listID {
                if let processes = Self.audioProcesses() {
                    systemAudioListeners.append((kAudioHardwarePropertyProcessObjectList, listID))
                    queueState.usesProcessList = true
                    syncProcesses(processes)
                    return
                }
                removeAudioListener(object: system, selector: kAudioHardwarePropertyProcessObjectList, id: listID)
            }
        }

        queueState.usesProcessList = false
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
            if let id = addAudioListener(
                object: system,
                selector: selector,
                handler: { [weak self] in
                    guard let self, self.queueState.active, !self.queueState.usesProcessList else { return }
                    self.syncFallbackDevices()
                    self.publish()
                }
            ) {
                systemAudioListeners.append((selector, id))
            }
        }
        syncFallbackDevices()
    }

    private func tearDownAudio() {
        processRetry?.cancel()
        processRetry = nil
        let system = AudioObjectID(kAudioObjectSystemObject)
        for listener in systemAudioListeners {
            removeAudioListener(object: system, selector: listener.selector, id: listener.id)
        }
        systemAudioListeners.removeAll()

        if #available(macOS 14.2, *) {
            for (process, entry) in processMap {
                removeAudioListener(
                    object: process, selector: kAudioProcessPropertyIsRunningInput, id: entry.input.listenerID)
                removeAudioListener(
                    object: process, selector: kAudioProcessPropertyIsRunningOutput, id: entry.output.listenerID)
            }
        }
        processMap.removeAll()

        for (device, entry) in fallbackDeviceMap {
            removeAudioListener(
                object: device, selector: kAudioDevicePropertyDeviceIsRunningSomewhere, id: entry.listenerID)
        }
        fallbackDeviceMap.removeAll()
    }

    @available(macOS 14.2, *)
    private func setProcessRetry(_ needed: Bool) {
        guard needed else {
            processRetry?.cancel()
            processRetry = nil
            return
        }
        guard processRetry == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            guard let self, self.queueState.active, self.queueState.usesProcessList else { return }
            self.syncProcesses()
            self.publish()
        }
        processRetry = timer
        timer.resume()
    }

    @available(macOS 14.2, *)
    private func refreshSignal(
        _ signal: inout ProcessSignal, process: AudioObjectID, selector: AudioObjectPropertySelector
    ) {
        signal.refresh(
            register: {
                addAudioListener(object: process, selector: selector) { [weak self] in
                    guard let self, self.queueState.active, var entry = self.processMap[process] else { return }
                    let running = Self.readUInt32(process, selector).map { $0 == 1 }
                    if running == nil { self.setProcessRetry(true) }
                    if selector == kAudioProcessPropertyIsRunningInput {
                        guard entry.input.running != running else { return }
                        entry.input.running = running
                        self.processMap[process] = entry
                        self.publish()
                    } else {
                        let oldBundle = entry.bundleID
                        if running == true && oldBundle == nil { entry.bundleID = Self.bundleID(for: process) }
                        guard entry.output.running != running || oldBundle != entry.bundleID else { return }
                        entry.output.running = running
                        self.processMap[process] = entry
                        // Skip main-actor publication for unrelated audio apps (e.g. Music, system sounds).
                        if let bundleID = entry.bundleID,
                            MediaBundleClassifier.isRelevantOutput(
                                bundleID, meetings: self.queueState.meetings, video: self.queueState.video)
                        {
                            self.publish()
                        }
                    }
                }
            }, read: { Self.readUInt32(process, selector) })
    }

    @available(macOS 14.2, *)
    private func syncProcesses(_ initialList: [AudioObjectID]? = nil) {
        guard let processes = initialList ?? Self.audioProcesses() else {
            setProcessRetry(true)
            return
        }
        let activeSet = Set(processes)
        for stale in processMap.keys where !activeSet.contains(stale) {
            if let entry = processMap.removeValue(forKey: stale) {
                removeAudioListener(
                    object: stale, selector: kAudioProcessPropertyIsRunningInput, id: entry.input.listenerID)
                removeAudioListener(
                    object: stale, selector: kAudioProcessPropertyIsRunningOutput, id: entry.output.listenerID)
            }
        }
        var needsRetry = false
        for process in processes {
            var entry = processMap[process] ?? ProcessEntry()
            if entry.bundleID == nil {
                entry.bundleID = Self.bundleID(for: process)
            }
            // Subscribe output listeners only for processes that can match a meeting/video/browser rule
            // (or whose bundle ID has not resolved yet). Microphone input stays monitored for all processes.
            let wantsOutput =
                entry.bundleID.map {
                    MediaBundleClassifier.isRelevantOutput($0, meetings: queueState.meetings, video: queueState.video)
                } ?? true
            let updateInput =
                queueState.meetings
                ? entry.input.needsRetry : entry.input.listenerID != nil || entry.input.running != nil
            let updateOutput =
                wantsOutput
                ? entry.output.needsRetry : entry.output.listenerID != nil || entry.output.running != nil
            guard updateInput || updateOutput else {
                if processMap[process] == nil { processMap[process] = entry }
                continue
            }
            if queueState.meetings {
                refreshSignal(&entry.input, process: process, selector: kAudioProcessPropertyIsRunningInput)
            } else {
                removeAudioListener(
                    object: process, selector: kAudioProcessPropertyIsRunningInput, id: entry.input.listenerID)
                entry.input = ProcessSignal()
            }
            if wantsOutput {
                refreshSignal(&entry.output, process: process, selector: kAudioProcessPropertyIsRunningOutput)
                if entry.output.running == true && entry.bundleID == nil {
                    entry.bundleID = Self.bundleID(for: process)
                }
            } else {
                removeAudioListener(
                    object: process, selector: kAudioProcessPropertyIsRunningOutput, id: entry.output.listenerID)
                entry.output = ProcessSignal()
            }
            if (wantsOutput && entry.output.needsRetry) || (queueState.meetings && entry.input.needsRetry) {
                needsRetry = true
            }
            processMap[process] = entry
        }
        setProcessRetry(needsRetry)
    }

    private func syncFallbackDevices() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let inputDevice: AudioObjectID? =
            queueState.meetings
            ? Self.readUInt32(system, kAudioHardwarePropertyDefaultInputDevice).flatMap {
                $0 != kAudioObjectUnknown ? $0 : nil
            }
            : nil
        let outputDevice: AudioObjectID? = Self.readUInt32(system, kAudioHardwarePropertyDefaultOutputDevice).flatMap {
            $0 != kAudioObjectUnknown ? $0 : nil
        }
        let wantedDevices = Set([inputDevice, outputDevice].compactMap { $0 })

        for stale in fallbackDeviceMap.keys where !wantedDevices.contains(stale) {
            if let entry = fallbackDeviceMap.removeValue(forKey: stale) {
                removeAudioListener(
                    object: stale, selector: kAudioDevicePropertyDeviceIsRunningSomewhere, id: entry.listenerID)
            }
        }
        for device in wantedDevices {
            let isInput = device == inputDevice
            let isOutput = device == outputDevice
            if var existing = fallbackDeviceMap[device] {
                existing.isInput = isInput
                existing.isOutput = isOutput
                fallbackDeviceMap[device] = existing
            } else if let listenerID = addAudioListener(
                object: device,
                selector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                handler: { [weak self] in
                    guard let self, self.queueState.active, !self.queueState.usesProcessList else { return }
                    self.publish()
                }
            ) {
                fallbackDeviceMap[device] = FallbackDeviceEntry(
                    isInput: isInput, isOutput: isOutput, listenerID: listenerID
                )
            }
        }
    }

    private func startCMIO() {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        cmioDeviceListListenerID = addCMIOListener(
            object: system,
            selector: UInt32(kCMIOHardwarePropertyDevices),
            handler: { [weak self] in
                guard let self, self.queueState.active, self.queueState.meetings else { return }
                self.syncCameras()
                self.publish()
            }
        )
        syncCameras()
    }

    private func syncCameras() {
        // Preserve existing camera tracking if CMIO returns an error (e.g., transient hot-plug size mismatch).
        guard let devices = Self.cmioInputDevices() else { return }
        let activeSet = Set(devices)
        for stale in cameraMap.keys where !activeSet.contains(stale) {
            if let entry = cameraMap.removeValue(forKey: stale) {
                removeCMIOListener(
                    object: stale, selector: UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere), id: entry.listenerID)
            }
        }
        for device in activeSet where cameraMap[device] == nil {
            if let listenerID = addCMIOListener(
                object: device,
                selector: UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere),
                handler: { [weak self] in
                    guard let self, self.queueState.active, self.queueState.meetings,
                        var entry = self.cameraMap[device]
                    else { return }
                    let running = Self.isCameraRunning(device)
                    if entry.isRunning != running {
                        entry.isRunning = running
                        self.cameraMap[device] = entry
                        self.publish()
                    }
                }
            ) {
                cameraMap[device] = CameraEntry(isRunning: Self.isCameraRunning(device), listenerID: listenerID)
            }
        }
    }

    private func tearDownCMIO() {
        removeCMIOListener(
            object: CMIOObjectID(kCMIOObjectSystemObject),
            selector: UInt32(kCMIOHardwarePropertyDevices),
            id: cmioDeviceListListenerID
        )
        cmioDeviceListListenerID = nil
        for (device, entry) in cameraMap {
            removeCMIOListener(
                object: device, selector: UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere), id: entry.listenerID)
        }
        cameraMap.removeAll()
    }

    private func publish() {
        var next = MediaSnapshot()
        if queueState.active {
            next.usesProcessList = queueState.usesProcessList
            next.cameraRunning = queueState.meetings && cameraMap.values.contains { $0.isRunning }
            if queueState.usesProcessList {
                for entry in processMap.values {
                    if queueState.meetings && entry.input.running == true {
                        next.microphoneRunning = true
                    }
                    if entry.output.running == true, let bundleID = entry.bundleID,
                        MediaBundleClassifier.isRelevantOutput(
                            bundleID, meetings: queueState.meetings, video: queueState.video)
                    {
                        next.outputBundleIDs.insert(bundleID)
                    }
                }
            } else {
                for (device, entry) in fallbackDeviceMap {
                    let running = Self.readUInt32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
                    if entry.isInput && running { next.microphoneRunning = true }
                    if entry.isOutput && running { next.fallbackOutputRunning = true }
                }
            }
        }

        let callback: (@MainActor @Sendable (MediaSnapshot) -> Void)? = lock.withLock {
            guard queueGeneration == configGeneration else { return nil }
            // Never allow an in-flight publish to overwrite the cleared snapshot once inactive.
            guard desired.active || next == MediaSnapshot() else { return nil }
            guard currentSnapshot != next else { return nil }
            currentSnapshot = next
            return onChange
        }
        if let callback {
            Task { @MainActor in callback(next) }
        }
    }

    static func smokeCheckProcessRetry() -> Bool {
        guard #available(macOS 14.2, *) else { return true }
        var input = ProcessSignal()
        var output = ProcessSignal()
        var registrations = 0
        func register() -> Int? {
            registrations += 1
            return registrations < 3 ? nil : registrations
        }
        // Input registration fails twice. The call ends before registration recovers.
        input.refresh(register: register, read: { 1 })
        output.refresh(register: { 10 }, read: { 1 })
        guard input.running == true, input.needsRetry, !output.needsRetry else { return false }
        input.refresh(register: register, read: { 0 })
        output.refresh(register: register, read: { 0 })
        guard input.running == false, input.needsRetry, output.running == true, registrations == 2 else {
            return false
        }
        // A failed read after subscribing must only retry the read.
        input.refresh(register: register, read: { nil })
        guard input.listenerID == 3, input.needsRetry else { return false }
        input.refresh(register: register, read: { 1 })
        guard !input.needsRetry, input.running == true, registrations == 3 else { return false }

        let sensor = MediaSensor()
        return sensor.queue.sync {
            sensor.setProcessRetry(true)
            guard let timer = sensor.processRetry else { return false }
            sensor.setProcessRetry(true)
            sensor.syncProcesses([])
            guard timer.isCancelled, sensor.processRetry == nil else { return false }
            sensor.setProcessRetry(true)
            sensor.tearDownAudio()
            return sensor.processRetry == nil
        }
    }

    /// Verifies that stale `queueGeneration` publishes cannot overwrite a synchronously seeded snapshot,
    /// while matching `queueGeneration == configGeneration` publishes normally.
    static func smokeCheckGenerationFence() -> Bool {
        let sensor = MediaSensor()
        var seeded = MediaSnapshot()
        seeded.microphoneRunning = true
        seeded.usesProcessList = true

        sensor.lock.withLock {
            sensor.desired = DesiredState(active: true, meetings: true, video: false)
            sensor.configGeneration = 2
            sensor.currentSnapshot = seeded
        }

        // Stale tearDownAll/callback from generation 1 must not clobber generation 2's seeded snapshot.
        sensor.queue.sync {
            sensor.queueGeneration = 1
            sensor.queueState = QueueState()
            sensor.publish()
        }
        guard sensor.snapshot() == seeded else { return false }

        // Once queue catches up to generation 2, publish reconciles live state.
        sensor.queue.sync {
            sensor.queueGeneration = 2
            sensor.queueState = QueueState(active: true, meetings: true, video: false, usesProcessList: true)
            sensor.publish()
        }
        var expectedLive = MediaSnapshot()
        expectedLive.usesProcessList = true
        return sensor.snapshot() == expectedLive
    }

    /// Verifies that CoreAudio C-proc listener add/remove stops callbacks cleanly without leaking registrations.
    static func smokeCheckListenerRemoval() -> Bool {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let selector = kAudioHardwarePropertyPowerHint
        var address = audioAddress(selector)
        var originalHint: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &originalHint) == noErr else {
            return true
        }
        defer {
            var restore = originalHint
            _ = AudioObjectSetPropertyData(
                system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &restore
            )
        }

        final class FireTracker: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            let semaphore = DispatchSemaphore(value: 0)

            func increment() {
                lock.withLock { value += 1 }
                semaphore.signal()
            }

            func reset() {
                lock.withLock { value = 0 }
            }

            var count: Int {
                lock.withLock { value }
            }
        }

        let testQueue = DispatchQueue(label: "org.wink.media-smoke-test")
        let tracker = FireTracker()
        let id = MediaListenerRegistry.shared.register(queue: testQueue) {
            tracker.increment()
        }
        let addStatus = AudioObjectAddPropertyListener(
            system, &address, audioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
        guard addStatus == noErr else {
            MediaListenerRegistry.shared.unregister(id)
            return false
        }

        var toggled: UInt32 = originalHint == 0 ? 1 : 0
        let setStatus = AudioObjectSetPropertyData(
            system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &toggled
        )
        if setStatus == noErr {
            _ = tracker.semaphore.wait(timeout: .now() + .milliseconds(300))
            testQueue.sync {}
        }

        MediaListenerRegistry.shared.unregister(id)
        let removeStatus = AudioObjectRemovePropertyListener(
            system, &address, audioPropertyListenerProc, UnsafeMutableRawPointer(bitPattern: id)
        )
        guard removeStatus == noErr, !MediaListenerRegistry.shared.isRegistered(id) else { return false }

        testQueue.sync {}
        tracker.reset()

        var restore = originalHint
        _ = AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &restore)
        _ = AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &toggled)
        _ = AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &restore)
        _ = tracker.semaphore.wait(timeout: .now() + .milliseconds(100))
        testQueue.sync {}

        return tracker.count == 0
    }
}

/// Reads activity metadata only: no capture session, audio tap, or permission request.
@MainActor
final class ActivityMonitor {
    var onChange: (() -> Void)?

    private var meetingUntil = Date.distantPast
    private var videoUntil = Date.distantPast
    private var meetingReason = "Microphone in use"
    private var lastVideoForeground: String?
    private var meetingActive = false
    private var videoActive = false

    private var isMonitoringActive = true
    private var monitorsMeetings = false
    private var monitorsVideo = false
    private var videoFrontmostOnly = false
    private var calendarEnabled = false
    private var calendarAcceptedOnly = false
    private var calendarSelectedIDs: Set<String>?

    private var gameApp: (pid: pid_t, bundleID: String, isGame: Bool)?
    private var gameBundleCache: [URL: Bool] = [:]
    private var fullscreenCache: (pid: pid_t, bundleID: String, until: Date, coversDisplay: Bool)?

    private let calendar = CalendarPauseMonitor()
    private let sensor = MediaSensor()
    nonisolated(unsafe) private var spaceObserverToken: NSObjectProtocol?

    private static let browsers = MediaBundleClassifier.browsers
    private static let videoApps = MediaBundleClassifier.videoApps
    private static let meetingApps = MediaBundleClassifier.meetingApps

    init() {
        sensor.setHandler { [weak self] snapshot in
            self?.handleSensorUpdate(snapshot)
        }
        calendar.onChange = { [weak self] in
            self?.onChange?()
        }
    }

    deinit {
        sensor.stop()
        if let spaceObserverToken {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserverToken)
        }
    }

    func setMonitoring(active: Bool, meetings: Bool, video: Bool, calendar pauseForCalendar: Bool? = nil) {
        isMonitoringActive = active
        monitorsMeetings = meetings
        monitorsVideo = video
        sensor.configure(active: active, meetings: meetings, video: video)

        if let pauseForCalendar {
            calendarEnabled = pauseForCalendar
            if !pauseForCalendar {
                calendar.stop(releaseStore: true)
            }
        }
        if !active {
            // Preserve cached calendar events across transient pause/lock when pauseForCalendar is enabled.
            calendar.stop(releaseStore: false)
            fullscreenCache = nil
        }
        if !active || !meetings {
            meetingUntil = .distantPast
            meetingActive = false
        }
        if !active || !video {
            videoUntil = .distantPast
            videoActive = false
        }
    }

    func stop() {
        setMonitoring(active: false, meetings: false, video: false, calendar: false)
        calendar.stop(releaseStore: true)
        if let token = spaceObserverToken {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            spaceObserverToken = nil
        }
    }

    var nextReevalDate: Date? {
        nextReevalDate(after: Date())
    }

    func nextReevalDate(after now: Date) -> Date? {
        var earliest: Date?
        func consider(_ date: Date?) {
            if let date, date > now {
                earliest = earliest.map { min($0, date) } ?? date
            }
        }
        if !meetingActive { consider(meetingUntil) }
        if !videoActive { consider(videoUntil) }
        if calendarEnabled {
            consider(
                calendar.nextBoundaryDate(
                    after: now, acceptedOnly: calendarAcceptedOnly, selectedIDs: calendarSelectedIDs
                ))
        }
        if let cached = fullscreenCache, cached.until > now {
            consider(cached.until)
        }
        return earliest
    }

    func pauseReason(settings: AppSettings, now: Date = Date(), focusIsPaused: Bool = false) -> String? {
        let preferences = settings.adaptivePause
        calendarEnabled = preferences.pauseForCalendar
        calendarAcceptedOnly = preferences.acceptedCalendarEventsOnly
        calendarSelectedIDs = preferences.selectedCalendarIDs
        videoFrontmostOnly = preferences.videoFrontmostOnly

        let calendarBusy =
            preferences.pauseForCalendar
            && calendar.isBusy(
                now: now, acceptedOnly: preferences.acceptedCalendarEventsOnly,
                selectedIDs: preferences.selectedCalendarIDs
            )
        if !preferences.pauseForCalendar {
            calendar.stop(releaseStore: true)
        }
        if !settings.pauseForMeetings {
            meetingUntil = .distantPast
            meetingActive = false
        }
        if !settings.pauseForVideo {
            videoUntil = .distantPast
            videoActive = false
        }
        if !settings.pauseForMeetings && !settings.pauseForVideo {
            monitorsMeetings = false
            monitorsVideo = false
            sensor.configure(active: false, meetings: false, video: false)
        }

        if focusIsPaused { return "Paused for your Focus" }

        let foreground = FrontmostAppCache.shared.current
        if let id = foreground.bundleIdentifier {
            if fullscreenCache?.pid != foreground.pid || fullscreenCache?.bundleID != id {
                fullscreenCache = nil
            }
            if settings.excludedBundleIDs.contains(id),
                !preferences.fullscreenOnlyBundleIDs.contains(id)
                    || occupiesDisplay(pid: foreground.pid, bundleID: id, now: now)
            {
                return "Paused for \(foreground.localizedName ?? "an excluded app")"
            }
            if preferences.pauseForGames && isGameApplication(foreground, bundleID: id) {
                return "Paused while playing a game"
            }
        } else {
            fullscreenCache = nil
        }

        if calendarBusy { return "Paused for a calendar event" }
        return mediaPauseReason(settings: settings, foreground: foreground.bundleIdentifier ?? "", now: now)
    }

    private func evaluateMedia(
        _ snapshot: MediaSnapshot,
        meetings: Bool,
        video: Bool,
        foreground: String,
        videoForeground: String?
    ) -> (microphone: Bool, camera: Bool, meetingAudio: Bool, videoAudio: Bool) {
        let microphone = meetings && snapshot.microphoneRunning
        let camera = meetings && !microphone && snapshot.cameraRunning
        var meetingAudio = false
        var videoAudio = false

        if snapshot.usesProcessList {
            for bundleID in snapshot.outputBundleIDs {
                if meetings && !meetingAudio && Self.matches(bundleID, apps: Self.meetingApps) {
                    meetingAudio = true
                }
                if video && !videoAudio {
                    // Safari can route sound through a WebKit helper shared with other apps.
                    let browserHelper =
                        bundleID.hasPrefix("com.apple.WebKit.") && Self.matches(foreground, apps: Self.browsers)
                    let isVideoPlayer =
                        Self.matches(bundleID, apps: Self.browsers) || Self.matches(bundleID, apps: Self.videoApps)
                    let foregroundMatches = videoForeground.map { Self.matchesPrefix(bundleID, target: $0) } ?? true
                    if browserHelper || (foregroundMatches && isVideoPlayer) {
                        videoAudio = true
                    }
                }
                if (!meetings || meetingAudio) && (!video || videoAudio) { break }
            }
        } else if snapshot.fallbackOutputRunning {
            meetingAudio = meetings && Self.matches(foreground, apps: Self.meetingApps)
            videoAudio =
                video
                && (Self.matches(foreground, apps: Self.browsers) || Self.matches(foreground, apps: Self.videoApps))
        }

        return (microphone, camera, meetingAudio, videoAudio)
    }

    private func handleSensorUpdate(_ snapshot: MediaSnapshot) {
        guard isMonitoringActive && (monitorsMeetings || monitorsVideo) else { return }
        let now = Date()
        let foreground = FrontmostAppCache.shared.current.bundleIdentifier ?? ""
        let hit = evaluateMedia(
            snapshot,
            meetings: monitorsMeetings,
            video: monitorsVideo,
            foreground: foreground,
            videoForeground: videoFrontmostOnly ? foreground : nil
        )
        let wasMeetingActive = meetingActive
        let oldMeetingReason = meetingReason
        let wasVideoActive = videoActive

        if monitorsMeetings {
            if hit.microphone || hit.camera || hit.meetingAudio {
                meetingReason =
                    hit.microphone ? "Microphone in use" : hit.camera ? "Camera in use" : "Meeting app audio"
                meetingUntil = now.addingTimeInterval(5)
                meetingActive = true
            } else if meetingActive {
                meetingUntil = now.addingTimeInterval(5)
                meetingActive = false
            }
        } else {
            meetingUntil = .distantPast
            meetingActive = false
        }

        if monitorsVideo {
            if hit.videoAudio {
                videoUntil = now.addingTimeInterval(5)
                videoActive = true
            } else if videoActive {
                videoUntil = now.addingTimeInterval(5)
                videoActive = false
            }
        } else {
            videoUntil = .distantPast
            videoActive = false
        }

        let meetingChanged =
            meetingActive != wasMeetingActive || (meetingActive && meetingReason != oldMeetingReason)
        let videoChanged = videoActive != wasVideoActive
        if meetingChanged || videoChanged {
            onChange?()
        }
    }

    private func mediaPauseReason(settings: AppSettings, foreground: String, now: Date) -> String? {
        guard settings.pauseForMeetings || settings.pauseForVideo else {
            monitorsMeetings = false
            monitorsVideo = false
            sensor.configure(active: false, meetings: false, video: false)
            meetingUntil = .distantPast
            videoUntil = .distantPast
            meetingActive = false
            videoActive = false
            return nil
        }

        monitorsMeetings = settings.pauseForMeetings
        monitorsVideo = settings.pauseForVideo
        sensor.configure(active: isMonitoringActive, meetings: settings.pauseForMeetings, video: settings.pauseForVideo)

        let videoForeground = settings.adaptivePause.videoFrontmostOnly ? foreground : nil
        if videoForeground != lastVideoForeground {
            lastVideoForeground = videoForeground
            videoUntil = .distantPast
            videoActive = false
        }
        if meetingUntil.timeIntervalSince(now) > 5 { meetingUntil = .distantPast }
        if videoUntil.timeIntervalSince(now) > 5 { videoUntil = .distantPast }

        let hit = evaluateMedia(
            sensor.snapshot(),
            meetings: settings.pauseForMeetings,
            video: settings.pauseForVideo,
            foreground: foreground,
            videoForeground: videoForeground
        )

        if settings.pauseForMeetings {
            if hit.microphone || hit.camera || hit.meetingAudio {
                meetingReason =
                    hit.microphone ? "Microphone in use" : hit.camera ? "Camera in use" : "Meeting app audio"
                meetingUntil = now.addingTimeInterval(5)
                meetingActive = true
            } else if meetingActive {
                meetingUntil = now.addingTimeInterval(5)
                meetingActive = false
            }
        } else {
            meetingUntil = .distantPast
            meetingActive = false
        }

        if settings.pauseForVideo {
            if hit.videoAudio {
                videoUntil = now.addingTimeInterval(5)
                videoActive = true
            } else if videoActive {
                videoUntil = now.addingTimeInterval(5)
                videoActive = false
            }
        } else {
            videoUntil = .distantPast
            videoActive = false
        }

        if settings.pauseForMeetings && now < meetingUntil { return meetingReason }
        if settings.pauseForVideo && now < videoUntil { return "Video or browser audio" }
        return nil
    }

    private func isGameApplication(_ application: FrontmostAppCache.AppInfo, bundleID: String) -> Bool {
        if let cached = gameApp, cached.pid == application.pid && cached.bundleID == bundleID {
            return cached.isGame
        }
        let isGame = isGameBundle(at: application.bundleURL)
        gameApp = (application.pid, bundleID, isGame)
        return isGame
    }

    private func isGameBundle(at url: URL?) -> Bool {
        guard let url else { return false }
        if let cached = gameBundleCache[url] { return cached }
        let info = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any]
        let category = info?["LSApplicationCategoryType"] as? String ?? ""
        let isGame =
            category == "public.app-category.games"
            || (category.hasPrefix("public.app-category.") && category.hasSuffix("-games"))
        if gameBundleCache.count >= 64 {
            gameBundleCache.removeAll(keepingCapacity: true)
        }
        gameBundleCache[url] = isGame
        return isGame
    }

    private func occupiesDisplay(pid: pid_t, bundleID: String, now: Date) -> Bool {
        if let cached = fullscreenCache, cached.pid == pid && cached.bundleID == bundleID,
            now < cached.until, cached.until.timeIntervalSince(now) <= 2
        {
            return cached.coversDisplay
        }
        if spaceObserverToken == nil {
            spaceObserverToken = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let hadCache = self.fullscreenCache != nil
                    self.fullscreenCache = nil
                    if hadCache && self.isMonitoringActive {
                        self.onChange?()
                    }
                }
            }
        }
        let displayBounds = DisplayBoundsCache.shared.bounds
        // Query window geometry without reading names or capturing window contents.
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let covers = windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                window[kCGWindowLayer as String] as? Int == 0,
                (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return displayBounds.contains { Self.coversDisplay(frame, display: $0) }
        }
        fullscreenCache = (pid, bundleID, now.addingTimeInterval(2), covers)
        return covers
    }

    private static func coversDisplay(_ frame: CGRect, display: CGRect) -> Bool {
        abs(frame.minX - display.minX) <= 2 && abs(frame.maxX - display.maxX) <= 2
            && abs(frame.minY - display.minY) <= 2 && abs(frame.maxY - display.maxY) <= 2
    }

    private static func matchesPrefix(_ bundleID: String, target: String) -> Bool {
        MediaBundleClassifier.matchesPrefix(bundleID, target: target)
    }

    private static func matches(_ bundleID: String, apps: [String]) -> Bool {
        MediaBundleClassifier.matches(bundleID, apps: apps)
    }

    static func smokeCheck() -> Bool {
        let cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
        let microphonePermission = AVCaptureDevice.authorizationStatus(for: .audio)
        let monitor = ActivityMonitor()
        defer { monitor.stop() }
        var settings = AppSettings()
        let now = Date()
        monitor.meetingUntil = now.addingTimeInterval(60)
        monitor.videoUntil = now.addingTimeInterval(60)
        _ = monitor.pauseReason(settings: settings, now: now)
        guard monitor.meetingUntil <= now.addingTimeInterval(5.5),
            monitor.videoUntil <= now.addingTimeInterval(5.5)
        else { return false }

        // Active -> inactive transition via mediaPauseReason preserves the 5s holdover.
        let holdoverMonitor = ActivityMonitor()
        defer { holdoverMonitor.stop() }
        var holdoverSettings = AppSettings()
        holdoverSettings.pauseForMeetings = true
        holdoverSettings.pauseForVideo = true
        holdoverSettings.adaptivePause.videoFrontmostOnly = false
        holdoverMonitor.isMonitoringActive = false
        holdoverMonitor.meetingActive = true
        holdoverMonitor.meetingUntil = now.addingTimeInterval(-10)
        holdoverMonitor.videoActive = true
        holdoverMonitor.videoUntil = now.addingTimeInterval(-10)
        let holdoverReason = holdoverMonitor.mediaPauseReason(
            settings: holdoverSettings, foreground: "com.apple.Notes", now: now
        )
        guard holdoverReason == "Microphone in use",
            !holdoverMonitor.meetingActive,
            abs(holdoverMonitor.meetingUntil.timeIntervalSince(now) - 5) < 0.1,
            !holdoverMonitor.videoActive,
            abs(holdoverMonitor.videoUntil.timeIntervalSince(now) - 5) < 0.1,
            holdoverMonitor.nextReevalDate(after: now) == holdoverMonitor.meetingUntil,
            holdoverMonitor.nextReevalDate(after: now.addingTimeInterval(5.5)) == nil
        else { return false }

        // Disabling only pauseForMeetings while pauseForVideo stays on clears meeting holdover state.
        holdoverMonitor.meetingActive = true
        holdoverMonitor.meetingUntil = now.addingTimeInterval(5)
        holdoverMonitor.videoActive = true
        holdoverMonitor.videoUntil = now.addingTimeInterval(5)
        holdoverMonitor.setMonitoring(active: true, meetings: false, video: true)
        guard !holdoverMonitor.meetingActive, holdoverMonitor.meetingUntil == .distantPast,
            holdoverMonitor.videoActive, holdoverMonitor.videoUntil > now
        else { return false }

        // Unrelated audio process start/stop must not wake AppModel when meeting/video state is unchanged.
        let sensorMonitor = ActivityMonitor()
        defer { sensorMonitor.stop() }
        var sensorChanges = 0
        sensorMonitor.onChange = { sensorChanges += 1 }
        sensorMonitor.isMonitoringActive = true
        sensorMonitor.monitorsMeetings = true
        sensorMonitor.monitorsVideo = true
        sensorMonitor.videoFrontmostOnly = false
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true, outputBundleIDs: ["com.apple.Music"]))
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true))
        guard sensorChanges == 0 else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(microphoneRunning: true, usesProcessList: true))
        guard sensorChanges == 1, sensorMonitor.meetingActive, sensorMonitor.meetingReason == "Microphone in use"
        else { return false }
        sensorMonitor.handleSensorUpdate(
            MediaSnapshot(microphoneRunning: true, usesProcessList: true, outputBundleIDs: ["com.apple.Music"]))
        guard sensorChanges == 1 else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(cameraRunning: true, usesProcessList: true))
        guard sensorChanges == 2, sensorMonitor.meetingActive, sensorMonitor.meetingReason == "Camera in use"
        else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true))
        guard sensorChanges == 3, !sensorMonitor.meetingActive else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true, outputBundleIDs: ["com.apple.Music"]))
        guard sensorChanges == 3 else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true, outputBundleIDs: ["org.videolan.vlc"]))
        guard sensorChanges == 4, sensorMonitor.videoActive else { return false }
        sensorMonitor.handleSensorUpdate(MediaSnapshot(usesProcessList: true))
        guard sensorChanges == 5, !sensorMonitor.videoActive else { return false }

        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        return monitor.pauseReason(settings: settings) == nil
            && monitor.nextReevalDate(after: now) == nil
            && monitor.pauseReason(settings: settings, focusIsPaused: true) == "Paused for your Focus"
            && matches("com.google.Chrome.helper", apps: browsers)
            && !matches("com.google.ChromeOther", apps: browsers)
            && matches("us.zoom.xos", apps: meetingApps)
            && !MediaBundleClassifier.isRelevantOutput("com.apple.Music", meetings: true, video: true)
            && MediaBundleClassifier.isRelevantOutput("us.zoom.xos", meetings: true, video: false)
            && !MediaBundleClassifier.isRelevantOutput("us.zoom.xos", meetings: false, video: true)
            && MediaBundleClassifier.isRelevantOutput("com.apple.WebKit.GPU", meetings: false, video: true)
            && MediaBundleClassifier.isRelevantOutput("org.videolan.vlc", meetings: false, video: true)
            && coversDisplay(
                CGRect(x: -1920, y: 60, width: 1920, height: 1080),
                display: CGRect(x: -1920, y: 60, width: 1920, height: 1080))
            && !coversDisplay(
                CGRect(x: 0, y: 24, width: 1920, height: 1056),
                display: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            && FrontmostAppCache.smokeCheck()
            && MediaSensor.smokeCheckProcessRetry()
            && MediaSensor.smokeCheckGenerationFence()
            && MediaSensor.smokeCheckListenerRemoval()
            && AVCaptureDevice.authorizationStatus(for: .video) == cameraPermission
            && AVCaptureDevice.authorizationStatus(for: .audio) == microphonePermission
    }
}
