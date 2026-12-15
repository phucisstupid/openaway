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

private actor CalendarPauseData {
    static let shared = CalendarPauseData()
    private let store = EKEventStore()
    private var syncedWithAccess = CalendarPauseMonitor.hasAccess

    func requestAccess() async -> Bool {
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
        syncStoreAccessIfNeeded()
        return store.calendars(for: .event)
            .map { PauseCalendar(id: $0.calendarIdentifier, name: $0.title) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func busyTimes(around now: Date) -> [CalendarBusyTime] {
        syncStoreAccessIfNeeded()
        let predicate = store.predicateForEvents(
            withStart: now, end: now.addingTimeInterval(60), calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.availability != .free, event.status != .canceled,
                let start = event.startDate, let end = event.endDate, end > start
            else { return nil }
            let response = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
            guard response != .declined else { return nil }
            let accepted = CalendarPauseMonitor.isAcceptedEvent(
                organizerIsCurrentUser: event.organizer?.isCurrentUser, currentUserStatus: response)
            return CalendarBusyTime(
                start: start, end: end, calendarID: event.calendar.calendarIdentifier, accepted: accepted)
        }
    }

    private func syncStoreAccessIfNeeded() {
        let granted = CalendarPauseMonitor.hasAccess
        if CalendarPauseMonitor.shouldResetStore(previouslyGranted: syncedWithAccess, currentlyGranted: granted) {
            store.reset()
        }
        syncedWithAccess = granted
    }
}

private final class CalendarStoreObserver: @unchecked Sendable {
    private let token: NSObjectProtocol

    init(handler: @escaping @MainActor @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in handler() }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

@MainActor
final class CalendarPauseMonitor {
    private var currentBusyTimes: [CalendarBusyTime] = []
    private var fetchedAt: Date?
    private var refresh: Task<Void, Never>?
    private var storeObserver: CalendarStoreObserver?

    init() {
        storeObserver = CalendarStoreObserver { [weak self] in
            self?.invalidateCache()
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

    static func requestAccess() async -> Bool { await CalendarPauseData.shared.requestAccess() }

    static func availableCalendars() async -> [PauseCalendar] {
        guard hasAccess else { return [] }
        return await CalendarPauseData.shared.calendars()
    }

    func isBusy(now: Date, acceptedOnly: Bool, selectedIDs: Set<String>?) -> Bool {
        guard Self.hasAccess, selectedIDs?.isEmpty != true else {
            stop()
            return false
        }
        if refresh == nil, fetchedAt.map({ now < $0 || now.timeIntervalSince($0) >= 10 }) ?? true {
            refresh = Task { [weak self] in
                let times = await CalendarPauseData.shared.busyTimes(around: now)
                guard !Task.isCancelled, let self else { return }
                fetchedAt = now
                currentBusyTimes = times
                refresh = nil
            }
        }
        return currentBusyTimes.contains { event in
            event.start <= now && now < event.end && (!acceptedOnly || event.accepted)
                && (selectedIDs?.contains(event.calendarID) ?? true)
        }
    }

    func invalidateCache() {
        refresh?.cancel()
        refresh = nil
        fetchedAt = nil
    }

    func stop() {
        invalidateCache()
        currentBusyTimes.removeAll()
    }

    static func smokeCheck() -> Bool {
        isAcceptedEvent(organizerIsCurrentUser: nil, currentUserStatus: nil)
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
    }
}
