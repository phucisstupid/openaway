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

    func requestAccess() async -> Bool {
        if #available(macOS 14, *) {
            return (try? await store.requestFullAccessToEvents()) ?? false
        }
        return (try? await store.requestAccess(to: .event)) ?? false
    }

    func calendars() -> [PauseCalendar] {
        store.calendars(for: .event)
            .map { PauseCalendar(id: $0.calendarIdentifier, name: $0.title) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func busyTimes(around now: Date) -> [CalendarBusyTime] {
        let predicate = store.predicateForEvents(
            withStart: now, end: now.addingTimeInterval(60), calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard !event.isAllDay, event.availability != .free, event.status != .canceled,
                let start = event.startDate, let end = event.endDate, end > start
            else { return nil }
            let response = event.attendees?.first(where: \.isCurrentUser)?.participantStatus
            guard response != .declined else { return nil }
            let accepted = response == .accepted || event.organizer?.isCurrentUser == true || event.organizer == nil
            return CalendarBusyTime(
                start: start, end: end, calendarID: event.calendar.calendarIdentifier, accepted: accepted)
        }
    }
}

@MainActor
final class CalendarPauseMonitor {
    private var currentBusyTimes: [CalendarBusyTime] = []
    private var fetchedAt: Date?
    private var refresh: Task<Void, Never>?

    static var hasAccess: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(macOS 14, *) { return status == .fullAccess }
        return status == .authorized
    }

    static var canRequestAccess: Bool {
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

    func stop() {
        refresh?.cancel()
        refresh = nil
        fetchedAt = nil
        currentBusyTimes.removeAll()
    }
}
