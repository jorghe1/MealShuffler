import EventKit
import Foundation

/// Which evenings are already full.
///
/// A household knows on Sunday that Tuesday has football at six. That belongs in the plan --
/// a quick dinner that evening -- and it is already in their calendar, so the app reads it
/// rather than asking for it again. Only read, never written; nothing leaves the phone.
protocol BusyEveningProviding: AnyObject {
    /// Days in the week starting at `weekStart` with something in the calendar around dinner.
    func busyDays(inWeekStarting weekStart: Date, dinnerHour: Int) -> Set<Weekday>
}

/// Reads the device calendars through EventKit, when the household has turned it on.
final class CalendarBusyEvenings: BusyEveningProviding {
    static let enabledKey = "calendar-busy-evenings-enabled"
    static let minutesKey = "calendar-busy-evenings-minutes"
    static let defaultMinutes = 25

    /// Created on first use, which is after access was granted: a store made before the
    /// grant (the grant is asked for through another instance) does not see the events.
    private var store: EKEventStore?

    private struct Reading {
        let dinnerHour: Int
        let days: Set<Weekday>
        let readAt: Date
    }

    /// One reading per week. The planner asks for this week and next in turn, and a cache
    /// that held one week threw the other away on every call.
    private var cache: [Date: Reading] = [:]

    /// Whether the household turned the feature on in Settings. Device-local: calendars are
    /// per phone.
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    /// The time limit a busy evening gets.
    static var minutes: Int {
        let stored = UserDefaults.standard.integer(forKey: minutesKey)
        return stored > 0 ? stored : defaultMinutes
    }

    static var isAuthorized: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    /// Asks once. Returns whether events can be read.
    static func requestAccess() async -> Bool {
        if isAuthorized { return true }
        return (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    func busyDays(inWeekStarting weekStart: Date, dinnerHour: Int) -> Set<Weekday> {
        guard Self.isEnabled, Self.isAuthorized else { return [] }
        // Planning runs several times per change; the calendar does not move that fast.
        if let reading = cache[weekStart], reading.dinnerHour == dinnerHour,
           Date.now.timeIntervalSince(reading.readAt) < 300 {
            return reading.days
        }
        let days = readBusyDays(inWeekStarting: weekStart, dinnerHour: dinnerHour)
        // A handful of weeks at most; anything older than that is not asked for again.
        if cache.count >= 8 { cache.removeAll() }
        cache[weekStart] = Reading(dinnerHour: dinnerHour, days: days, readAt: .now)
        return days
    }

    /// One query for the whole week, then sorted into evenings.
    private func readBusyDays(inWeekStarting weekStart: Date, dinnerHour: Int) -> Set<Weekday> {
        let calendar = Calendar.current
        // From two hours before dinner until an hour after: the window that decides
        // whether there is time to cook.
        var windows: [(day: Weekday, start: Date, end: Date)] = []
        for day in Weekday.allCases {
            let date = day.date(inWeekStarting: weekStart, calendar: calendar)
            guard let start = calendar.date(bySettingHour: max(dinnerHour - 2, 0), minute: 0, second: 0, of: date),
                  let end = calendar.date(bySettingHour: min(dinnerHour + 1, 23), minute: 0, second: 0, of: date) else { continue }
            windows.append((day: day, start: start, end: end))
        }
        guard let earliest = windows.map({ $0.start }).min(), let latest = windows.map({ $0.end }).max() else { return [] }

        let eventStore = store ?? EKEventStore()
        store = eventStore
        let predicate = eventStore.predicateForEvents(withStart: earliest, end: latest, calendars: nil)
        let events = eventStore.events(matching: predicate).filter(Self.keepsTheEveningBusy)

        var days: Set<Weekday> = []
        for window in windows where events.contains(where: { $0.startDate < window.end && $0.endDate > window.start }) {
            days.insert(window.day)
        }
        return days
    }

    /// Whether an event actually takes the evening.
    ///
    /// All-day events and ones marked free never did. Neither does a cancelled event, or an
    /// invitation the user declined: both stay in the calendar but nobody goes.
    private static func keepsTheEveningBusy(_ event: EKEvent) -> Bool {
        if event.isAllDay || event.availability == .free { return false }
        if event.status == .canceled { return false }
        if let me = event.attendees?.first(where: { $0.isCurrentUser }), me.participantStatus == .declined {
            return false
        }
        return true
    }

    /// Forgets the last reading, so a change in the calendar shows up when the app returns.
    func invalidate() {
        cache.removeAll()
    }
}
