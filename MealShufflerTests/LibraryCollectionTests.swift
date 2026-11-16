import XCTest
@testable import MealShuffler

/// Putting a recipe in a collection from the recipe itself, rather than from the collection's
/// own screen.
@MainActor
final class LibraryCollectionTests: XCTestCase {

    private func makeStore() throws -> AppStore {
        let suite = "LibraryCollectionTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let store = AppStore(
            repository: UserDefaultsStateRepository(defaults: defaults),
            random: SeededRandomSource(seed: 7),
            widgetRefresher: RecordingWidgetRefresher(),
            reminderService: RecordingReminderScheduler()
        )
        store.completeOnboarding()
        return store
    }

    func testARecipeGoesInAndComesOutOfACollection() throws {
        let store = try makeStore()
        let meal = try XCTUnwrap(store.meals.first)
        store.householdTools.collections["Hverdag"] = []

        XCTAssertFalse(store.isInCollection(meal, title: "Hverdag"))
        store.setCollectionMembership(meal, title: "Hverdag", included: true)
        XCTAssertTrue(store.isInCollection(meal, title: "Hverdag"))
        XCTAssertEqual(store.householdTools.collections["Hverdag"], [meal.id])

        store.setCollectionMembership(meal, title: "Hverdag", included: false)
        XCTAssertFalse(store.isInCollection(meal, title: "Hverdag"))
        XCTAssertEqual(store.householdTools.collections["Hverdag"], [])
    }

    /// A menu drawn before a collection was deleted must not bring it back.
    func testAMissingCollectionIsNotCreated() throws {
        let store = try makeStore()
        let meal = try XCTUnwrap(store.meals.first)

        store.setCollectionMembership(meal, title: "Borte", included: true)

        XCTAssertNil(store.householdTools.collections["Borte"])
        XCTAssertFalse(store.isInCollection(meal, title: "Borte"))
    }
}
