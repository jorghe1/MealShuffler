import XCTest
@testable import MealShuffler

final class EntitySyncFoundationTests: XCTestCase {

    func testHLCAdvancesMonotonicallyEvenIfWallClockMovesBackwards() {
        let device = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let earlier = Date(timeIntervalSince1970: 1_699_999_000)

        let c1 = HLC.initial(at: t1, deviceID: device)
        let c2 = c1.next(now: earlier, deviceID: device)
        let c3 = c2.next(now: earlier, deviceID: device)

        XCTAssertLessThan(c1, c2)
        XCTAssertLessThan(c2, c3)
        XCTAssertEqual(c2.wallMillis, c1.wallMillis)
        XCTAssertEqual(c2.counter, 1)
        XCTAssertEqual(c3.counter, 2)
    }

    func testHLCMergeSortsAfterBothLocalAndRemoteClocks() {
        let deviceA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let deviceB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let local = HLC(wallMillis: 1_000, counter: 3, deviceID: deviceA)
        let remote = HLC(wallMillis: 2_000, counter: 5, deviceID: deviceB)

        let merged = local.merged(with: remote, now: Date(timeIntervalSince1970: 0.5), deviceID: deviceA)
        XCTAssertGreaterThan(merged, local)
        XCTAssertGreaterThan(merged, remote)
        XCTAssertEqual(merged.wallMillis, 2_000)
        XCTAssertEqual(merged.counter, 6)
    }

    func testPlanDayUserOriginBeatsRolloverRegardlessOfClock() {
        let deviceA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let deviceB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let userMeal = UUID()
        let rolloverMeal = UUID()
        let key = SyncDayKey(rawValue: "2026-12-14")

        let local = SyncPlanDay(
            dayKey: key, weekday: .monday,
            mealID: userMeal, kind: .meal, servings: 4, portionScale: nil,
            freezerBatchID: nil, freezerConsumed: nil,
            isLocked: true, diners: 4, extraServings: 0, maximumPrepMinutes: nil,
            mode: .cook, leftoverSourceDay: nil, attendingMemberIDs: nil, cookMemberID: nil,
            origin: .user, recipeSnapshot: nil,
            meta: EntityMeta(modifiedAt: HLC(wallMillis: 1_000, counter: 0, deviceID: deviceA), modifiedBy: deviceA)
        )
        let remote = SyncPlanDay(
            dayKey: key, weekday: .monday,
            mealID: rolloverMeal, kind: .meal, servings: 4, portionScale: nil,
            freezerBatchID: nil, freezerConsumed: nil,
            isLocked: false, diners: 4, extraServings: 0, maximumPrepMinutes: nil,
            mode: .cook, leftoverSourceDay: nil, attendingMemberIDs: nil, cookMemberID: nil,
            origin: .rollover, recipeSnapshot: nil,
            meta: EntityMeta(modifiedAt: HLC(wallMillis: 9_000, counter: 0, deviceID: deviceB), modifiedBy: deviceB)
        )

        let merged = EntityMergePolicy.merge(local: local, remote: remote)
        XCTAssertEqual(merged.merged.mealID, userMeal)
        XCTAssertEqual(merged.merged.origin, .user)
        XCTAssertFalse(merged.protectedCookedDay)
    }

    func testPlanDayCookedGuardProtectsCookedDinnerAndMergesIndependentFields() {
        let deviceA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let deviceB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let cookedMeal = UUID()
        let remoteMeal = UUID()
        let cookB = UUID()
        let key = SyncDayKey(rawValue: "2026-12-15")

        let c1 = HLC(wallMillis: 1_000, counter: 0, deviceID: deviceA)
        let c2 = HLC(wallMillis: 2_000, counter: 0, deviceID: deviceB)

        let local = SyncPlanDay(
            dayKey: key, weekday: .tuesday,
            mealID: cookedMeal, kind: .meal, servings: 4, portionScale: nil,
            freezerBatchID: nil, freezerConsumed: nil,
            isLocked: false, diners: 4, extraServings: 0, maximumPrepMinutes: nil,
            mode: .cook, leftoverSourceDay: nil, attendingMemberIDs: nil, cookMemberID: nil,
            origin: .user, recipeSnapshot: nil,
            meta: EntityMeta(modifiedAt: c1, modifiedBy: deviceA)
        )
        var remoteMeta = EntityMeta(modifiedAt: c2, modifiedBy: deviceB)
        remoteMeta.touch(fields: [SyncPlanDay.dinnerUnitField, SyncPlanDay.cookField], clock: c2)
        let remote = SyncPlanDay(
            dayKey: key, weekday: .tuesday,
            mealID: remoteMeal, kind: .meal, servings: 6, portionScale: nil,
            freezerBatchID: nil, freezerConsumed: nil,
            isLocked: false, diners: 4, extraServings: 0, maximumPrepMinutes: nil,
            mode: .cook, leftoverSourceDay: nil, attendingMemberIDs: nil, cookMemberID: cookB,
            origin: .user, recipeSnapshot: nil,
            meta: remoteMeta
        )

        let result = EntityMergePolicy.merge(local: local, remote: remote, isLocallyCooked: true)
        XCTAssertTrue(result.protectedCookedDay)
        XCTAssertEqual(result.merged.mealID, cookedMeal)
        XCTAssertEqual(result.merged.cookMemberID, cookB, "Independent non-dinner field still merges")
    }

    func testShoppingMarkMergeIsCommutativeAndFieldLevel() {
        let deviceA = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let deviceB = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let cBase = HLC(wallMillis: 1_000, counter: 0, deviceID: deviceA)
        let cChecked = HLC(wallMillis: 2_000, counter: 0, deviceID: deviceA)
        let cStocked = HLC(wallMillis: 3_000, counter: 0, deviceID: deviceB)

        var metaA = EntityMeta(modifiedAt: cBase, modifiedBy: deviceA)
        metaA.touch(fields: [SyncShoppingMark.checkedField], clock: cChecked)
        let markA = SyncShoppingMark(periodID: "p1", groceryKey: "milk|l", checked: true, stocked: false, meta: metaA)

        var metaB = EntityMeta(modifiedAt: cBase, modifiedBy: deviceB)
        metaB.touch(fields: [SyncShoppingMark.stockedField], clock: cStocked)
        let markB = SyncShoppingMark(periodID: "p1", groceryKey: "milk|l", checked: false, stocked: true, meta: metaB)

        let ab = EntityMergePolicy.merge(local: markA, remote: markB)
        let ba = EntityMergePolicy.merge(local: markB, remote: markA)

        XCTAssertTrue(ab.checked)
        XCTAssertTrue(ab.stocked)
        XCTAssertEqual(ab.checked, ba.checked)
        XCTAssertEqual(ab.stocked, ba.stocked)
        XCTAssertEqual(ab.meta.fieldClocks, ba.meta.fieldClocks)
        XCTAssertEqual(EntityMergePolicy.merge(local: ab, remote: ab), ab)
    }

    func testFreezerUseLogComputesExactRemainingPortionsAcrossDevices() {
        let batchID = UUID()
        let devA = UUID()
        let devB = UUID()
        let u1 = SyncFreezerUse(id: UUID(), batchID: batchID, portions: 2, usedAt: Date(timeIntervalSince1970: 100), deviceID: devA)
        let u2 = SyncFreezerUse(id: UUID(), batchID: batchID, portions: 1, usedAt: Date(timeIntervalSince1970: 200), deviceID: devB)

        let merged = EntityMergePolicy.mergeFreezerUses([u1], [u1, u2])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(SyncFreezerUse.remainingPortions(initial: 4, uses: merged, batchID: batchID), 1)
    }

    @MainActor
    func testEntityExporterAndDeterministicRolloverProduceStableResults() throws {
        let suite = "EntitySyncFoundationTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let store = AppStore(defaults: defaults, random: SeededRandomSource(seed: 19))
        store.completeOnboarding()
        store.planNextWeek()

        let exported = EntityExporter.export(from: store.makeSnapshot())
        XCTAssertEqual(exported.householdID, store.household.id)
        XCTAssertEqual(exported.planDays.count, 14, "7 days for this week + 7 days for next week")

        let householdID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let weekStart = WeekAnchor.startOfCurrentWeek()
        let contexts = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, DayPlanContext(diners: 4)) })

        let first = DeterministicWeekRollover.generateWeek(
            householdID: householdID,
            weekStart: weekStart,
            preferredMeals: SampleMeals.all,
            allMeals: SampleMeals.all,
            rules: PlanningRule.starterRules(),
            contexts: contexts,
            taste: TasteProfile()
        )
        let second = DeterministicWeekRollover.generateWeek(
            householdID: householdID,
            weekStart: weekStart,
            preferredMeals: SampleMeals.all,
            allMeals: SampleMeals.all,
            rules: PlanningRule.starterRules(),
            contexts: contexts,
            taste: TasteProfile()
        )
        XCTAssertEqual(first.claim.seed, second.claim.seed)
        XCTAssertEqual(first.result.plan.meals.map(\.mealID), second.result.plan.meals.map(\.mealID))
    }
}
