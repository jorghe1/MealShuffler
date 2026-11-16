import Foundation
@testable import MealShuffler

// Helpers only the tests use. They lived in the app target, where they shipped in every
// build and nothing called them.

extension WeeklyPlan {
    /// True once the calendar has moved past this plan's week.
    func isStale(now: Date = .now, calendar: Calendar = .current) -> Bool {
        startDate < WeekAnchor.startOfWeek(containing: now, calendar: calendar)
    }
}

extension RecipeInbox {
    /// Empties the inbox, images and all, between tests.
    static func removeAll() {
        for item in all() { remove(item.id) }
    }
}
