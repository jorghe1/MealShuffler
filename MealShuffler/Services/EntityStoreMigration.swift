import Foundation

/// Converts a single-blob `AppStateSnapshot` into ADR 0001's date-keyed `EntitySnapshot`,
/// preserving tombstones, archived recipe snapshots, shopping sessions and freezer batches.
enum EntityExporter {
    static func export(
        from snapshot: AppStateSnapshot,
        deviceID: UUID = DeviceIdentity.current,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> EntitySnapshot {
        let baseClock = HLC.initial(at: now, deviceID: deviceID)
        let meta = EntityMeta(createdAt: now, modifiedAt: baseClock, modifiedBy: deviceID)

        var planDaysByKey: [SyncDayKey: SyncPlanDay] = [:]

        // 1. Archived weeks first (past days with recipe snapshots)
        for archived in snapshot.archivedWeeks {
            let snapshots = Dictionary(
                (archived.recipeSnapshots ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for item in archived.plan.meals {
                let date = archived.plan.date(for: item.day, calendar: calendar)
                let key = SyncDayKey.from(date: date, calendar: calendar)
                planDaysByKey[key] = makePlanDay(
                    item: item,
                    date: date,
                    key: key,
                    context: DayPlanContext(diners: max(item.servings, 1)),
                    cookMemberID: snapshot.tools.cookMemberID(on: date, legacy: nil, calendar: calendar),
                    recipeSnapshot: item.mealID.flatMap { snapshots[$0] },
                    origin: .user,
                    meta: meta
                )
            }
        }

        // 2. Current week
        for item in snapshot.plan.meals {
            let date = snapshot.plan.date(for: item.day, calendar: calendar)
            let key = SyncDayKey.from(date: date, calendar: calendar)
            let context = snapshot.dayContexts[item.day] ?? DayPlanContext(diners: snapshot.householdSize)
            planDaysByKey[key] = makePlanDay(
                item: item,
                date: date,
                key: key,
                context: context,
                cookMemberID: snapshot.tools.cookMemberID(on: date, legacy: context.cookMemberID, calendar: calendar),
                recipeSnapshot: nil,
                origin: item.isLocked ? .user : .rollover,
                meta: meta
            )
        }

        // 3. Prepared next week (always `.user` origin so rollover preserves it)
        if let nextPlan = snapshot.nextWeekPlan {
            for item in nextPlan.meals {
                let date = nextPlan.date(for: item.day, calendar: calendar)
                let key = SyncDayKey.from(date: date, calendar: calendar)
                let context = snapshot.nextWeekContexts[item.day] ?? DayPlanContext(diners: snapshot.householdSize)
                planDaysByKey[key] = makePlanDay(
                    item: item,
                    date: date,
                    key: key,
                    context: context,
                    cookMemberID: snapshot.tools.cookMemberID(on: date, legacy: context.cookMemberID, calendar: calendar),
                    recipeSnapshot: nil,
                    origin: .user,
                    meta: meta
                )
            }
        }

        let currentStart = snapshot.tools.shoppingStart ?? snapshot.plan.startDate
        let currentEnd = snapshot.tools.shoppingEnd
            ?? calendar.date(byAdding: .day, value: 6, to: snapshot.plan.startDate)
            ?? snapshot.plan.startDate
        let currentPeriodID = "\(Int(currentStart.timeIntervalSince1970))-\(Int(currentEnd.timeIntervalSince1970))"

        var marks: [SyncShoppingMark] = []
        let allCurrentKeys = snapshot.checkedGroceryIDs.union(snapshot.stockedGroceryIDs).sorted()
        for key in allCurrentKeys {
            marks.append(SyncShoppingMark(
                periodID: currentPeriodID,
                groceryKey: key,
                checked: snapshot.checkedGroceryIDs.contains(key),
                stocked: snapshot.stockedGroceryIDs.contains(key),
                meta: meta
            ))
        }

        let favorites = snapshot.favoriteMealIDs.sorted { $0.uuidString < $1.uuidString }.map {
            SyncFlagRecord(id: "fav-\($0.uuidString)", isOn: true, meta: meta)
        }
        let staples = snapshot.pantryStaples.sorted().map {
            SyncFlagRecord(id: "staple-\($0)", isOn: true, meta: meta)
        }

        return EntitySnapshot(
            householdID: snapshot.household.id,
            householdName: snapshot.household.name,
            householdSize: snapshot.householdSize,
            weekStartsOn: calendar.firstWeekday,
            timeZoneID: calendar.timeZone.identifier,
            members: snapshot.household.members,
            meals: snapshot.customMeals,
            rules: snapshot.rules,
            planDays: planDaysByKey.values.sorted { $0.dayKey < $1.dayKey },
            weekClaims: [],
            shoppingMarks: marks,
            favorites: favorites,
            staples: staples,
            freezerBatches: snapshot.tools.freezer,
            freezerUses: [],
            feedbackEvents: snapshot.feedbackEvents
        )
    }

    private static func makePlanDay(
        item: PlannedMeal,
        date: Date,
        key: SyncDayKey,
        context: DayPlanContext,
        cookMemberID: UUID?,
        recipeSnapshot: Meal?,
        origin: SyncPlanOrigin,
        meta: EntityMeta
    ) -> SyncPlanDay {
        SyncPlanDay(
            dayKey: key,
            weekday: item.day,
            mealID: item.mealID,
            kind: item.kind,
            servings: item.servings,
            portionScale: item.portionScale,
            freezerBatchID: item.freezerBatch?.id ?? context.freezerBatchID,
            freezerConsumed: item.freezerConsumed,
            isLocked: item.isLocked,
            diners: context.diners,
            extraServings: context.extraServings,
            maximumPrepMinutes: context.maximumPrepMinutes,
            mode: context.mode,
            leftoverSourceDay: context.leftoverSourceDay,
            attendingMemberIDs: context.attendingMemberIDs,
            cookMemberID: cookMemberID,
            origin: origin,
            recipeSnapshot: recipeSnapshot,
            meta: meta
        )
    }
}

/// Deterministic, offline-safe week rollover (ADR 0001 §5).
///
/// Uses a cross-platform FNV-1a 64-bit seed derived from `(householdID, weekStartKey)` and
/// `SeededRandomSource` (SplitMix64), excluding per-device calendar busy evenings, so two
/// offline phones rolling over on Monday produce the same week.
enum DeterministicWeekRollover {
    static let currentGeneratorVersion = 1

    /// Stable 64-bit FNV-1a hash — identical across launches, devices and OS versions.
    static func seed(householdID: UUID, weekStartKey: SyncDayKey) -> UInt64 {
        let input = "\(householdID.uuidString.lowercased())|\(weekStartKey.rawValue)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash == 0 ? 1 : hash
    }

    static func generateWeek(
        householdID: UUID,
        weekStart: Date,
        preferredMeals: [Meal],
        allMeals: [Meal],
        rules: [PlanningRule],
        contexts: [Weekday: DayPlanContext],
        taste: TasteProfile,
        existingPlan: WeeklyPlan? = nil,
        matchContext: MealMatcher.MatchContext = .empty,
        deviceID: UUID = DeviceIdentity.current,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (claim: SyncWeekClaim, result: GenerationResult) {
        let weekKey = SyncDayKey.from(date: weekStart, calendar: calendar)
        let weekSeed = seed(householdID: householdID, weekStartKey: weekKey)
        let generator = MealPlanGenerator(
            random: SeededRandomSource(seed: weekSeed),
            orderedDays: Weekday.allCases
        )
        let result = generator.generate(
            preferredMeals: preferredMeals,
            allMeals: allMeals,
            rules: rules,
            contexts: contexts,
            taste: taste,
            existingPlan: existingPlan ?? WeeklyPlan(startDate: weekStart, meals: []),
            matchContext: matchContext
        )
        let clock = HLC.initial(at: now, deviceID: deviceID)
        let claim = SyncWeekClaim(
            weekStartKey: weekKey,
            generatorVersion: currentGeneratorVersion,
            seed: weekSeed,
            rolledBy: deviceID,
            meta: EntityMeta(createdAt: now, modifiedAt: clock, modifiedBy: deviceID)
        )
        return (claim: claim, result: result)
    }
}
