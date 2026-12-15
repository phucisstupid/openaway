import AVFoundation
import AppKit
import CoreAudio
import CoreGraphics
import OpenAwayCore

/// Reads activity metadata only: no capture session, audio tap, or permission request.
@MainActor
final class ActivityMonitor {
    private var nextPoll = Date.distantPast
    private var meetingUntil = Date.distantPast
    private var videoUntil = Date.distantPast
    private var meetingReason = "Microphone in use"
    private var lastVideoForeground: String?
    private var gameApp: (pid: pid_t, bundleID: String)?
    private var isGame = false
    private var fullscreenApp: (pid: pid_t, bundleID: String)?
    private var nextFullscreenPoll = Date.distantPast
    private var isFullscreen = false
    private let calendar = CalendarPauseMonitor()

    private static let browsers = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
        "org.chromium.Chromium", "org.mozilla.firefox", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "com.operasoftware.Opera",
        "net.imput.helium",
    ]
    private static let videoApps = [
        "com.apple.TV", "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina",
    ]
    private static let meetingApps = [
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp", "com.webex.meetingmanager", "com.tinyspeck.slackmacgap",
        "com.hnc.Discord",
    ]

    private lazy var cameras: AVCaptureDevice.DiscoverySession = {
        let external: AVCaptureDevice.DeviceType
        if #available(macOS 14, *) { external = .external } else { external = .externalUnknown }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, external], mediaType: .video, position: .unspecified
        )
    }()

    func pauseReason(settings: AppSettings, now: Date = Date(), focusIsPaused: Bool = false) -> String? {
        let foreground = NSWorkspace.shared.frontmostApplication
        let preferences = settings.adaptivePause
        let calendarBusy =
            preferences.pauseForCalendar
            && calendar.isBusy(
                now: now, acceptedOnly: preferences.acceptedCalendarEventsOnly,
                selectedIDs: preferences.selectedCalendarIDs)
        if !preferences.pauseForCalendar { calendar.stop() }

        if focusIsPaused { return "Paused for your Focus" }
        if let foreground, let id = foreground.bundleIdentifier {
            if fullscreenApp?.pid != foreground.processIdentifier || fullscreenApp?.bundleID != id {
                fullscreenApp = nil
                nextFullscreenPoll = .distantPast
            }
            if settings.excludedBundleIDs.contains(id),
                !preferences.fullscreenOnlyBundleIDs.contains(id) || occupiesDisplay(foreground, bundleID: id, now: now)
            {
                return "Paused for \(foreground.localizedName ?? "an excluded app")"
            }
            if preferences.pauseForGames && isGameApplication(foreground, bundleID: id) {
                return "Paused while playing a game"
            }
        } else {
            fullscreenApp = nil
            nextFullscreenPoll = .distantPast
        }
        if calendarBusy { return "Paused for a calendar event" }
        return mediaPauseReason(settings: settings, foreground: foreground?.bundleIdentifier ?? "", now: now)
    }

    private func mediaPauseReason(settings: AppSettings, foreground: String, now: Date) -> String? {
        guard settings.pauseForMeetings || settings.pauseForVideo else {
            nextPoll = .distantPast
            meetingUntil = .distantPast
            videoUntil = .distantPast
            return nil
        }
        let videoForeground = settings.adaptivePause.videoFrontmostOnly ? foreground : nil
        if videoForeground != lastVideoForeground {
            lastVideoForeground = videoForeground
            videoUntil = .distantPast
            nextPoll = .distantPast
        }
        if nextPoll.timeIntervalSince(now) > 2 { nextPoll = .distantPast }
        if meetingUntil.timeIntervalSince(now) > 5 { meetingUntil = .distantPast }
        if videoUntil.timeIntervalSince(now) > 5 { videoUntil = .distantPast }
        if now >= nextPoll {
            nextPoll = now.addingTimeInterval(2)
            var microphone = false
            var meetingAudio = false
            var videoAudio = false

            if #available(macOS 14.2, *), let processes = audioProcesses() {
                for process in processes {
                    if settings.pauseForMeetings, readUInt32(process, kAudioProcessPropertyIsRunningInput) == 1 {
                        microphone = true
                    }
                    guard readUInt32(process, kAudioProcessPropertyIsRunningOutput) == 1,
                        let bundleID = bundleID(for: process)
                    else { continue }
                    meetingAudio = meetingAudio || Self.matches(bundleID, apps: Self.meetingApps)
                    // Safari can route sound through a WebKit helper shared with other apps.
                    let browserHelper =
                        bundleID.hasPrefix("com.apple.WebKit.") && Self.matches(foreground, apps: Self.browsers)
                    let players = Self.browsers + Self.videoApps
                    let foregroundMatch = videoForeground.map { Self.matches(bundleID, apps: [$0]) } ?? true
                    videoAudio =
                        videoAudio || browserHelper || (foregroundMatch && Self.matches(bundleID, apps: players))
                }
            } else {
                // ponytail: older macOS exposes device-level activity, not its owner.
                // This can include duplex-device output; per-process checks need macOS 14.2+.
                microphone = defaultDeviceRunning(kAudioHardwarePropertyDefaultInputDevice)
                let output = defaultDeviceRunning(kAudioHardwarePropertyDefaultOutputDevice)
                meetingAudio = output && Self.matches(foreground, apps: Self.meetingApps)
                videoAudio = output && Self.matches(foreground, apps: Self.browsers + Self.videoApps)
            }

            if settings.pauseForMeetings {
                // Device discovery and this property do not open a capture input.
                let camera = !microphone && cameras.devices.contains { $0.isInUseByAnotherApplication }
                if microphone || camera || meetingAudio {
                    meetingReason = microphone ? "Microphone in use" : camera ? "Camera in use" : "Meeting app audio"
                    meetingUntil = now.addingTimeInterval(5)
                }
            }
            // ponytail: audio I/O from known browsers/players is a video heuristic.
            // Muted video may be missed; music or idle audio streams may match. Exact
            // browser playback would require an optional browser extension.
            if settings.pauseForVideo && videoAudio { videoUntil = now.addingTimeInterval(5) }
        }
        if settings.pauseForMeetings && now < meetingUntil { return meetingReason }
        if settings.pauseForVideo && now < videoUntil { return "Video or browser audio" }
        return nil
    }

    private func isGameApplication(_ application: NSRunningApplication, bundleID: String) -> Bool {
        let pid = application.processIdentifier
        if gameApp?.pid != pid || gameApp?.bundleID != bundleID {
            gameApp = (pid, bundleID)
            let category =
                application.bundleURL.flatMap(Bundle.init(url:))?
                .object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String ?? ""
            isGame =
                category == "public.app-category.games"
                || (category.hasPrefix("public.app-category.") && category.hasSuffix("-games"))
        }
        return isGame
    }

    private func occupiesDisplay(_ application: NSRunningApplication, bundleID: String, now: Date) -> Bool {
        let pid = application.processIdentifier
        if fullscreenApp?.pid == pid && fullscreenApp?.bundleID == bundleID,
            now < nextFullscreenPoll, nextFullscreenPoll.timeIntervalSince(now) <= 1
        {
            return isFullscreen
        }
        fullscreenApp = (pid, bundleID)
        nextFullscreenPoll = now.addingTimeInterval(1)
        let displayBounds = NSScreen.screens.compactMap { screen -> CGRect? in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { return nil }
            return CGDisplayBounds(id.uint32Value)
        }
        // Query window geometry without reading names or capturing window contents.
        let windows =
            CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        isFullscreen = windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                window[kCGWindowLayer as String] as? Int == 0,
                (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return displayBounds.contains { Self.coversDisplay(frame, display: $0) }
        }
        return isFullscreen
    }

    private static func coversDisplay(_ frame: CGRect, display: CGRect) -> Bool {
        abs(frame.minX - display.minX) <= 2 && abs(frame.maxX - display.maxX) <= 2
            && abs(frame.minY - display.minY) <= 2 && abs(frame.maxY - display.maxY) <= 2
    }

    private static func matches(_ bundleID: String, apps: [String]) -> Bool {
        apps.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }

    static func smokeCheck() -> Bool {
        let cameraPermission = AVCaptureDevice.authorizationStatus(for: .video)
        let microphonePermission = AVCaptureDevice.authorizationStatus(for: .audio)
        let monitor = ActivityMonitor()
        var settings = AppSettings()
        let now = Date()
        monitor.nextPoll = now.addingTimeInterval(60)
        monitor.meetingUntil = now.addingTimeInterval(60)
        monitor.videoUntil = now.addingTimeInterval(60)
        _ = monitor.pauseReason(settings: settings, now: now)
        guard monitor.nextPoll <= now.addingTimeInterval(2.5),
            monitor.meetingUntil <= now.addingTimeInterval(5.5),
            monitor.videoUntil <= now.addingTimeInterval(5.5)
        else { return false }
        settings.pauseForMeetings = false
        settings.pauseForVideo = false
        return monitor.pauseReason(settings: settings) == nil
            && monitor.pauseReason(settings: settings, focusIsPaused: true) == "Paused for your Focus"
            && matches("com.google.Chrome.helper", apps: browsers)
            && !matches("com.google.ChromeOther", apps: browsers)
            && matches("us.zoom.xos", apps: meetingApps)
            && coversDisplay(
                CGRect(x: -1920, y: 60, width: 1920, height: 1080),
                display: CGRect(x: -1920, y: 60, width: 1920, height: 1080))
            && !coversDisplay(
                CGRect(x: 0, y: 24, width: 1920, height: 1056),
                display: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            && AVCaptureDevice.authorizationStatus(for: .video) == cameraPermission
            && AVCaptureDevice.authorizationStatus(for: .audio) == microphonePermission
    }

    private func defaultDeviceRunning(_ selector: AudioObjectPropertySelector) -> Bool {
        guard let device = readUInt32(AudioObjectID(kAudioObjectSystemObject), selector), device != kAudioObjectUnknown
        else { return false }
        return readUInt32(device, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
    }

    private func readUInt32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    @available(macOS 14.2, *)
    private func audioProcesses() -> [AudioObjectID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        let status = processes.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    @available(macOS 14.2, *)
    private func bundleID(for process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        // CoreAudio explicitly transfers ownership of this CFString to the caller.
        return value.map { $0.takeRetainedValue() as String }
    }
}
