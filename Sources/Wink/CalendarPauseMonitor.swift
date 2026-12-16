import EventKit
import Foundation

struct PauseCalendar: Identifiable, Sendable {
    let id: String
    let name: String
}

private struct CalendarBusyTime: Sendable {
    let start: Date
    let end: Date
    let calendarID: String
    let accepted: Bool
}

/// Synchronously claimed monotonic counter preventing an older `releaseStore` task from nilling a newer `EKEventStore`.
private final class CalendarStoreGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64 = 0

    func claim() -> UInt64 {
        lock.withLock {
            current &+= 1
            return current
        }
    }

    func isCurrent(_ expected: UInt64) -> Bool {
        lock.withLock { current == expected }
    }
}

private actor CalendarPauseData {
    static let shared = CalendarPauseData()
    private static let windowSeconds: TimeInterval = 6 * 3600

    private let generation = CalendarStoreGeneration()
    private var store: EKEventStore?
    private var syncedWithAccess = CalendarPauseMonitor.hasAccess

    nonisolated func claimGeneration() -> UInt64 {
        generation.claim()
    }

    func releaseStore(ifGenerationMatches expected: UInt64) {
        guard generation.isCurrent(expected) else { return }
        store = nil
        syncedWithAccess = CalendarPauseMonitor.hasAccess
    }

    func requestAccess() async -> Bool {
        let store = getStore()
        let granted: Bool
        if #available(macOS 14, *) {
            granted = (try? await store.requestFullAccessToEvents()) ?? false
        } else {
            granted = (try? await store.requestAccess(to: .event)) ?? false
        }
        if granted { store.reset() }
        syncedWithAccess = granted
        return granted
    }

    func calendars() -> [PauseCalendar] {
        let store = getStore()
        syncStoreAccessIfNeeded(store)
        return store.calendars(for: .event)
            .map { PauseCalendar(id: $0.calendarIdentifier, name: $0.title) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func busyWindow(around now: Date, generation expected: UInt64) -> (times: [CalendarBusyTime], end: Date)? {
        guard !Task.isCancelled, generation.isCurrent(expected) else { return nil }
        let store = getStore()
        syncStoreAccessIfNeeded(store)
        let end = now.addingTimeInterval(Self.windowSeconds)
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        let times: [CalendarBusyTime] = store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.availability != .free, event.status != .canceled,
                let start = event.startDate, let eventEnd = event.endDate, eventEnd > start
            else { return nil }
            let response = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
            guard response != .declined else { return nil }
            let accepted = CalendarPauseMonitor.isAcceptedEvent(
                organizerIsCurrentUser: event.organizer?.isCurrentUser, currentUserStatus: response)
            return CalendarBusyTime(
                start: start, end: eventEnd, calendarID: event.calendar.calendarIdentifier, accepted: accepted)
        }
        return (times, end)
    }

    private func getStore() -> EKEventStore {
        if let store { return store }
        let created = EKEventStore()
        store = created
        syncedWithAccess = CalendarPauseMonitor.hasAccess
        return created
    }

    private func syncStoreAccessIfNeeded(_ store: EKEventStore) {
        let granted = CalendarPauseMonitor.hasAccess
        if CalendarPauseMonitor.shouldResetStore(previouslyGranted: syncedWithAccess, currentlyGranted: granted) {
            store.reset()
        }
        syncedWithAccess = granted
    }
}

@MainActor
final class CalendarPauseMonitor {
    var onChange: (() -> Void)?

    private var currentBusyTimes: [CalendarBusyTime] = []
    private var windowStart: Date?
    private var windowEnd: Date?
    private var needsRefresh = false
    private var refreshTask: Task<Void, Never>?
    private var isActive = false
    nonisolated(unsafe) private var observerTokens: [NSObjectProtocol] = []

    deinit {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    nonisolated static func isAcceptedEvent(
        organizerIsCurrentUser: Bool?, currentUserStatus: EKParticipantStatus?
    ) -> Bool {
        if organizerIsCurrentUser == true { return true }
        if let currentUserStatus { return currentUserStatus == .accepted }
        return organizerIsCurrentUser == nil
    }

    nonisolated static func shouldResetStore(previouslyGranted: Bool, currentlyGranted: Bool) -> Bool {
        currentlyGranted && !previouslyGranted
    }

    nonisolated static var hasAccess: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14, *) { return status == .fullAccess }
        return status == .authorized
    }

    nonisolated static var canRequestAccess: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14, *), status == .writeOnly { return true }
        return status == .notDetermined
    }

    static func requestAccess() async -> Bool {
        _ = CalendarPauseData.shared.claimGeneration()
        return await CalendarPauseData.shared.requestAccess()
    }

    static func availableCalendars() async -> [PauseCalendar] {
        guard hasAccess else { return [] }
        _ = CalendarPauseData.shared.claimGeneration()
        return await CalendarPauseData.shared.calendars()
    }

    func isBusy(now: Date, acceptedOnly: Bool, selectedIDs: Set<String>?) -> Bool {
        guard Self.hasAccess, selectedIDs?.isEmpty != true else {
            stop(releaseStore: true)
            return false
        }
        ensureActive()
        let outsideWindow = windowStart.map { now < $0 } ?? true || windowEnd.map { now >= $0 } ?? true
        if refreshTask == nil, needsRefresh || outsideWindow {
            fetch(at: now)
        }
        return currentBusyTimes.contains { event in
            event.start <= now && now < event.end && (!acceptedOnly || event.accepted)
                && (selectedIDs?.contains(event.calendarID) ?? true)
        }
    }

    func nextBoundaryDate(after now: Date, acceptedOnly: Bool, selectedIDs: Set<String>?) -> Date? {
        guard isActive, Self.hasAccess, selectedIDs?.isEmpty != true, let windowEnd else { return nil }
        var earliest: Date? = windowEnd > now ? windowEnd : nil
        for event in currentBusyTimes
        where (!acceptedOnly || event.accepted) && (selectedIDs?.contains(event.calendarID) ?? true) {
            if event.start > now {
                earliest = earliest.map { min($0, event.start) } ?? event.start
            }
            if event.end > now {
                earliest = earliest.map { min($0, event.end) } ?? event.end
            }
        }
        return earliest
    }

    func invalidateCache() {
        refreshTask?.cancel()
        refreshTask = nil
        windowStart = nil
        windowEnd = nil
        needsRefresh = true
    }

    func stop(releaseStore: Bool = true) {
        if releaseStore {
            let hadState =
                isActive || refreshTask != nil || !currentBusyTimes.isEmpty || windowStart != nil
                || windowEnd != nil || needsRefresh || !observerTokens.isEmpty
            guard hadState else { return }
            refreshTask?.cancel()
            refreshTask = nil
            currentBusyTimes.removeAll()
            windowStart = nil
            windowEnd = nil
            needsRefresh = false
            isActive = false
            removeObservers()
            let generation = CalendarPauseData.shared.claimGeneration()
            Task { await CalendarPauseData.shared.releaseStore(ifGenerationMatches: generation) }
        } else {
            guard isActive || refreshTask != nil || !observerTokens.isEmpty else { return }
            refreshTask?.cancel()
            refreshTask = nil
            isActive = false
            needsRefresh = true
            removeObservers()
        }
    }

    private func ensureActive() {
        guard !isActive else { return }
        isActive = true
        let names: [Notification.Name] = [
            .EKEventStoreChanged, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
        ]
        observerTokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.invalidateAndReload()
                }
            }
        }
    }

    private func removeObservers() {
        for token in observerTokens {
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    private func invalidateAndReload() {
        guard isActive else { return }
        refreshTask?.cancel()
        refreshTask = nil
        windowStart = nil
        windowEnd = nil
        needsRefresh = true
        if Self.hasAccess {
            fetch(at: Date())
        } else {
            stop(releaseStore: true)
            onChange?()
        }
    }

    private func fetch(at now: Date) {
        let generation = CalendarPauseData.shared.claimGeneration()
        refreshTask = Task { [weak self] in
            guard let result = await CalendarPauseData.shared.busyWindow(around: now, generation: generation) else {
                if let self, !Task.isCancelled {
                    self.refreshTask = nil
                }
                return
            }
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.currentBusyTimes = result.times
            self.windowStart = now
            self.windowEnd = result.end
            self.needsRefresh = false
            self.refreshTask = nil
            self.onChange?()
        }
    }

    static func smokeCheck() -> Bool {
        let now = Date()
        let monitor = CalendarPauseMonitor()
        monitor.isActive = true
        monitor.currentBusyTimes = [
            CalendarBusyTime(
                start: now.addingTimeInterval(10), end: now.addingTimeInterval(40), calendarID: "cal-1", accepted: true),
            CalendarBusyTime(
                start: now.addingTimeInterval(5), end: now.addingTimeInterval(20), calendarID: "cal-2", accepted: false),
        ]
        monitor.windowStart = now
        monitor.windowEnd = now.addingTimeInterval(100)
        let boundariesMatch =
            !Self.hasAccess
            || (monitor.nextBoundaryDate(after: now, acceptedOnly: true, selectedIDs: nil) == now.addingTimeInterval(10)
                && monitor.nextBoundaryDate(after: now, acceptedOnly: false, selectedIDs: nil)
                    == now.addingTimeInterval(5)
                && monitor.nextBoundaryDate(after: now, acceptedOnly: false, selectedIDs: ["cal-1"])
                    == now.addingTimeInterval(10))

        // Transient pause preserves cached events while marking them for background refresh on resume.
        monitor.stop(releaseStore: false)
        let preservedOnTransientPause =
            !monitor.isActive && monitor.needsRefresh && monitor.currentBusyTimes.count == 2
        monitor.stop(releaseStore: true)
        let clearedOnFullStop = monitor.currentBusyTimes.isEmpty && monitor.windowEnd == nil && !monitor.needsRefresh

        // Monotonic generation invalidates stale release requests.
        let generation = CalendarStoreGeneration()
        let first = generation.claim()
        let second = generation.claim()
        let generationMonotonic = !generation.isCurrent(first) && generation.isCurrent(second)

        return isAcceptedEvent(organizerIsCurrentUser: nil, currentUserStatus: nil)
            && !isAcceptedEvent(organizerIsCurrentUser: nil, currentUserStatus: .tentative)
            && !isAcceptedEvent(organizerIsCurrentUser: nil, currentUserStatus: .pending)
            && isAcceptedEvent(organizerIsCurrentUser: nil, currentUserStatus: .accepted)
            && isAcceptedEvent(organizerIsCurrentUser: true, currentUserStatus: nil)
            && isAcceptedEvent(organizerIsCurrentUser: true, currentUserStatus: .tentative)
            && !isAcceptedEvent(organizerIsCurrentUser: false, currentUserStatus: nil)
            && !isAcceptedEvent(organizerIsCurrentUser: false, currentUserStatus: .tentative)
            && isAcceptedEvent(organizerIsCurrentUser: false, currentUserStatus: .accepted)
            && shouldResetStore(previouslyGranted: false, currentlyGranted: true)
            && !shouldResetStore(previouslyGranted: true, currentlyGranted: true)
            && !shouldResetStore(previouslyGranted: false, currentlyGranted: false)
            && !shouldResetStore(previouslyGranted: true, currentlyGranted: false)
            && boundariesMatch && preservedOnTransientPause && clearedOnFullStop && generationMonotonic
    }
}
