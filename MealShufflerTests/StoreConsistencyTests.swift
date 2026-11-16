import XCTest
@testable import MealShuffler

/// Changes that reached further than they should: deleting a recipe rewrote dinners already
/// eaten, undo took back changes made after it, a cook froze the day, hand-typed shopping
/// vanished with the week, and "new this year" forgot what the pruned history knew.
@MainActor
final class StoreConsistencyTests: XCTestCase {

    private func makeStore(seed: UInt64 = 17) throws -> AppStore {
        let suite = "StoreConsistencyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, random: SeededRandomSource(seed: seed))
        store.completeOnboarding()
        return store
    }

    private func customMeal(_ name: String = "Bestemors suppe") -> Meal {
        Meal(name: name, subtitle: "", emoji: "🍲", prepMinutes: 20, tags: [.soup],
             ingredients: [Ingredient(name: "Gulrot", quantity: 2, unit: "stk", aisle: .pantry)],
             source: .manual)
    }

    // MARK: - Deleting a recipe

    func testDeletingARecipeLeavesACookedDinnerWhereItWas() throws {
        let store = try makeStore()
        let meal = customMeal()
        XCTAssertTrue(store.saveMeal(meal))
        let day = try XCTUnwrap(Weekday.ordered().last)
        store.setMeal(meal, on: day)
        store.markCooked(meal, on: day)
        XCTAssertTrue(store.isCompleted(on: day))

        store.deleteMeal(meal)

        XCTAssertEqual(store.plan[day]?.mealID, meal.id, "What was eaten stays what was eaten")
    }

    func testDeletingARecipeRedrawsADayStillToCome() throws {
        let store = try makeStore()
        let meal = customMeal()
        XCTAssertTrue(store.saveMeal(meal))
        let day = try XCTUnwrap(Weekday.ordered().last)
        store.setMeal(meal, on: day)

        store.deleteMeal(meal)

        XCTAssertNotEqual(store.plan[day]?.mealID, meal.id)
    }

    func testDeletingARecipeLeavesNoEmptyDinnerOnNextWeek() throws {
        let store = try makeStore()
        let meal = customMeal()
        XCTAssertTrue(store.saveMeal(meal))
        store.setNextWeekMeal(meal, on: .wednesday)
        XCTAssertEqual(store.nextWeekPlan?[.wednesday]?.mealID, meal.id)

        store.deleteMeal(meal)

        XCTAssertNil(store.nextWeekPlan?[.wednesday], "The day reads as not planned, not as a dinner with no dish")
    }

    func testDeletingARecipeEndsTheUndo() throws {
        let store = try makeStore()
        let meal = customMeal()
        XCTAssertTrue(store.saveMeal(meal))
        store.shuffleAll()
        XCTAssertTrue(store.canUndo)

        store.deleteMeal(meal)

        XCTAssertFalse(store.canUndo)
    }

    // MARK: - Undo

    func testAddingAFreezerBatchEndsTheUndo() throws {
        let store = try makeStore()
        store.shuffleAll()
        XCTAssertTrue(store.canUndo)

        store.addFreezerBatch(SampleMeals.all[0], portions: 4, label: "Gryte")

        XCTAssertFalse(store.canUndo, "Undoing the shuffle would have thrown the batch away")
        XCTAssertEqual(store.householdTools.freezer.count, 1)
    }

    func testClearingHistoryEndsTheUndo() throws {
        let store = try makeStore()
        store.shuffleAll()
        XCTAssertTrue(store.canUndo)

        store.clearHistory()

        XCTAssertFalse(store.canUndo, "Undoing the shuffle would have brought the history back")
    }

    func testUndoingTheFirstPlanOfNextWeekPutsTheDaySettingsBack() throws {
        let store = try makeStore()
        XCTAssertNil(store.nextWeekPlan)
        var context = store.context(for: .tuesday, nextWeek: true)
        context.diners = 7
        store.updateNextWeekContext(context, for: .tuesday)
        XCTAssertNotNil(store.nextWeekPlan)

        store.undoLastChange()

        XCTAssertNil(store.nextWeekPlan)
        XCTAssertNil(store.nextWeekContexts[.tuesday])
    }

    // MARK: - Next week behaves like this week

    func testSwappingTwoDaysOfNextWeekUnlocksBoth() throws {
        let store = try makeStore()
        store.planNextWeek()
        let next = try XCTUnwrap(store.nextWeekPlan)
        let days = Weekday.ordered().filter { next[$0]?.kind == .meal && next[$0]?.mealID != nil }
        guard days.count >= 2 else { throw XCTSkip("Next week has fewer than two cooked dinners") }
        let first = days[0], second = days[1]
        let firstMeal = next[first]?.mealID, secondMeal = next[second]?.mealID
        if next[first]?.isLocked != true { store.toggleNextWeekLock(day: first) }
        XCTAssertEqual(store.nextWeekPlan?[first]?.isLocked, true)

        store.swapNextWeek(between: first, and: second)

        XCTAssertEqual(store.nextWeekPlan?[first]?.mealID, secondMeal)
        XCTAssertEqual(store.nextWeekPlan?[second]?.mealID, firstMeal)
        XCTAssertEqual(store.nextWeekPlan?[first]?.isLocked, false)
        XCTAssertEqual(store.nextWeekPlan?[second]?.isLocked, false)
    }

    // MARK: - Shopping

    func testHandTypedItemsStillToBuyFollowTheWeek() throws {
        let store = try makeStore()
        store.addGroceryItem(name: "Batterier", quantity: nil, unit: "", aisle: .pantry)
        store.addGroceryItem(name: "Kaffe", quantity: nil, unit: "", aisle: .pantry)
        let coffee = try XCTUnwrap(store.manualGroceryItems.first { $0.name == "Kaffe" })
        let line = try XCTUnwrap(store.groceryItems.first { $0.id == coffee.groceryID })
        store.toggleGroceryItem(line)

        store.rollOverIfNeeded(now: WeekAnchor.startOfNextWeek(after: store.plan.startDate))

        XCTAssertEqual(store.manualGroceryItems.map(\.name), ["Batterier"],
                       "What was not bought is still to buy; what was bought is done")
    }

    func testStaplesKeepTheNameTheyWereTypedAs() throws {
        let store = try makeStore()
        store.addStaple(named: "Kål")
        XCTAssertEqual(store.pantryStapleList.map(\.name), ["Kål"])
        XCTAssertTrue(store.pantryStaples.contains(AppStore.stapleKey("Kål")))

        store.removeStaples([AppStore.stapleKey("Kål")])
        XCTAssertTrue(store.pantryStapleList.isEmpty)
        XCTAssertEqual(store.householdTools.stapleNames ?? [:], [:])

        // Saved before names were kept: the key, capitalised.
        store.pantryStaples.insert("palegg")
        XCTAssertEqual(store.pantryStapleList.map(\.name), ["Palegg"])
    }

    func testStartingOverClearsNextWeekToo() throws {
        let store = try makeStore()
        store.planNextWeek()
        XCTAssertNotNil(store.nextWeekPlan)

        store.resetForPreview()

        XCTAssertNil(store.nextWeekPlan)
        XCTAssertTrue(store.nextWeekContexts.isEmpty)
        XCTAssertTrue(store.nextWeekConflicts.isEmpty)
        XCTAssertTrue(store.stockedGroceryIDs.isEmpty)
    }

    // MARK: - Who cooks

    func testAssigningACookLeavesTheDaySettingsAlone() throws {
        let store = try makeStore()
        store.addHouseholdMember(named: "Kari")
        let kari = try XCTUnwrap(store.household.members.first { $0.displayName == "Kari" })
        let stored = store.dayContexts[.thursday]

        store.setCook(kari.id, for: .thursday)
        XCTAssertEqual(store.dayContexts[.thursday], stored, "Nothing about the day was frozen")

        store.setHouseholdSize(6)
        XCTAssertEqual(store.context(for: .thursday).diners, 6, "The day still follows the household size")
        XCTAssertEqual(store.cook(for: .thursday)?.id, kari.id)
    }

    func testACookForNextWeekIsStillThereWhenNextWeekArrives() throws {
        let store = try makeStore()
        store.addHouseholdMember(named: "Ola")
        let ola = try XCTUnwrap(store.household.members.first { $0.displayName == "Ola" })
        store.planNextWeek()
        store.setCook(ola.id, for: .tuesday, nextWeek: true)
        XCTAssertEqual(store.cook(for: .tuesday, nextWeek: true)?.id, ola.id)

        store.rollOverIfNeeded(now: WeekAnchor.startOfNextWeek(after: store.plan.startDate))

        XCTAssertEqual(store.cook(for: .tuesday)?.id, ola.id)
    }

    func testACookStoredInTheDaySettingsByAnOlderBuildStillShows() throws {
        let store = try makeStore()
        store.addHouseholdMember(named: "Kari")
        let kari = try XCTUnwrap(store.household.members.first { $0.displayName == "Kari" })
        var context = store.context(for: .monday)
        context.cookMemberID = kari.id
        store.dayContexts[.monday] = context
        XCTAssertEqual(store.cook(for: .monday)?.id, kari.id)

        store.setCook(nil, for: .monday)

        XCTAssertNil(store.cook(for: .monday), "Clearing the cook clears the old one too")
    }

    // MARK: - Dinner year

    func testCookingRemembersTheFirstTime() throws {
        let store = try makeStore()
        let day = try XCTUnwrap(Weekday.ordered().first { store.plan[$0]?.kind == .meal && store.plan[$0]?.mealID != nil })
        let mealID = try XCTUnwrap(store.plan[day]?.mealID)
        let date = store.plan.date(for: day)

        store.handleReminderAction(.cooked(mealID: mealID, day: day, date: date))

        XCTAssertEqual(store.householdTools.firstCookedDates?[mealID], date)
    }

    func testADishFirstCookedLastYearIsNotNewThisYear() throws {
        let store = try makeStore()
        let day = try XCTUnwrap(Weekday.ordered().first { store.plan[$0]?.kind == .meal && store.plan[$0]?.mealID != nil })
        let mealID = try XCTUnwrap(store.plan[day]?.mealID)
        let date = store.plan.date(for: day)
        let lastYear = try XCTUnwrap(Calendar.current.date(byAdding: .year, value: -1, to: date))
        // The history from back then has been pruned; only the first-cooked map remembers.
        store.householdTools.firstCookedDates = [mealID: lastYear]

        store.handleReminderAction(.cooked(mealID: mealID, day: day, date: date))

        let summary = store.yearSummary(for: Calendar.current.component(.year, from: date))
        XCTAssertEqual(summary.distinctDishes, 1)
        XCTAssertEqual(summary.newDishes, 0)
    }

    // MARK: - Saving

    func testFlushingWithNothingChangedWritesNothing() throws {
        let repository = CountingRepository()
        let suite = "StoreConsistencyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let store = AppStore(repository: repository, random: SeededRandomSource(seed: 3),
                             widgetRefresher: RecordingWidgetRefresher(),
                             reminderService: RecordingReminderScheduler(),
                             widgetSummaryDefaults: defaults)
        store.flushPendingWrites()
        XCTAssertNotNil(repository.load(), "A household with nothing on disk is written")
        let writes = repository.saveCount

        store.flushPendingWrites()
        XCTAssertEqual(repository.saveCount, writes, "Nothing changed, so nothing is written")

        store.setHouseholdSize(3)
        store.flushPendingWrites()
        XCTAssertEqual(repository.saveCount, writes + 1)
        XCTAssertEqual(repository.load()?.householdSize, 3)
    }
}

/// Keeps state in memory and counts the writes.
private final class CountingRepository: AppStateRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AppStateSnapshot?
    private var saves = 0

    var saveCount: Int { lock.withLock { saves } }

    func load() -> AppStateSnapshot? { lock.withLock { stored } }
    func save(_ snapshot: AppStateSnapshot) { try? saveOrThrow(snapshot) }
    func saveOrThrow(_ snapshot: AppStateSnapshot) throws {
        lock.withLock {
            stored = snapshot
            saves += 1
        }
    }
}
