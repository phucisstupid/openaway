import AppKit
import Carbon
import SwiftUI
import WinkCore

extension Notification.Name {
    static let winkCommitDashboardEditing = Notification.Name("org.wink.Wink.commitDashboardEditing")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private struct StatusWidthKey: Hashable {
        let digits: Int
        let symbol: String
    }

    private(set) var model: AppModel!
    private var statusItem: NSStatusItem?
    private var statusSymbol: String?
    private var statusSymbolImages: [String: NSImage] = [:]
    private var statusMenuIsOpen = false
    private var openMenuStatusTitle: String?
    private var statusTrackingArea: NSTrackingArea?
    private var statusWidthKey: StatusWidthKey?
    private var statusWidthCache: [StatusWidthKey: CGFloat] = [:]
    private var lastStatusAccessibilityValue: String?
    private(set) var isStatusItemHovered = false
    private var dashboard: NSWindow?
    private var breakWindows: [NSWindow] = []
    private var reminderPanel: NSPanel?
    private var previousApplication: NSRunningApplication?
    private var previousPresentationOptions: NSApplication.PresentationOptions?
    private var previousActivationPolicy: NSApplication.ActivationPolicy?
    private var strictControlsActive = false
    private var dashboardWasVisible = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var localObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var screenSignature = ""
    private var activeBreakDisplayID: String?
    private var rebuildingWindows = false
    private var smokeTesting = false
    private var openTimerOnLaunch = false
    private var animateTransitions = true
    private var breakFadeTimer: Timer?
    private var reminderPresented = false
    private var reminderFadeTimer: Timer?
    private var reminderPointerTimer: Timer?
    private var lastTrackedPointer: NSPoint?
    private var lastTrackedReminderSize: NSSize?
    private var reminderPointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private var reminderLayoutKind: ReminderKind?
    private var reminderLayoutHeadsUpTitle: String?
    private var reminderLayoutAppearance = WellnessReminderAppearance()
    private var reminderLayoutFollowsPointer = false
    private var lastReminderAnnouncementTopic: String?
    private static let windowSpacing = NSSize(
        width: ViewSpacing.standardDistance(along: .horizontal),
        height: ViewSpacing.standardDistance(along: .vertical))
    private var isRecordingShortcut = false
    private var lastKnownCalendarAccess = false
    private lazy var globalShortcuts = GlobalShortcuts { [weak self] in self?.performShortcut($0) }
    private static let strictPresentationOptions: NSApplication.PresentationOptions = [
        .hideDock, .hideMenuBar, .disableProcessSwitching, .disableHideApplication,
    ]
    static let dashboardDefaultWidth: CGFloat = 740
    static let dashboardDefaultHeight: CGFloat = 780
    static let dashboardMinHeight: CGFloat = 500
    static let dashboardFrameAutosaveName = "WinkDashboardExpanded"

    var isStatusMenuOpen: Bool { statusMenuIsOpen }
    var hasLoadedDashboardContent: Bool { dashboard?.contentViewController != nil }
    var hasOpenBreakWindows: Bool { !breakWindows.isEmpty }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let smoke = ProcessInfo.processInfo.arguments.contains("--smoke-test")
        let interactiveSmoke = smoke && ProcessInfo.processInfo.arguments.contains("--interactive")
        smokeTesting = smoke
        animateTransitions = !smoke || interactiveSmoke
        model = AppModel(persists: !smoke, eagerBreakImage: false)
        WinkScriptCommand.model = model
        model.coordinator = self
        if let model, !smoke { registerShortcutDependencies(model) }
        if smoke {
            model.settings.idlePauseEnabled = false
            model.settings.soundEnabled = false
            model.settings.postureReminderEnabled = false
            model.settings.pauseForMeetings = false
            model.settings.pauseForVideo = false
        }
        installStatusItem()
        refreshGlobalShortcuts()
        installObservers()
        applyAppearance()
        lastKnownCalendarAccess = CalendarPauseMonitor.hasAccess
        model.begin()
        if interactiveSmoke {
            model.selectedPage = "general"
        }
        // The first launch is discoverable; closing this window leaves the timer running.
        if !UserDefaults.standard.bool(forKey: "hasLaunched.v1")
            || ProcessInfo.processInfo.arguments.contains("--show-dashboard") || openTimerOnLaunch || smoke
        {
            showDashboard()
            if !smoke { UserDefaults.standard.set(true, forKey: "hasLaunched.v1") }
        }
        if smoke && !interactiveSmoke {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.runSmokeTest() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !model.engine.isStrictBreak else { return true }
        showDashboard()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model?.refreshBrowserBridge()
        let hasCalendarAccess = CalendarPauseMonitor.hasAccess
        let calendarAccessChanged = hasCalendarAccess != lastKnownCalendarAccess
        lastKnownCalendarAccess = hasCalendarAccess
        if calendarAccessChanged, model?.settings.adaptivePause.pauseForCalendar == true {
            model?.handleMonitorChange()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let launchURL = BreakWidgetSnapshot.launchURL, urls.contains(launchURL) else { return }
        if model == nil {
            openTimerOnLaunch = true
        } else {
            showDashboard(page: "general")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        if let trackingArea = statusTrackingArea, let button = statusItem?.button {
            button.removeTrackingArea(trackingArea)
        }
        statusTrackingArea = nil
        endDashboardEditing()
        model?.stop()
        globalShortcuts.invalidate()
        closeBreakWindows(restoreApplication: false)
        hideReminderPanel()
        reminderPanel?.contentView = nil
        reminderPanel?.close()
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for observer in localObservers { NotificationCenter.default.removeObserver(observer) }
        for observer in distributedObservers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    @objc(mouseEntered:)
    private func handleStatusItemMouseEntered(_ event: NSEvent) {
        isStatusItemHovered = true
        model.refreshForUI()
    }

    @objc(mouseExited:)
    private func handleStatusItemMouseExited(_ event: NSEvent) {
        isStatusItemHovered = false
    }

    private func reconcileStatusItemHover() {
        guard isStatusItemHovered else { return }
        if let window = statusItem?.button?.window, window.frame.contains(NSEvent.mouseLocation) {
            return
        }
        isStatusItemHovered = false
    }

    func endDashboardEditing() {
        NotificationCenter.default.post(name: .winkCommitDashboardEditing, object: nil)
        model?.setSliderEditing(false)
        dashboard?.endFieldEditing()
    }

    static func parseSavedWindowFrame(_ descriptor: String?) -> NSRect? {
        guard let descriptor else { return nil }
        let parts = descriptor.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 4,
            let x = Double(parts[0]), let y = Double(parts[1]),
            let width = Double(parts[2]), let height = Double(parts[3]),
            x.isFinite, y.isFinite, width.isFinite, height.isFinite,
            width > 0, height > 0
        else { return nil }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private static func normalizedSavedDashboardFrame(_ descriptor: String?) -> NSRect? {
        guard let saved = parseSavedWindowFrame(descriptor) else { return nil }
        return NSRect(
            x: saved.origin.x,
            y: saved.origin.y,
            width: max(dashboardDefaultWidth, saved.width),
            height: max(dashboardMinHeight, saved.height))
    }

    static func centeredDashboardFrame(
        preferredSize: NSSize,
        in visibleFrame: NSRect,
        spacing: NSSize? = nil
    ) -> NSRect {
        let spacing = spacing ?? windowSpacing
        let insetX = min(spacing.width, max(0, visibleFrame.width / 4))
        let insetY = min(spacing.height, max(0, visibleFrame.height / 4))
        let available = visibleFrame.insetBy(dx: insetX, dy: insetY)
        let size = NSSize(
            width: min(preferredSize.width, available.width),
            height: min(preferredSize.height, available.height))
        return NSRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2,
            width: size.width,
            height: size.height)
    }

    static func resolvedDashboardFrame(
        existingFrame: NSRect?,
        savedFrameDescriptor: String?,
        visibleFrames: [NSRect],
        preferredVisibleFrame: NSRect?,
        spacing: NSSize? = nil
    ) -> NSRect {
        let fallbackVisible =
            preferredVisibleFrame ?? visibleFrames.first ?? NSRect(x: 0, y: 0, width: 1440, height: 960)
        if let existingFrame {
            if visibleFrames.isEmpty || visibleFrames.contains(where: { $0.intersects(existingFrame) }) {
                return existingFrame
            }
            return centeredDashboardFrame(preferredSize: existingFrame.size, in: fallbackVisible, spacing: spacing)
        }
        if let restored = normalizedSavedDashboardFrame(savedFrameDescriptor) {
            if visibleFrames.isEmpty || visibleFrames.contains(where: { $0.intersects(restored) }) {
                return restored
            }
            return centeredDashboardFrame(preferredSize: restored.size, in: fallbackVisible, spacing: spacing)
        }
        return centeredDashboardFrame(
            preferredSize: NSSize(width: dashboardDefaultWidth, height: dashboardDefaultHeight),
            in: fallbackVisible,
            spacing: spacing)
    }

    static func shouldSuppressDashboard(
        isStrictBreak: Bool,
        breakWindowFrames: [NSRect],
        screenCount: Int,
        resolvedDashboardFrame: NSRect
    ) -> Bool {
        if isStrictBreak { return true }
        guard !breakWindowFrames.isEmpty else { return false }
        let coversAll = screenCount > 0 && breakWindowFrames.count >= screenCount
        if coversAll { return true }
        return breakWindowFrames.contains { $0.intersects(resolvedDashboardFrame) }
    }

    func showDashboard(page: String? = nil) {
        guard !model.engine.isStrictBreak else { return }
        if model.isPreviewing {
            model.closePreview()
        }
        let screens = NSScreen.screens
        let visibleFrames = screens.map(\.visibleFrame)
        let preferredVisibleFrame = (dashboard?.screen ?? NSScreen.main ?? screens.first)?.visibleFrame
        let savedFrameDescriptor =
            dashboard == nil && !smokeTesting
            ? UserDefaults.standard.string(forKey: "NSWindow Frame \(Self.dashboardFrameAutosaveName)")
            : nil
        let targetFrame = Self.resolvedDashboardFrame(
            existingFrame: dashboard?.frame,
            savedFrameDescriptor: savedFrameDescriptor,
            visibleFrames: visibleFrames,
            preferredVisibleFrame: preferredVisibleFrame)
        if Self.shouldSuppressDashboard(
            isStrictBreak: model.engine.isStrictBreak,
            breakWindowFrames: breakWindows.map(\.frame),
            screenCount: screens.count,
            resolvedDashboardFrame: targetFrame)
        {
            return
        }
        if let page { model.selectedPage = page }
        model.invalidateBrowserRegistrationCache()
        model.ensureBreakImageLoaded()
        if dashboard == nil {
            let width = Self.dashboardDefaultWidth
            let window = DashboardWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: 750),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "Wink"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = false
            window.minSize = NSSize(width: width, height: Self.dashboardMinHeight)
            window.isReleasedWhenClosed = false
            installDashboardContent(in: window)
            window.delegate = self
            let restoredSavedFrame: Bool
            if !smokeTesting, let savedFrame = Self.normalizedSavedDashboardFrame(savedFrameDescriptor),
                visibleFrames.isEmpty || visibleFrames.contains(where: { $0.intersects(savedFrame) })
            {
                restoredSavedFrame = window.setFrameUsingName(Self.dashboardFrameAutosaveName)
            } else {
                restoredSavedFrame = false
            }
            let restoredInvalid =
                !restoredSavedFrame
                || (!visibleFrames.isEmpty && !visibleFrames.contains(where: { $0.intersects(window.frame) }))
                || breakWindows.contains { $0.frame.intersects(window.frame) }
            if restoredInvalid {
                window.setFrame(targetFrame, display: false)
            }
            if !smokeTesting {
                window.setFrameAutosaveName(Self.dashboardFrameAutosaveName)
            }
            dashboard = window
        }
        if let window = dashboard {
            let needsRelayout = window.contentViewController == nil
            let isOffScreen =
                !visibleFrames.isEmpty && !visibleFrames.contains(where: { $0.intersects(window.frame) })
            if needsRelayout {
                installDashboardContent(in: window)
            }
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            if needsRelayout || isOffScreen {
                window.setFrame(targetFrame, display: false)
            }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        model.refreshForUI()
    }

    private func installDashboardContent(in window: NSWindow) {
        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin
        let sidebar = NSSplitViewItem(
            sidebarWithViewController: NSHostingController(rootView: DashboardSidebarView(model: model)))
        sidebar.minimumThickness = 200
        sidebar.maximumThickness = 200
        sidebar.canCollapse = false
        sidebar.allowsFullHeightLayout = true
        sidebar.titlebarSeparatorStyle = .none
        controller.addSplitViewItem(sidebar)
        let detail = NSSplitViewItem(viewController: NSHostingController(rootView: DashboardView(model: model)))
        detail.minimumThickness = 522
        #if compiler(>=6.2)
            if #available(macOS 26, *) {
                // Let AppKit inset the form for the system sidebar.
                detail.automaticallyAdjustsSafeAreaInsets = true
            }
        #endif
        controller.addSplitViewItem(detail)
        window.contentViewController = controller
        // Give the sidebar focus before AppKit can scroll the form to its first text field.
        window.contentView?.layoutSubtreeIfNeeded()
        let sidebarView = sidebar.viewController.view
        if let list = sidebarView.nextValidKeyView, list.isDescendant(of: sidebarView) {
            window.initialFirstResponder = list
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === dashboard else { return }
        endDashboardEditing()
        window.contentViewController = nil
        window.contentView = nil
        model.evictBreakImageIfIdle()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === dashboard else { return }
        model.ensureBreakImageLoaded()
        model.refreshForUI()
    }

    func applyAppearance() {
        switch model.settings.appearance {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    func announce(_ text: String) {
        guard !smokeTesting, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    func synchronizeBreakWindows() {
        guard !rebuildingWindows else { return }
        rebuildingWindows = true
        defer { rebuildingWindows = false }
        let strict = model.engine.isStrictBreak
        let frontmostBeforeStrict = strict && !strictControlsActive ? NSWorkspace.shared.frontmostApplication : nil
        synchronizeStrictControls(active: strict)
        let shouldShow = (model.isPreviewing || model.engine.phase == .resting) && !model.hidesStrictBreakWindows
        guard shouldShow else {
            if !breakWindows.isEmpty || previousPresentationOptions != nil {
                closeBreakWindows(restoreApplication: !model.hidesStrictBreakWindows)
            } else {
                if !strictControlsActive && dashboardWasVisible {
                    dashboardWasVisible = false
                    dashboard?.orderFront(nil)
                }
                if !model.engine.hasActiveBreak {
                    previousApplication = nil
                }
            }
            if !model.engine.hasActiveBreak { activeBreakDisplayID = nil }
            return
        }
        let screens = breakDisplays(selected: strict ? "all" : model.settings.breakPresentation.display)
        guard !screens.isEmpty else {
            if !breakWindows.isEmpty || previousPresentationOptions != nil {
                closeBreakWindows(restoreApplication: true)
            }
            return
        }
        let displaySignature = screens.map { screen in
            "\(screen.preferenceID ?? screen.localizedName):\(screen.frame)"
        }
        let signature = "\(strict)|" + displaySignature.joined(separator: "|")
        if !breakWindows.isEmpty && signature == screenSignature {
            if strict { enterStrictPresentation() }
            return
        }
        if !breakWindows.isEmpty {
            closeBreakWindows(restoreApplication: false, preserveStrictPresentation: strict)
        }
        if model.settings.breakTheme == "blurImage" {
            model.ensureBreakImageLoaded()
        }
        if previousApplication == nil {
            previousApplication = frontmostBeforeStrict ?? NSWorkspace.shared.frontmostApplication
        }
        screenSignature = signature
        statusItem?.menu?.cancelTracking()
        hideReminderPanel()
        for screen in screens {
            let frame = screen.frame
            let window = BreakWindow(
                contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            if !strict {
                window.onEscape = { [weak self] isRepeat in self?.model.handleEscape(isRepeat: isRepeat) }
            }
            window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.isOpaque = false
            window.hasShadow = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.alphaValue = animateTransitions ? 0 : 1
            let hosting = NSHostingView(rootView: BreakOverlayView(model: model))
            hosting.sizingOptions = []
            window.contentView = hosting
            window.setFrame(frame, display: true)
            breakWindows.append(window)
            window.orderFrontRegardless()
        }
        let activeFrame = NSScreen.activeBreakDisplay?.frame
        if let window = breakWindows.first(where: { $0.frame == activeFrame }) ?? breakWindows.first {
            if strict { enterStrictPresentation() }
            window.makeKey()
            NSApp.activate(ignoringOtherApps: true)
        }
        if animateTransitions { fadeInBreakWindows() }
    }

    private func enterStrictPresentation() {
        guard previousPresentationOptions == nil else { return }
        let options = NSApp.presentationOptions
        let policy = NSApp.activationPolicy()
        // Regular apps appear in Force Quit. Accessory apps are omitted.
        guard NSApp.setActivationPolicy(.regular) else { return }
        previousActivationPolicy = policy
        previousPresentationOptions = options
        NSApp.presentationOptions = Self.strictPresentationOptions
    }

    private func synchronizeStrictControls(active: Bool) {
        guard active != strictControlsActive else { return }
        strictControlsActive = active
        if active {
            statusItem?.menu?.cancelTracking()
            if let dashboard, dashboard.isVisible {
                dashboardWasVisible = true
                dashboard.orderOut(nil)
            } else {
                dashboardWasVisible = false
            }
            if NSApp.modalWindow != nil { NSApp.abortModal() }
        }
        refreshGlobalShortcuts()
    }

    private func fadeInBreakWindows() {
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.12 : 0.55
        startSmoothstepFade(
            duration: duration,
            assign: { breakFadeTimer = $0 },
            isCurrent: { [weak self] id in
                self?.breakFadeTimer.map(ObjectIdentifier.init) == id
            },
            step: { [weak self] opacity in
                guard let self else { return }
                for window in self.breakWindows { window.alphaValue = opacity }
            },
            finish: { [weak self] in
                self?.breakFadeTimer = nil
            })
    }

    private func breakDisplays(selected: String) -> [NSScreen] {
        let screens = NSScreen.screens
        if selected == "all" { return screens }
        if let screen = screens.first(where: { $0.preferenceID == selected }) { return [screen] }
        if let activeBreakDisplayID,
            let screen = screens.first(where: { $0.preferenceID == activeBreakDisplayID })
        {
            return [screen]
        }
        guard let screen = NSScreen.activeBreakDisplay else { return [] }
        activeBreakDisplayID = screen.preferenceID
        return [screen]
    }

    private func closeBreakWindows(restoreApplication: Bool, preserveStrictPresentation: Bool = false) {
        let wasActive = NSApp.isActive
        let windows = breakWindows
        breakWindows = []
        breakFadeTimer?.invalidate()
        breakFadeTimer = nil
        screenSignature = ""
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        if !preserveStrictPresentation, let previousPresentationOptions {
            NSApp.presentationOptions = previousPresentationOptions
            if let previousActivationPolicy { NSApp.setActivationPolicy(previousActivationPolicy) }
            self.previousActivationPolicy = nil
            self.previousPresentationOptions = nil
        }
        if restoreApplication {
            let previous = previousApplication
            previousApplication = nil
            let restoredSelf = previous?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            if !preserveStrictPresentation && !strictControlsActive && dashboardWasVisible {
                dashboardWasVisible = false
                if restoredSelf {
                    dashboard?.makeKeyAndOrderFront(nil)
                } else {
                    dashboard?.orderFront(nil)
                }
            }
            if wasActive, let previous, !restoredSelf, !previous.isTerminated {
                if #available(macOS 14.0, *) {
                    NSApp.yieldActivation(to: previous)
                    previous.activate()
                } else {
                    previous.activate(options: [.activateIgnoringOtherApps])
                }
            }
        } else if !preserveStrictPresentation && !strictControlsActive && dashboardWasVisible {
            dashboardWasVisible = false
            dashboard?.orderFront(nil)
        }
        if !preserveStrictPresentation {
            model.evictBreakImageIfIdle()
        }
    }

    func synchronizeReminder() {
        let unobstructed = !model.isQuietForRecording && !model.isPreviewing && model.engine.phase != .resting
        let mayPresent =
            unobstructed
            && (model.isReminderPreview || model.engine.phase != .paused || model.canShowWellnessDuringAdaptivePause)
        if !mayPresent && !(unobstructed && model.expiredReminderPreview) {
            reminderPresented = false
            hideReminderPanel()
            return
        }
        let shouldShow = (model.isShowingHeadsUp || model.reminderText != nil) && mayPresent
        let showsHeadsUp = model.isShowingHeadsUp && !model.isReminderPreview
        let headsUpStatus = shouldShow && showsHeadsUp ? model.timerStatus() : nil
        let announcementTopic: String? =
            shouldShow
            ? (headsUpStatus.map { "headsUp:\($0.title)" } ?? "reminder:\(model.reminderKind.message)")
            : nil
        if shouldShow, let panel = reminderPanel {
            sizeReminderPanel(panel)
            if reminderPresented {
                synchronizeReminderPointerTracking(panel)
                if let announcementTopic, announcementTopic != lastReminderAnnouncementTopic {
                    lastReminderAnnouncementTopic = announcementTopic
                    announce(headsUpStatus?.spokenSummary ?? model.reminderKind.message)
                }
            }
        }
        guard shouldShow != reminderPresented else { return }
        reminderPresented = shouldShow
        reminderFadeTimer?.invalidate()
        reminderFadeTimer = nil
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard shouldShow else {
            lastReminderAnnouncementTopic = nil
            guard let panel = reminderPanel else { return }
            if !animateTransitions || reminderLayoutKind == .headsUp {
                hideReminderPanel()
                return
            }
            let offset: CGFloat = reduceMotion || isShowingBuiltInReminder || reminderLayoutFollowsPointer ? 0 : 10
            let duration = reduceMotion ? 0.12 : isShowingBuiltInReminder ? 0.18 : 0.25
            animateReminderPanel(panel, opacity: 0, offset: offset, duration: duration)
            return
        }
        if reminderPanel == nil {
            let panel = ReminderPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            reminderPanel = panel
        }
        guard let panel = reminderPanel else { return }
        sizeReminderPanel(panel)
        guard let destination = reminderOrigin(for: panel) else {
            reminderPresented = false
            hideReminderPanel()
            return
        }
        let wasVisible = panel.isVisible && panel.alphaValue > 0
        let offset: CGFloat =
            wasVisible || reduceMotion || !animateTransitions || isShowingBuiltInReminder
                || reminderLayoutFollowsPointer ? 0 : 12
        panel.setFrameOrigin(NSPoint(x: destination.x, y: destination.y + offset))
        if !wasVisible { panel.alphaValue = animateTransitions ? 0 : 1 }
        panel.orderFrontRegardless()
        lastReminderAnnouncementTopic = announcementTopic
        announce(headsUpStatus?.spokenSummary ?? model.reminderKind.message)
        synchronizeReminderPointerTracking(panel)
        if animateTransitions {
            let duration = reduceMotion ? 0.12 : isShowingBuiltInReminder ? 0.16 : 0.30
            animateReminderPanel(panel, opacity: 1, offset: -offset, duration: duration)
        }
    }

    private var isShowingBuiltInReminder: Bool {
        reminderLayoutKind == .blink || reminderLayoutKind == .posture
    }

    private func animateReminderPanel(_ panel: NSPanel, opacity: CGFloat, offset: CGFloat, duration: TimeInterval) {
        let startingOpacity = panel.alphaValue
        let startingY = panel.frame.minY
        startSmoothstepFade(
            duration: duration,
            assign: { reminderFadeTimer = $0 },
            isCurrent: { [weak self, weak panel] id in
                panel != nil && self?.reminderFadeTimer.map(ObjectIdentifier.init) == id
            },
            step: { [weak panel] eased in
                guard let panel else { return }
                panel.alphaValue = startingOpacity + (opacity - startingOpacity) * eased
                if offset != 0 {
                    panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: startingY + offset * eased))
                }
            },
            finish: { [weak self] in
                guard let self else { return }
                self.reminderFadeTimer = nil
                if opacity == 0 { self.hideReminderPanel() }
            })
    }

    private func startSmoothstepFade(
        duration: TimeInterval,
        assign: (Timer) -> Void,
        isCurrent: @escaping @Sendable @MainActor (ObjectIdentifier) -> Bool,
        step: @escaping @Sendable @MainActor (CGFloat) -> Void,
        finish: @escaping @Sendable @MainActor () -> Void
    ) {
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { timer in
            let id = ObjectIdentifier(timer)
            let keepRunning = MainActor.assumeIsolated { () -> Bool in
                guard isCurrent(id) else { return false }
                let progress = min((ProcessInfo.processInfo.systemUptime - start) / duration, 1)
                let eased = CGFloat(progress * progress * (3 - 2 * progress))
                step(eased)
                if progress == 1 {
                    finish()
                    return false
                }
                return true
            }
            if !keepRunning { timer.invalidate() }
        }
        assign(timer)
        RunLoop.main.add(timer, forMode: .common)
    }

    private func synchronizeReminderPointerTracking(_ panel: NSPanel) {
        guard reminderLayoutFollowsPointer else {
            stopReminderPointerTracking()
            return
        }
        guard reminderPointerTimer == nil else { return }
        lastTrackedPointer = nil
        lastTrackedReminderSize = nil
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak panel] timer in
            let id = ObjectIdentifier(timer)
            let keepRunning = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.reminderPointerTimer.map(ObjectIdentifier.init) == id else { return false }
                guard let panel, panel.isVisible else {
                    self.reminderPointerTimer = nil
                    self.lastTrackedPointer = nil
                    self.lastTrackedReminderSize = nil
                    return false
                }
                let pointer = self.reminderPointerLocation()
                let size = panel.frame.size
                if pointer == self.lastTrackedPointer && size == self.lastTrackedReminderSize {
                    return true
                }
                self.lastTrackedPointer = pointer
                self.lastTrackedReminderSize = size
                // Position changes stay independent from the opacity transition.
                if let origin = self.reminderOrigin(for: panel, pointer: pointer), panel.frame.origin != origin {
                    panel.setFrameOrigin(origin)
                }
                return true
            }
            if !keepRunning { timer.invalidate() }
        }
        reminderPointerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopReminderPointerTracking() {
        reminderPointerTimer?.invalidate()
        reminderPointerTimer = nil
        lastTrackedPointer = nil
        lastTrackedReminderSize = nil
    }

    private func hideReminderPanel() {
        stopReminderPointerTracking()
        reminderFadeTimer?.invalidate()
        reminderFadeTimer = nil
        lastReminderAnnouncementTopic = nil
        reminderLayoutKind = nil
        reminderLayoutHeadsUpTitle = nil
        if let panel = reminderPanel {
            if panel.isVisible { panel.orderOut(nil) }
            if panel.contentView != nil { panel.contentView = nil }
        }
    }

    private func sizeReminderPanel(_ panel: NSPanel) {
        let showsHeadsUp = model.isShowingHeadsUp && !model.isReminderPreview
        let kind: ReminderKind = showsHeadsUp ? .headsUp : model.reminderKind
        let headsUpTitle = showsHeadsUp ? model.timerStatus().title : nil
        let appearance = model.wellnessAppearance(for: kind)
        let layoutChanged =
            reminderLayoutKind != kind
            || reminderLayoutAppearance != appearance
            || reminderLayoutHeadsUpTitle != headsUpTitle
        let followsPointer = !showsHeadsUp && model.settings.wellnessPresentation.followsPointer
        let placementChanged = reminderLayoutFollowsPointer != followsPointer
        reminderLayoutFollowsPointer = followsPointer
        panel.ignoresMouseEvents = !showsHeadsUp
        if panel.contentView == nil || layoutChanged {
            // Rebuild the hosting view when kind, appearance, or heads-up title changes so
            // layoutSubtreeIfNeeded measures the updated content synchronously.
            panel.contentView = NSHostingView(rootView: WellnessReminderView(model: model))
            reminderLayoutKind = kind
            reminderLayoutHeadsUpTitle = headsUpTitle
            reminderLayoutAppearance = appearance
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let size = panel.contentView?.fittingSize, size.width > 0, size.height > 0 else { return }
        let sizeChanged = panel.frame.size != size
        if sizeChanged { panel.setContentSize(size) }
        if layoutChanged || sizeChanged { panel.invalidateShadow() }
        if layoutChanged || sizeChanged || placementChanged { repositionReminderPanel(panel) }
    }

    private func repositionReminderPanel(_ panel: NSPanel) {
        if reminderPresented, reminderFadeTimer != nil {
            reminderFadeTimer?.invalidate()
            reminderFadeTimer = nil
            panel.alphaValue = 1
        }
        if let origin = reminderOrigin(for: panel) { panel.setFrameOrigin(origin) }
    }

    private func reminderOrigin(for panel: NSPanel, pointer: NSPoint? = nil) -> NSPoint? {
        if reminderLayoutFollowsPointer {
            let pointer = pointer ?? reminderPointerLocation()
            return NSScreen.display(containing: pointer).map {
                Self.pointerReminderOrigin(at: pointer, size: panel.frame.size, in: $0.visibleFrame)
            }
        }
        guard
            let screen = NSApp.keyWindow?.screen
                ?? NSScreen.display(containing: reminderPointerLocation())
                ?? NSScreen.main
                ?? NSScreen.screens.first
        else { return nil }
        let visible = screen.visibleFrame.insetBy(dx: Self.windowSpacing.width, dy: Self.windowSpacing.height)
        let topY = visible.maxY - panel.frame.height
        if model.isShowingHeadsUp && !model.isReminderPreview {
            return NSPoint(x: visible.midX - panel.frame.width / 2, y: topY)
        }
        let position = model.wellnessAppearance(for: model.reminderKind).position
        switch position {
        case .center:
            return NSPoint(
                x: screen.frame.midX - panel.frame.width / 2,
                y: screen.frame.midY - panel.frame.height / 2)
        case .topLeft:
            return NSPoint(x: visible.minX, y: topY)
        case .topCenter:
            return NSPoint(x: visible.midX - panel.frame.width / 2, y: topY)
        case .topRight:
            return NSPoint(x: visible.maxX - panel.frame.width, y: topY)
        }
    }

    private static func pointerReminderOrigin(at pointer: NSPoint, size: NSSize, in visible: NSRect) -> NSPoint {
        let right = pointer.x + windowSpacing.width
        let below = pointer.y - windowSpacing.height - size.height
        let x = right + size.width <= visible.maxX ? right : pointer.x - windowSpacing.width - size.width
        let y = below >= visible.minY ? below : pointer.y + windowSpacing.height
        return NSPoint(
            x: max(visible.minX, min(x, visible.maxX - size.width)),
            y: max(visible.minY, min(y, visible.maxY - size.height)))
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.setAccessibilityLabel("Wink")
            button.imagePosition = .imageOnly
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            let trackingArea = NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self, userInfo: nil)
            button.addTrackingArea(trackingArea)
            statusTrackingArea = trackingArea
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusItem(model.timerStatus())
    }

    private func invalidateStatusItemWidthCache() {
        statusWidthCache.removeAll()
        statusWidthKey = nil
        updateStatusItem(model.timerStatus())
    }

    func updateStatusItem(_ status: TimerStatus, fastTick: Bool = false) {
        guard let item = statusItem, let button = item.button else { return }
        if statusSymbol != status.symbol {
            let image: NSImage?
            if let cached = statusSymbolImages[status.symbol] {
                image = cached
            } else {
                let loaded = NSImage(systemSymbolName: status.symbol, accessibilityDescription: nil)
                loaded?.isTemplate = true
                if let loaded { statusSymbolImages[status.symbol] = loaded }
                image = loaded
            }
            button.image = image
            statusSymbol = status.symbol
        }
        let title = status.seconds.map(timeString) ?? ""
        let position: NSControl.ImagePosition = title.isEmpty ? .imageOnly : .imageLeading
        if button.imagePosition != position { button.imagePosition = position }
        if button.title != title { button.title = title }
        let widthKey = StatusWidthKey(digits: title.count, symbol: status.symbol)
        if statusWidthKey != widthKey {
            let length: CGFloat
            if title.isEmpty {
                length = NSStatusItem.squareLength
            } else if let cached = statusWidthCache[widthKey] {
                length = cached
            } else {
                let thickness = NSStatusBar.system.thickness
                let measured = max(
                    button.fittingSize.width,
                    button.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: thickness)).width)
                length = max(thickness, ceil(measured) + 4)
                statusWidthCache[widthKey] = length
            }
            if item.length != length { item.length = length }
            statusWidthKey = widthKey
        }
        if !fastTick {
            let toolTip = "Wink — \(status.summary)"
            if button.toolTip != toolTip {
                button.toolTip = toolTip
                let spoken = status.spokenSummary
                button.setAccessibilityValue(spoken)
                lastStatusAccessibilityValue = spoken
            }
        } else if NSWorkspace.shared.isVoiceOverEnabled {
            let spoken = status.spokenSummary
            if lastStatusAccessibilityValue != spoken {
                button.setAccessibilityValue(spoken)
                lastStatusAccessibilityValue = spoken
            }
        }
        if statusMenuIsOpen, let menu = item.menu {
            if openMenuStatusTitle != status.title {
                menuNeedsUpdate(menu)
            } else if let summary = menu.items.first, summary.title != status.summary {
                summary.title = status.summary
                summary.setAccessibilityLabel(status.spokenSummary)
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        statusMenuIsOpen = true
        model.refreshForUI()
    }

    func menuDidClose(_ menu: NSMenu) {
        statusMenuIsOpen = false
        openMenuStatusTitle = nil
        reconcileStatusItemHover()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let status = model.timerStatus()
        openMenuStatusTitle = status.title
        let summary = NSMenuItem(title: status.summary, action: nil, keyEquivalent: "")
        summary.setAccessibilityLabel(status.spokenSummary)
        summary.isEnabled = false
        menu.addItem(summary)
        guard !model.engine.isStrictBreak else { return }
        menu.addItem(.separator())
        if model.isPreviewing {
            addItem("Close Preview", action: #selector(skip), to: menu)
        } else if model.engine.isHoldingCompletedBreak {
            addItem("End Break", action: #selector(endHeldBreak), to: menu)
        } else if model.engine.hasActiveBreak {
            addItem("Skip This Break", action: #selector(skip), to: menu)
        } else if model.isStopped {
            addItem("Start Reminders", action: #selector(startReminders), to: menu)
            if model.canStartCustomBreak {
                addItem("Take an Eye Break", action: #selector(takeBreak), to: menu)
            }
        } else {
            if model.canStartCustomBreak {
                addItem(
                    "Take an Eye Break", action: #selector(takeBreak), key: localShortcutKey(for: .takeBreak),
                    modifiers: [.command, .shift], to: menu)
            }
            addStatusMenuBreakOptions(to: menu)
        }
        if !model.isStopped && !model.isPreviewing && !model.engine.isHoldingCompletedBreak {
            let key = localShortcutKey(for: .pauseResume)
            if model.isManuallyPaused {
                addItem("Resume", action: #selector(resume), key: key, modifiers: [.command, .shift], to: menu)
            } else {
                let pause = NSMenuItem(title: "Pause", action: nil, keyEquivalent: "")
                let choices = NSMenu()
                for option in PauseOption.allCases {
                    if option == .untilResumed { choices.addItem(.separator()) }
                    addItem(
                        option.title, action: #selector(pauseFor(_:)), key: option == .untilResumed ? key : "",
                        modifiers: [.command, .shift], to: choices
                    ).tag = option.rawValue
                }
                pause.submenu = choices
                menu.addItem(pause)
            }
        }
        menu.addItem(.separator())
        addItem("Settings…", action: #selector(openSettings), key: ",", to: menu)
        addItem("Quit Wink", action: #selector(quit), key: "q", to: menu)
    }

    private func addStatusMenuBreakOptions(to menu: NSMenu) {
        let choices = NSMenu()
        if model.canStartCustomBreak {
            if let title = model.plannedBreakActionTitle {
                addItem(title, action: #selector(takePlannedBreak), to: choices)
            }
            addItem("Take a Long Break", action: #selector(takeLongBreak), to: choices)
            addItem("Take a Custom Break…", action: #selector(takeCustomBreak), to: choices)
        }
        if model.canSkipUpcomingBreak {
            addItem("Skip Next Break", action: #selector(skipUpcoming), to: choices)
        }
        if model.canSnooze {
            addItem("Snooze 5 Minutes", action: #selector(snoozeFiveMinutes), to: choices)
        }
        guard !choices.items.isEmpty else { return }
        let options = NSMenuItem(title: "Break Options", action: nil, keyEquivalent: "")
        options.submenu = choices
        menu.addItem(options)
    }

    private func installMainMenu() {
        let main = NSMenu()
        if model.engine.isStrictBreak {
            NSApp.mainMenu = main
            return
        }
        let application = NSMenuItem()
        let appMenu = NSMenu(title: "Wink")
        addItem("About Wink", action: #selector(openAbout), to: appMenu)
        addItem("Settings…", action: #selector(openSettings), key: ",", to: appMenu)
        appMenu.addItem(.separator())
        addItem(
            "Take an Eye Break", action: #selector(takeBreak), key: localShortcutKey(for: .takeBreak),
            modifiers: [.command, .shift], to: appMenu)
        addItem(
            "Pause or Resume", action: #selector(togglePause), key: localShortcutKey(for: .pauseResume),
            modifiers: [.command, .shift], to: appMenu)
        appMenu.addItem(.separator())
        addItem("Quit Wink", action: #selector(quit), key: "q", to: appMenu)
        application.submenu = appMenu
        main.addItem(application)
        let edit = NSMenuItem()
        edit.submenu = NSMenu(title: "Edit")
        for (title, selector, key, modifiers) in [
            ("Undo", Selector(("undo:")), "z", NSEvent.ModifierFlags.command),
            ("Redo", Selector(("redo:")), isRecordingShortcut ? "" : "z", NSEvent.ModifierFlags([.command, .shift])),
            ("Cut", #selector(NSText.cut(_:)), "x", NSEvent.ModifierFlags.command),
            ("Copy", #selector(NSText.copy(_:)), "c", NSEvent.ModifierFlags.command),
            ("Paste", #selector(NSText.paste(_:)), "v", NSEvent.ModifierFlags.command),
            ("Select All", #selector(NSText.selectAll(_:)), "a", NSEvent.ModifierFlags.command),
        ] {
            let item = edit.submenu?.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item?.keyEquivalentModifierMask = modifiers
        }
        main.addItem(edit)
        let window = NSMenuItem()
        window.submenu = NSMenu(title: "Window")
        window.submenu?.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.submenu?.addItem(
            withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(window)
        NSApp.mainMenu = main
    }

    @discardableResult
    private func addItem(
        _ title: String, action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.command],
        to menu: NSMenu
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        menu.addItem(item)
        return item
    }

    func refreshGlobalShortcuts() {
        let usesShortcuts = !isRecordingShortcut && !smokeTesting && !model.engine.isStrictBreak
        let choices = usesShortcuts ? model.settings.globalShortcuts : [:]
        model.unavailableShortcuts = globalShortcuts.register(choices)
        installMainMenu()
    }

    func setShortcutRecording(_ recording: Bool) {
        guard recording != isRecordingShortcut else { return }
        isRecordingShortcut = recording
        refreshGlobalShortcuts()
    }

    func localShortcutKey(for action: ShortcutAction) -> String {
        guard !isRecordingShortcut else { return "" }
        let key = action == .takeBreak ? "b" : "p"
        let code = UInt32(action == .takeBreak ? kVK_ANSI_B : kVK_ANSI_P)
        let fallback = ShortcutBinding(
            keyCode: code, modifiers: ShortcutBinding.command | ShortcutBinding.shift,
            keyName: key.uppercased())
        let bindings = model.settings.globalShortcuts
        if bindings[action.rawValue] != nil && !model.unavailableShortcuts.contains(action) { return "" }
        if ShortcutAction.allCases.contains(where: {
            !model.unavailableShortcuts.contains($0) && bindings[$0.rawValue]?.matches(fallback) == true
        }) {
            return ""
        }
        return key
    }

    private func performShortcut(_ action: ShortcutAction) {
        guard !model.engine.isStrictBreak else { return }
        switch action {
        case .takeBreak: takeBreak()
        case .takeLongBreak: takeLongBreak()
        case .customBreak: takeCustomBreak()
        case .pauseResume: togglePause()
        case .snooze: model.snooze(minutes: 5)
        case .skipUpcoming: skipUpcoming()
        case .restartCycle: restartCycle()
        case .showActivity: openActivity()
        }
    }

    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.model.activeApplicationChanged() }
            })
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.model.activeApplicationChanged() }
            })
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidateStatusItemWidthCache() }
            })
        for (name, asleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if asleep { self.isStatusItemHovered = false }
                        self.model.setSleeping(asleep)
                    }
                })
        }
        for (name, asleep) in [
            (NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false),
        ] {
            workspaceObservers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if asleep { self.isStatusItemHovered = false }
                        self.model.setDisplaySleeping(asleep)
                    }
                })
        }
        localObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.model.refreshDisplayMirroring()
                    self.synchronizeBreakWindows()
                    self.invalidateStatusItemWidthCache()
                    if let panel = self.reminderPanel, self.reminderPresented {
                        self.repositionReminderPanel(panel)
                    }
                }
            })
        for name in [
            Notification.Name.NSCalendarDayChanged,
            .NSSystemTimeZoneDidChange,
            .NSSystemClockDidChange,
            NSLocale.currentLocaleDidChangeNotification,
        ] {
            localObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.model.handleClockOrCalendarChange() }
                })
        }
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributedObservers.append(
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name(name), object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if locked { self.isStatusItemHovered = false }
                        self.model.setLocked(locked)
                    }
                })
        }
    }

    @objc private func openSettings() { showDashboard(page: "general") }
    @objc private func openAbout() { showDashboard(page: "about") }
    @objc private func openActivity() { showDashboard(page: "insights") }
    @objc private func takeBreak() { model.startBreak() }
    @objc private func takePlannedBreak() {
        if model.plannedBreakActionTitle != nil { model.startNextBreak() }
    }
    @objc private func takeLongBreak() { model.startBreak(kind: .long) }
    @objc private func takeCustomBreak() { model.showCustomBreakDialog() }
    @objc private func skip() {
        if model.isPreviewing || model.engine.hasActiveBreak { model.skipBreak() }
    }
    @objc private func skipUpcoming() { model.skipUpcomingBreak() }
    @objc private func endHeldBreak() { model.endHeldBreak() }
    @objc private func restartCycle() { model.restartCycle() }
    @objc private func togglePause() { model.togglePause() }
    @objc private func resume() { model.resume() }
    @objc private func startReminders() { model.setRemindersEnabled(true) }
    @objc private func pauseFor(_ sender: NSMenuItem) {
        if let option = PauseOption(rawValue: sender.tag) { model.pause(for: option) }
    }
    @objc private func snoozeFiveMinutes() { model.snooze(minutes: 5) }
    @objc private func quit() {
        guard !model.engine.isStrictBreak else { return }
        endDashboardEditing()
        NSApp.terminate(nil)
    }

    private func strictPresentationSmokeCheck(check: @escaping (Bool, String) -> Void, done: @escaping () -> Void) {
        let original = NSApp.presentationOptions
        let originalPolicy = NSApp.activationPolicy()
        NSApp.presentationOptions = [.autoHideDock]
        let previous = NSApp.presentationOptions
        let originalSettings = model.settings
        var settings = originalSettings
        settings.breakDurationSeconds = 5
        settings.breakPresentation.strictLockoutEnabled = true
        settings.breakPresentation.display = "active"
        model.settings = settings
        model.startBreak()

        let frames = NSScreen.screens.map(\.frame)
        check(
            model.engine.isStrictBreak && !frames.isEmpty && breakWindows.map(\.frame) == frames,
            "strict breaks cover every display")
        check(
            NSApp.presentationOptions == Self.strictPresentationOptions
                && NSApp.activationPolicy() == .regular
                && !NSApp.presentationOptions.contains(.disableForceQuit),
            "strict native presentation preserves Force Quit")
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        openSettings()
        check(
            dashboard?.isVisible == false && menu.items.count == 1 && menu.items.first?.action == nil
                && NSApp.mainMenu?.items.isEmpty == true,
            "strict breaks hide settings and timer controls")
        model.setLocked(true)
        check(
            breakWindows.isEmpty && NSApp.presentationOptions == previous && NSApp.activationPolicy() == originalPolicy,
            "system lock restores the exact prior presentation")
        model.setLocked(false)
        check(
            model.engine.isStrictBreak && NSApp.presentationOptions == Self.strictPresentationOptions
                && NSApp.activationPolicy() == .regular,
            "unlock restores the active strict presentation")
        model.setSleeping(true)
        check(
            breakWindows.isEmpty && NSApp.presentationOptions == previous && NSApp.activationPolicy() == originalPolicy,
            "sleep restores prior options and activation policy")
        model.setSleeping(false)
        closeBreakWindows(restoreApplication: false)
        check(
            breakWindows.isEmpty && NSApp.presentationOptions == previous && NSApp.activationPolicy() == originalPolicy,
            "termination teardown releases strict presentation")
        synchronizeBreakWindows()

        let end = DispatchTime.now() + .seconds(8)
        @MainActor func checkStrictCompletion() {
            if model.engine.isStrictBreak && DispatchTime.now() < end {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { checkStrictCompletion() }
                return
            }
            check(
                !model.engine.isStrictBreak && breakWindows.isEmpty && NSApp.presentationOptions == previous
                    && NSApp.activationPolicy() == originalPolicy,
                "strict deadline closes the overlays and restores the exact prior presentation")
            NSApp.setActivationPolicy(originalPolicy)
            NSApp.presentationOptions = original
            model.settings = originalSettings
            done()
        }
        checkStrictCompletion()
    }

    private func imageBlurSmokeCheck() -> Bool {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "Wink-image-blur-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return false }
        let black = NSColor(calibratedRed: 0, green: 0, blue: 0, alpha: 1)
        let white = NSColor(calibratedRed: 1, green: 1, blue: 1, alpha: 1)
        for x in 0..<32 {
            for y in 0..<32 { bitmap.setColor(x < 16 ? black : white, atX: x, y: y) }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let source = directory.appendingPathComponent("Split.png")
            try data.write(to: source)
            let model = AppModel(persists: false, breakImageDirectory: directory.appendingPathComponent("Imported"))
            model.settings.breakTheme = "blurImage"
            try model.importBreakImage(from: source)
            func contrast() -> CGFloat? {
                let renderer = ImageRenderer(content: BreakBackgroundView(model: model).frame(width: 120, height: 80))
                renderer.scale = 1
                guard let image = renderer.cgImage else { return nil }
                let pixels = NSBitmapImageRep(cgImage: image)
                guard let left = pixels.colorAt(x: 50, y: 40), let right = pixels.colorAt(x: 70, y: 40) else {
                    return nil
                }
                return abs(right.redComponent - left.redComponent)
            }
            model.settings.breakImageBlurRadius = 0
            guard let sharp = contrast(), sharp > 0.3 else { return false }
            model.settings.breakImageBlurRadius = 40
            guard let blurred = contrast(), blurred < sharp * 0.6 else { return false }
            model.settings.breakImageBlurRadius = 0
            guard let unblurred = contrast() else { return false }
            return abs(unblurred - sharp) < 0.01
        } catch {
            return false
        }
    }

    static func backgroundSmokeTestFailures() -> [String] {
        var failures: [String] = []
        func check(_ value: Bool, _ label: String) { if !value { failures.append(label) } }

        // Saved frame parsing
        check(
            parseSavedWindowFrame("1569 -233 740 780 0 0 1440 900 ")
                == NSRect(x: 1569, y: -233, width: 740, height: 780)
                && parseSavedWindowFrame("100 200 800 600") == NSRect(x: 100, y: 200, width: 800, height: 600)
                && parseSavedWindowFrame(nil) == nil
                && parseSavedWindowFrame("bad data") == nil
                && parseSavedWindowFrame("10 20 0 500") == nil
                && parseSavedWindowFrame("nan 20 740 500") == nil,
            "saved dashboard frame descriptor parsing validates coordinates and bounds")

        // Multi-display frame resolution and single-display break suppression
        let mainFull = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mainVisible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let externalFull = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
        let externalVisible = NSRect(x: 1440, y: 0, width: 1920, height: 1055)
        let visibleFrames = [mainVisible, externalVisible]
        let spacing = NSSize(width: 8, height: 8)

        // 1. Fresh dashboard (dashboard == nil, no saved frame) opens centered on main;
        //    single-display break on external display does not suppress it, break on main does.
        let freshFrame = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: nil, visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            abs(freshFrame.midX - mainVisible.midX) < 1 && abs(freshFrame.midY - mainVisible.midY) < 1
                && freshFrame.width == dashboardDefaultWidth && freshFrame.height == dashboardDefaultHeight,
            "fresh dashboard resolves centered on main display")
        check(
            !shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                resolvedDashboardFrame: freshFrame),
            "single-display break on external display allows opening fresh settings on main display")
        check(
            shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                resolvedDashboardFrame: freshFrame),
            "single-display break on main display suppresses opening fresh settings on main display")

        // 2. Saved frame on external display when dashboard == nil
        let savedOnExternal = "1800 120 780 700 1440 0 1920 1080 "
        let externalResolved = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: savedOnExternal, visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            externalResolved == NSRect(x: 1800, y: 120, width: 780, height: 700),
            "saved dashboard frame on connected external display is preserved")
        check(
            !shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                resolvedDashboardFrame: externalResolved),
            "single-display break on main display allows opening saved settings on external display")
        check(
            shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                resolvedDashboardFrame: externalResolved),
            "single-display break on external display suppresses opening saved settings on external display")

        // 3. Saved frame on a disconnected 3rd display re-centers onto main display
        let savedDisconnected = "4200 150 820 700 3840 0 1920 1080 "
        let recenteredSaved = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: savedDisconnected, visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            abs(recenteredSaved.midX - mainVisible.midX) < 1 && abs(recenteredSaved.midY - mainVisible.midY) < 1
                && recenteredSaved.size == NSSize(width: 820, height: 700),
            "saved dashboard frame on disconnected display re-centers on main display")
        check(
            !shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                resolvedDashboardFrame: recenteredSaved)
                && shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                    resolvedDashboardFrame: recenteredSaved),
            "re-centered saved dashboard frame is checked against active break display")

        // 4. Existing closed/miniaturized dashboard moved off-screen after display disconnect re-centers on main
        let offscreenExisting = NSRect(x: 4000, y: 100, width: 740, height: 720)
        let recenteredExisting = resolvedDashboardFrame(
            existingFrame: offscreenExisting, savedFrameDescriptor: nil, visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            abs(recenteredExisting.midX - mainVisible.midX) < 1
                && !shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                    resolvedDashboardFrame: recenteredExisting)
                && shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                    resolvedDashboardFrame: recenteredExisting),
            "off-screen existing dashboard re-centers onto main display before break suppression check")

        // 5. Existing on-screen dashboard on external display is allowed while break covers main
        let existingOnExternal = NSRect(x: 1600, y: 80, width: 740, height: 760)
        let keptExternal = resolvedDashboardFrame(
            existingFrame: existingOnExternal, savedFrameDescriptor: nil, visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            keptExternal == existingOnExternal
                && !shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                    resolvedDashboardFrame: keptExternal),
            "existing dashboard on external display opens while single-display break covers main")

        // 6. Straddling, undersized minSize expansion, edge-touching, full-display, and strict lockout
        let straddling = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: "1300 100 740 700", visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                resolvedDashboardFrame: straddling)
                && shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                    resolvedDashboardFrame: straddling),
            "dashboard straddling two displays is suppressed by a break on either display")

        let expandedUndersized = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: "750 100 600 400", visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            expandedUndersized.width == dashboardDefaultWidth && expandedUndersized.height == dashboardMinHeight
                && shouldSuppressDashboard(
                    isStrictBreak: false, breakWindowFrames: [externalFull], screenCount: 2,
                    resolvedDashboardFrame: expandedUndersized),
            "undersized saved frame enforces minimum dimensions before break intersection check")

        let edgeTouchingExternal = resolvedDashboardFrame(
            existingFrame: nil, savedFrameDescriptor: "1440 100 740 700", visibleFrames: visibleFrames,
            preferredVisibleFrame: mainVisible, spacing: spacing)
        check(
            !shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [mainFull], screenCount: 2,
                resolvedDashboardFrame: edgeTouchingExternal),
            "dashboard touching the shared display edge on external screen is not blocked by main break")

        check(
            shouldSuppressDashboard(
                isStrictBreak: false, breakWindowFrames: [mainFull, externalFull], screenCount: 2,
                resolvedDashboardFrame: externalResolved)
                && shouldSuppressDashboard(
                    isStrictBreak: true, breakWindowFrames: [], screenCount: 2,
                    resolvedDashboardFrame: externalResolved),
            "all-display breaks and strict lockout always suppress settings")

        // Display edge lookup, pointer reminder flipping, and Activity date normalization
        let sideBySide = [
            NSRect(x: 0, y: 0, width: 1920, height: 1080),
            NSRect(x: 1920, y: 0, width: 1920, height: 1080),
        ]
        check(
            NSScreen.displayIndex(containing: NSPoint(x: 2500, y: 1080), in: sideBySide) == 1
                && NSScreen.displayIndex(containing: NSPoint(x: 3840, y: 500), in: sideBySide) == 1
                && NSScreen.displayIndex(containing: NSPoint(x: 1920, y: 500), in: sideBySide) == 1,
            "display lookup includes outer top and right screen edges")

        let sampleDisplay = NSRect(x: -1200, y: -800, width: 1000, height: 700)
        let sampleCard = NSSize(width: 234, height: 76)
        let gap = Self.windowSpacing
        check(
            Self.pointerReminderOrigin(at: NSPoint(x: -600, y: -400), size: sampleCard, in: sampleDisplay)
                == NSPoint(x: -600 + gap.width, y: -400 - sampleCard.height - gap.height)
                && Self.pointerReminderOrigin(at: NSPoint(x: -205, y: -795), size: sampleCard, in: sampleDisplay)
                    == NSPoint(x: -205 - sampleCard.width - gap.width, y: -795 + gap.height),
            "pointer cards stay beside the pointer and flip near screen edges on offset displays")

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today) {
            let shiftedYesterday = yesterday.addingTimeInterval(17 * 3600)
            let shiftedToday = today.addingTimeInterval(3600)
            check(
                InsightsView.resolvedSelectedDate(shiftedYesterday, today: today, calendar: calendar) == yesterday
                    && InsightsView.resolvedSelectedDate(shiftedToday, today: today, calendar: calendar) == today,
                "Activity normalizes shifted selected dates to local start of day")
        }

        return failures
    }

    private func runSmokeTest() {
        var failures = AppModel.smokeTestFailures() + Self.backgroundSmokeTestFailures()
        func check(_ value: Bool, _ label: String) { if !value { failures.append(label) } }
        check(dashboard?.isVisible == true, "dashboard visible")
        check(model.selectedPage == "general", "dashboard defaults to General")
        if let window = dashboard, let visible = window.screen?.visibleFrame {
            check(
                abs(window.frame.midX - visible.midX) < 1 && abs(window.frame.midY - visible.midY) < 1,
                "first settings window opens centered after layout")
        } else {
            failures.append("settings window screen available")
        }
        if let window = dashboard {
            check(
                (window.firstResponder as? NSTextView)?.isFieldEditor != true,
                "opening settings leaves the break message fields unfocused")
            let initialFrame = window.frame
            window.setFrameOrigin(NSPoint(x: initialFrame.minX + 8, y: initialFrame.minY + 8))
            let movedFrame = window.frame
            let contentReleased = { [weak content = window.contentViewController] in content == nil }
            window.close()
            check(
                window.contentView == nil && window.contentViewController == nil, "closed settings detaches its views")
            // AppKit can retain removed views until the current event finishes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                check(contentReleased(), "closed settings releases its controllers")
            }
            openSettings()
            check(
                dashboard === window && window.isVisible && window.frame == movedFrame,
                "reopening settings preserves the user's window position")
            window.setFrame(initialFrame, display: false)
        }
        check(
            dashboard?.titlebarAppearsTransparent == true && dashboard?.titleVisibility == .hidden
                && dashboard?.toolbar == nil,
            "settings uses only the native title bar above its content")
        check(dashboard?.frame.width == 740, "settings opens 740 points wide")
        let sidebar = (dashboard?.contentViewController as? NSSplitViewController)?.splitViewItems.first
        check(
            sidebar?.behavior == .sidebar && sidebar?.allowsFullHeightLayout == true,
            "AppKit owns the full-height native sidebar")
        dashboard?.contentView?.layoutSubtreeIfNeeded()
        check(
            [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].allSatisfy { type in
                guard let button = dashboard?.standardWindowButton(type), let view = sidebar?.viewController.view else {
                    return false
                }
                return view.bounds.contains(
                    view.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button))
            }, "native window controls remain inside the sidebar")
        check(sidebar?.viewController.view.frame.width == 200, "compact sidebar is 200 points wide")
        check(model.selectedPage == "general", "dashboard defaults to General")
        for page in ["breaks", "pauses", "insights"] {
            showDashboard(page: page)
            check(model.selectedPage == page && dashboard?.isVisible == true, "settings opens the \(page) page")
        }
        openSettings()
        check(
            model.selectedPage == "general"
                && DashboardView.pages.map(\.id) == [
                    "general", "breaks", "wellness", "pauses", "shortcuts", "insights", "about",
                ],
            "settings opens General, followed by Breaks and Wellness Reminders in the sidebar")
        let statusSnapshot = model.timerStatus()
        let statusMenu = NSMenu()
        menuNeedsUpdate(statusMenu)
        check(
            statusMenu.items.filter { $0.action == #selector(openSettings) }.count == 1
                && !statusMenu.items.contains { $0.title == "Open Wink" }
                && NSApp.mainMenu?.items.compactMap(\.submenu).allSatisfy { menu in
                    !menu.items.contains { $0.title == "Open Wink" }
                } == true, "menus keep Settings without redundant Open Wink commands")
        let pauseItems = statusMenu.items.first { $0.title == "Pause" }?.submenu?.items ?? []
        check(
            pauseItems.filter { $0.action == #selector(pauseFor(_:)) }.map(\.tag)
                == PauseOption.allCases.map(\.rawValue),
            "Pause matches the timed and indefinite choices in General")
        let breakOptions = statusMenu.items.first { $0.title == "Break Options" }?.submenu
        check(
            statusMenu.items.first?.title == statusSnapshot.summary
                && statusSnapshot.title == "Eye break"
                && statusMenu.items.contains { $0.action == #selector(takeBreak) && $0.title == "Take an Eye Break" }
                && breakOptions?.items.contains { $0.action == #selector(takeCustomBreak) && $0.isEnabled } == true
                && !statusMenu.items.contains {
                    $0.action == #selector(openActivity) || $0.action == #selector(restartCycle)
                },
            "status menu shows the countdown and groups less common break actions")
        _ = applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        if let button = statusItem?.button {
            @MainActor final class KVOCounter { var count = 0 }
            let initialStatus = model.timerStatus()
            updateStatusItem(initialStatus)
            let title = button.title
            check(
                statusItem?.isVisible == true && dashboard?.isVisible == true
                    && initialStatus.seconds.map(timeString) == title && !title.isEmpty,
                "the menu bar shows the running countdown after reopening Settings")
            let toolTip = button.toolTip
            let titleUpdates = KVOCounter()
            let toolTipUpdates = KVOCounter()
            let titleObservation = button.observe(\.title) { _, _ in
                MainActor.assumeIsolated { titleUpdates.count += 1 }
            }
            let toolTipObservation = button.observe(\.toolTip) { _, _ in
                MainActor.assumeIsolated { toolTipUpdates.count += 1 }
            }
            defer {
                titleObservation.invalidate()
                toolTipObservation.invalidate()
            }
            updateStatusItem(initialStatus)
            check(titleUpdates.count == 0 && toolTipUpdates.count == 0, "unchanged status text avoids native updates")
            button.title = ""
            button.toolTip = nil
            titleUpdates.count = 0
            toolTipUpdates.count = 0
            updateStatusItem(initialStatus)
            check(
                titleUpdates.count == 1 && toolTipUpdates.count == 1 && button.title == title
                    && button.toolTip == toolTip,
                "changed status text still updates")
        } else {
            failures.append("status button available")
        }
        check(AppModel.resetSettingsSmokeCheck(), "reset restores all preferences and preserves break history")
        check(GlobalShortcuts.smokeCheck(), "global hot keys report conflicts and ignore repeated presses")
        check(
            BrowserBridge.smokeCheck(),
            "browser bridge registers locally, expires break rules and clears domain reports")
        let lacksScriptingDefinition = Bundle.main.object(forInfoDictionaryKey: "OSAScriptingDefinition") == nil
        check(
            lacksScriptingDefinition || WinkScriptCommand.smokeCheck(),
            "AppleScript dictionary routes timed pause and resume to the app model")
        check(
            AppModel.breakImageSmokeCheck { pictureModel in
                let renderer = ImageRenderer(
                    content: BreakBackgroundView(model: pictureModel).frame(width: 120, height: 80))
                guard let image = renderer.cgImage,
                    let context = CGContext(
                        data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 480,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                    let data = context.data
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 120, height: 80))
                let pixels = data.bindMemory(to: UInt8.self, capacity: 120 * 80 * 4)
                let center = (40 * 120 + 60) * 4
                return Int(pixels[center]) > 25 && Int(pixels[center]) > Int(pixels[center + 1]) + 25
                    && Int(pixels[center]) > Int(pixels[center + 2]) + 25
            }, "picture import persists, renders its pixels, rejects invalid images, and resets safely")
        check(imageBlurSmokeCheck(), "image blur reduces pixel contrast and returns to sharp at zero")
        check(
            BreakSoundPlayer.smokeCheck(),
            "custom audio import is stage-specific and keeps a working file after an invalid replacement")
        check(ActivityMonitor.smokeCheck(), "activity metadata matching, disabled state, and unchanged permissions")
        let initialDisplay = NSScreen.main ?? NSScreen.screens.first
        var testPointer = initialDisplay.map { NSPoint(x: $0.visibleFrame.midX, y: $0.visibleFrame.midY) } ?? .zero
        reminderPointerLocation = { testPointer }
        func wellnessCardFollowsPointer() -> Bool {
            guard let panel = reminderPanel, let display = NSScreen.display(containing: testPointer),
                let origin = reminderOrigin(for: panel)
            else { return false }
            return panel.isVisible && !panel.canBecomeKey && !panel.canBecomeMain && panel.ignoresMouseEvents
                && (160...310).contains(panel.frame.width) && (48...115).contains(panel.frame.height)
                && reminderPointerTimer != nil && !panel.frame.contains(testPointer)
                && display.visibleFrame.insetBy(dx: -1, dy: -1).contains(panel.frame)
                && abs(panel.frame.minX - origin.x) < 1 && abs(panel.frame.minY - origin.y) < 1
        }
        let sampleDisplay = NSRect(x: -1200, y: -800, width: 1000, height: 700)
        let sampleCard = NSSize(width: 234, height: 76)
        let gap = Self.windowSpacing
        let sideBySide = [
            NSRect(x: 0, y: 0, width: 1920, height: 1080),
            NSRect(x: 1920, y: 0, width: 1920, height: 1080),
        ]
        check(
            NSScreen.displayIndex(containing: NSPoint(x: 2500, y: 1080), in: sideBySide) == 1
                && NSScreen.displayIndex(containing: NSPoint(x: 3840, y: 500), in: sideBySide) == 1
                && NSScreen.displayIndex(containing: NSPoint(x: 1920, y: 500), in: sideBySide) == 1,
            "display lookup includes outer top and right screen edges")
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today) {
            let shiftedYesterday = yesterday.addingTimeInterval(17 * 3600)
            let shiftedToday = today.addingTimeInterval(3600)
            check(
                InsightsView.resolvedSelectedDate(shiftedYesterday, today: today, calendar: calendar) == yesterday
                    && InsightsView.resolvedSelectedDate(shiftedToday, today: today, calendar: calendar) == today,
                "Activity normalizes shifted selected dates to local start of day")
        }
        check(
            Self.pointerReminderOrigin(at: NSPoint(x: -600, y: -400), size: sampleCard, in: sampleDisplay)
                == NSPoint(x: -600 + gap.width, y: -400 - sampleCard.height - gap.height)
                && Self.pointerReminderOrigin(at: NSPoint(x: -205, y: -795), size: sampleCard, in: sampleDisplay)
                    == NSPoint(x: -205 - sampleCard.width - gap.width, y: -795 + gap.height),
            "pointer cards stay beside the pointer and flip near screen edges on offset displays")
        check(
            model.countdownSmokeCheck { [self] in
                if model.isReminderPreview { return wellnessCardFollowsPointer() && breakWindows.isEmpty }
                if model.isShowingHeadsUp {
                    guard let panel = reminderPanel, let screen = NSScreen.main ?? NSScreen.screens.first else {
                        return false
                    }
                    return panel.isVisible && !panel.canBecomeKey && !panel.ignoresMouseEvents && breakWindows.isEmpty
                        && reminderPointerTimer == nil
                        && abs(panel.frame.midX - screen.visibleFrame.midX) < 1
                        && abs(panel.frame.maxY - (screen.visibleFrame.maxY - gap.height)) < 1
                }
                if model.isPreviewing || model.engine.phase == .resting {
                    return reminderPanel?.isVisible != true && breakWindows.count == NSScreen.screens.count
                }
                return reminderPanel?.isVisible != true && breakWindows.isEmpty
            }, "five-second warning and three-second idle wait preserve focus and survive pause/preview")
        model.settings.breakTheme = "blur"
        let before = model.engine.remainingSeconds
        model.previewBreak()
        check(
            model.isPreviewing && breakWindows.map(\.frame) == NSScreen.screens.map(\.frame),
            "preview covers every display")
        check(
            breakWindows.allSatisfy { !$0.isOpaque && $0.backgroundColor == .clear },
            "desktop blur uses transparent break windows")
        func hasDesktopBlur(_ view: NSView, screenSize: NSSize) -> Bool {
            if let effect = view as? NSVisualEffectView, effect.blendingMode == .behindWindow,
                effect.material == .fullScreenUI, effect.state == .active,
                effect.bounds.width >= screenSize.width, effect.bounds.height >= screenSize.height
            {
                return true
            }
            return view.subviews.contains { hasDesktopBlur($0, screenSize: screenSize) }
        }
        check(
            breakWindows.allSatisfy { window in
                guard let content = window.contentView else { return false }
                content.layoutSubtreeIfNeeded()
                return hasDesktopBlur(content, screenSize: window.frame.size)
            }, "active native blur covers every break window")
        (breakWindows.first as? BreakWindow)?.cancelOperation(nil)
        check(!model.isPreviewing && breakWindows.isEmpty && model.records.isEmpty, "preview dismisses without history")
        check(model.engine.remainingSeconds == before, "preview preserves timer")
        model.settings.breakPresentation.display = "active"
        model.previewBreak(kind: .long)
        check(
            breakWindows.count == 1 && model.previewBreakKind == .long
                && breakWindows.first?.frame == NSScreen.activeBreakDisplay?.frame,
            "long-break preview covers the active display")
        model.handleEscape()
        check(
            !model.isPreviewing && model.engine.remainingSeconds == before && model.records.isEmpty,
            "long-break preview preserves the live timer and history")
        model.settings.breakPresentation = BreakPresentationSettings()
        model.previewBreak()
        openSettings()
        check(
            !model.isPreviewing && breakWindows.isEmpty && dashboard?.isVisible == true,
            "opening settings closes an active break preview")
        model.startBreak()
        check(
            model.engine.phase == .resting && !breakWindows.isEmpty
                && breakWindows.map(\.frame) == NSScreen.screens.map(\.frame),
            "real break covers every display")
        model.selectedPage = "about"
        openSettings()
        check(
            model.selectedPage == "about" && NSApp.keyWindow !== dashboard && !breakWindows.isEmpty,
            "opening settings during a full-screen break preserves break focus")
        model.selectedPage = "general"
        let activeBreakStatus = model.timerStatus()
        menuNeedsUpdate(statusMenu)
        check(
            statusMenu.items.first?.title == activeBreakStatus.summary
                && activeBreakStatus.title == "Break ends"
                && statusMenu.items.contains { $0.action == #selector(skip) }
                && !statusMenu.items.contains { $0.action == #selector(takeBreak) || $0.title == "Break Options" },
            "status menu offers the current break action instead of new break options")
        let firstEscape = Date()
        model.handleEscape(now: firstEscape)
        check(model.escapeArmed && model.engine.phase == .resting, "first Escape arms without skipping")
        model.handleEscape(isRepeat: true, now: firstEscape.addingTimeInterval(0.1))
        check(model.engine.phase == .resting, "held Escape cannot skip")
        model.handleEscape(now: firstEscape.addingTimeInterval(3))
        check(model.escapeArmed && model.engine.phase == .resting, "expired Escape requires another press")
        model.handleEscape(now: firstEscape.addingTimeInterval(3.2))
        check(
            model.engine.phase == .focusing && breakWindows.isEmpty && !model.escapeArmed,
            "second distinct Escape skips and clears confirmation")
        model.startBreak()
        model.pause(minutes: nil)
        check(model.engine.phase == .paused && breakWindows.isEmpty, "pause hides break windows")
        menuNeedsUpdate(statusMenu)
        check(
            statusMenu.items.first { $0.action == #selector(resume) }?.title == "Resume",
            "paused reminders show Resume in the status menu")
        model.resume()
        check(model.engine.phase == .resting && !breakWindows.isEmpty, "resume restores break windows")
        model.setSleeping(true)
        check(model.engine.phase == .paused && breakWindows.isEmpty, "sleep hides break windows")
        model.setDisplaySleeping(true)
        model.setSleeping(false)
        check(model.engine.phase == .paused && breakWindows.isEmpty, "system wake waits for sleeping display")
        model.setDisplaySleeping(false)
        check(model.engine.phase == .resting && !breakWindows.isEmpty, "wake restores break windows")
        model.setLocked(true)
        check(model.engine.phase == .paused && breakWindows.isEmpty, "lock hides break windows")
        model.setLocked(false)
        check(model.engine.phase == .resting && !breakWindows.isEmpty, "unlock restores break windows")
        model.snooze(minutes: 5)
        check(model.engine.phase == .focusing && breakWindows.isEmpty, "snooze closes break windows")
        check(model.completedCount(on: Date()) == 0, "snooze never counts a completed break")
        model.startBreak(kind: .long)
        model.skipBreak()
        check(breakWindows.isEmpty && model.engine.phase == .focusing, "skip closes long break windows")
        model.pause(minutes: nil)
        let pausedRemaining = model.engine.remainingSeconds
        menuNeedsUpdate(statusMenu)
        let pausedOptions = statusMenu.items.first { $0.title == "Break Options" }?.submenu
        if let pausedOptions,
            let delay = pausedOptions.items.firstIndex(where: { $0.action == #selector(snoozeFiveMinutes) })
        {
            pausedOptions.performActionForItem(at: delay)
        } else {
            failures.append("manually paused focus timer offers a menu bar delay")
        }
        model.activeApplicationChanged()
        check(
            model.engine.phase == .paused && model.engine.remainingSeconds == pausedRemaining + 300,
            "snooze extends a paused focus timer without resuming")
        model.resume()
        let beforeReminder = model.engine.remainingSeconds
        let beforeReminderHistory = model.records
        let beforeReminderKeyWindow = NSApp.keyWindow
        model.previewReminder(.blink)
        check(wellnessCardFollowsPointer(), "blink preview follows the pointer without taking focus or clicks")
        check(
            model.reminderKind == .blink && model.engine.remainingSeconds == beforeReminder,
            "blink preview preserves focus timer")
        let defaultBlink = model.settings.wellnessPresentation.blink
        let defaultBlinkWidth = reminderPanel?.frame.width ?? 0
        var enlargedBlink = defaultBlink
        enlargedBlink.position = .topRight
        enlargedBlink.size = .large
        model.settings.wellnessPresentation.followsPointer = false
        model.settings.wellnessPresentation.blink = enlargedBlink
        let enlargedBlinkFits: Bool
        if let panel = reminderPanel, let screen = NSScreen.main ?? NSScreen.screens.first {
            let frame = panel.frame
            let visibleFrame = screen.visibleFrame
            let expectedMaxX = visibleFrame.maxX - gap.width
            let expectedMaxY = visibleFrame.maxY - gap.height
            let matchesBehavior =
                panel.isVisible && !panel.canBecomeKey && panel.ignoresMouseEvents && reminderPointerTimer == nil
            let matchesFrame =
                frame.width > defaultBlinkWidth && abs(frame.maxX - expectedMaxX) < 1
                && abs(frame.maxY - expectedMaxY) < 1
            enlargedBlinkFits = matchesBehavior && matchesFrame
        } else {
            enlargedBlinkFits = false
        }
        check(enlargedBlinkFits, "wellness previews use the selected size and position without taking focus")
        model.settings.wellnessPresentation.blink = defaultBlink
        model.settings.wellnessPresentation.followsPointer = true
        model.previewReminder(.posture)
        check(wellnessCardFollowsPointer(), "posture preview follows the pointer without taking focus or clicks")
        check(
            model.reminderKind == .posture && model.engine.remainingSeconds == beforeReminder,
            "posture preview preserves focus timer")
        check(
            model.records == beforeReminderHistory && NSApp.keyWindow === beforeReminderKeyWindow,
            "wellness previews preserve history and keyboard focus")
        if let activeID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            model.settings.excludedBundleIDs = [activeID]
            check(
                model.engine.phase == .paused && model.reminderText == nil && reminderPanel?.isVisible == false
                    && reminderPointerTimer == nil,
                "foreground exclusion pauses and dismisses reminder")
            model.settings.excludedBundleIDs = []
            check(model.engine.phase == .focusing, "removing foreground exclusion resumes timer")
        } else {
            failures.append("foreground application available for exclusion check")
        }
        model.pause(minutes: nil)
        model.begin()
        animateTransitions = true
        model.previewReminder(.blink)
        check(wellnessCardFollowsPointer(), "blink preview appears while paused")
        let originalFrame = reminderPanel?.frame
        if let nextDisplay = NSScreen.screens.first(where: { !$0.frame.contains(testPointer) }) {
            testPointer = NSPoint(x: nextDisplay.visibleFrame.midX, y: nextDisplay.visibleFrame.midY)
        } else {
            testPointer.x += 60
        }
        // Drawing the preceding windows can delay the first tracking tick.
        // Check before the 1.5-second preview expires, across several run loop turns.
        let movementDeadline = DispatchTime.now() + .milliseconds(750)
        @MainActor func checkPointerMovement() {
            if wellnessCardFollowsPointer() && reminderPanel?.frame != originalFrame { return }
            guard DispatchTime.now() < movementDeadline else {
                failures.append("an already-visible wellness preview moves with the pointer")
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { checkPointerMovement() }
        }
        checkPointerMovement()
        let pausedTimer = model.engine.remainingSeconds
        let previewHistory = model.records
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.25) { [self] in
            check(
                model.reminderText == nil && !model.isReminderPreview && reminderPanel?.isVisible != true
                    && reminderPointerTimer == nil && model.engine.remainingSeconds == pausedTimer
                    && model.records == previewHistory,
                "live blink preview expires after 1.5 seconds without changing timer or history")
            model.previewReminder(.posture)
            check(wellnessCardFollowsPointer(), "posture preview appears while paused")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.25) { [self] in
                check(
                    model.reminderText == nil && !model.isReminderPreview && reminderPanel?.isVisible != true
                        && reminderPointerTimer == nil && model.engine.remainingSeconds == pausedTimer
                        && model.records == previewHistory,
                    "live posture preview expires after 1.5 seconds without changing timer or history")
                model.previewBreak()
                let dismissedWindows = breakWindows
                (breakWindows.first as? BreakWindow)?.cancelOperation(nil)
                check(
                    !dismissedWindows.isEmpty && !model.isPreviewing && breakWindows.isEmpty,
                    "Escape closes a preview during its entrance fade")
                model.previewBreak()
                let animatedWindows = breakWindows
                check(
                    !animatedWindows.isEmpty && animatedWindows.count == NSScreen.screens.count
                        && animatedWindows.allSatisfy { $0.alphaValue == 0 },
                    "animated preview starts transparent on every display")
                let fadeDeadline = DispatchTime.now() + .seconds(5)
                @MainActor func checkFinishedFade() {
                    if breakFadeTimer != nil && DispatchTime.now() < fadeDeadline {
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) {
                            checkFinishedFade()
                        }
                        return
                    }
                    check(breakFadeTimer == nil, "break entrance fade finishes")
                    check(
                        breakWindows.count == animatedWindows.count
                            && animatedWindows.allSatisfy { window in
                                breakWindows.contains { $0 === window } && window.isVisible
                                    && abs(window.alphaValue - 1) < 0.01
                            }, "current break windows reach full opacity")
                    check(
                        dismissedWindows.allSatisfy { !$0.isVisible },
                        "completed fade leaves dismissed windows closed")
                    model.handleEscape()
                    check(
                        !model.isPreviewing && breakWindows.isEmpty
                            && model.engine.remainingSeconds == pausedTimer && model.records == previewHistory,
                        "animated preview preserves timer and history")
                    strictPresentationSmokeCheck(check: check) {
                        if failures.isEmpty {
                            print("Wink platform smoke test passed (\(NSScreen.screens.count) display(s)).")
                        } else {
                            fputs("Wink platform smoke test FAILED: \(failures.joined(separator: ", "))\n", stderr)
                        }
                        self.model.stop()
                        if failures.isEmpty { NSApp.terminate(nil) } else { exit(1) }
                    }
                }
                checkFinishedFade()
            }
        }
    }
}

private final class DashboardWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, let editor = firstResponder as? NSTextView,
            editor.isFieldEditor,
            !editor.visibleRect.contains(editor.convert(event.locationInWindow, from: nil))
        {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }
}

private final class ReminderPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BreakWindow: NSWindow {
    var onEscape: ((Bool) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(event.isARepeat) } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) {
        let isRepeat = NSApp.currentEvent.map { $0.type == .keyDown && $0.isARepeat } ?? false
        onEscape?(isRepeat)
    }
}
