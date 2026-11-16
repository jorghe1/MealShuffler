import Foundation
@testable import MealShuffler

/// Fixed answers, for tests.
final class FixedBusyEvenings: BusyEveningProviding {
    var days: Set<Weekday>

    init(_ days: Set<Weekday> = []) {
        self.days = days
    }

    func busyDays(inWeekStarting weekStart: Date, dinnerHour: Int) -> Set<Weekday> { days }
}
