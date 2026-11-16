import XCTest
@testable import MealShuffler

/// The one-item helpers the confirmation dialogs call once the household has said yes.
@MainActor
final class HouseholdHelperTests: XCTestCase {
    func testRemovingOneMemberTakesTheirTastesAndRulesWithThem() throws {
        let store = try makeStore()
        store.addHouseholdMember(named: "Emma")
        let member = try XCTUnwrap(store.household.members.last)
        store.setPreference(.disliked, for: SampleMeals.all[0], member: member.id)
        store.rules = [PlanningRule(title: "Emma", constraint: .excludedOn(day: .everyDay, matcher: .dislikedBy(memberID: member.id)))]

        store.removeHouseholdMember(member)

        XCTAssertFalse(store.household.members.contains { $0.id == member.id })
        XCTAssertNil(store.memberPreferences[member.id])
        XCTAssertTrue(store.rules.isEmpty)
    }

    func testTheOwnerIsNeverRemoved() throws {
        let store = try makeStore()
        let owner = try XCTUnwrap(store.household.members.first { $0.role == .owner })
        store.removeHouseholdMember(owner)
        XCTAssertTrue(store.household.members.contains { $0.id == owner.id })
    }

    func testDeletingOneRuleLeavesTheOthers() throws {
        let store = try makeStore()
        let keep = PlanningRule(title: "Keep", constraint: .noRepeatWithin(weeks: 2))
        let drop = PlanningRule(title: "Drop", constraint: .maximumPrepTime(day: .weekdays, minutes: 30))
        store.rules = [keep, drop]

        store.deleteRule(drop)

        XCTAssertEqual(store.rules.map(\.id), [keep.id])
    }

    private func makeStore() throws -> AppStore {
        let name = "HouseholdHelperTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return AppStore(defaults: defaults, random: SeededRandomSource(seed: 19))
    }
}
