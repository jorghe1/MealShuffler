import XCTest
@testable import MealShuffler

final class PlanningReliabilityTests: XCTestCase {
    func testSearchRepairsCompetitionForTheOnlyFastFishDinner() {
        let fast = meal("Fast fish", tags: [.fish])
        let slow = Meal(name: "Slow fish", subtitle: "", emoji: "", prepMinutes: 60, tags: [.fish], ingredients: [])
        let veg = meal("Vegetables", tags: [.vegetarian])
        let library = [fast, slow, veg]
        let rules = [
            PlanningRule(title: "Two fish", constraint: .minimumPerWeek(matcher: .tag(.fish), count: 2)),
            PlanningRule(title: "Tuesday veg", constraint: .requiredOn(day: .day(.tuesday), matcher: .tag(.vegetarian))),
            PlanningRule(title: "No repeat", constraint: .noRepeatWithin(weeks: 1)),
            PlanningRule(title: "Fast Monday", constraint: .maximumPrepTime(day: .day(.monday), minutes: 25)),
        ]
        for seed in UInt64(0)..<30 {
            let result = MealPlanGenerator(random: SeededRandomSource(seed: seed), orderedDays: [.wednesday, .tuesday, .monday]).generate(
                preferredMeals: library, allMeals: library, rules: rules,
                contexts: contexts(cooking: [.monday, .tuesday, .wednesday]))
            XCTAssertEqual(result.plan[.monday]?.mealID, fast.id)
            XCTAssertEqual(result.plan[.tuesday]?.mealID, veg.id)
            XCTAssertEqual(result.plan[.wednesday]?.mealID, slow.id)
            XCTAssertTrue(result.conflicts.isEmpty)
        }
    }

    func testExclusionsAlsoValidateLeftoverDinners() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "No fish Tuesday", constraint: .excludedOn(day: .day(.tuesday), matcher: .tag(.fish)))
        let plan = WeeklyPlan(meals: [
            PlannedMeal(day: .monday, mealID: fish.id, isLocked: true, servings: 8),
            PlannedMeal(day: .tuesday, mealID: fish.id, isLocked: true, servings: 4, kind: .leftovers(sourceDay: .monday))
        ])
        let conflicts = MealPlanGenerator(orderedDays: [.monday, .tuesday]).validate(plan: plan, allMeals: [fish], rules: [rule],
            contexts: [.monday: DayPlanContext(diners: 4, extraServings: 4), .tuesday: DayPlanContext(mode: .leftovers)],
            taste: .empty, context: .empty)
        XCTAssertTrue(conflicts.contains { $0.ruleID == rule.id })
    }

    private func meal(_ name: String, tags: Set<MealTag>) -> Meal {
        Meal(name: name, subtitle: "", emoji: "", prepMinutes: 20, tags: tags, ingredients: [])
    }

    private func contexts(cooking days: Set<Weekday>) -> [Weekday: DayPlanContext] {
        Dictionary(uniqueKeysWithValues: Weekday.allCases.map { day in
            (day, DayPlanContext(mode: days.contains(day) ? .cook : .away))
        })
    }

    func testNeverRuleCannotBeRelaxedWhenLibraryHasNoAlternative() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "Never fish", constraint: .maximumPerWeek(matcher: .tag(.fish), count: 0))
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1)).generate(
            preferredMeals: [fish], allMeals: [fish], rules: [rule])
        XCTAssertFalse(result.plan.meals.contains { $0.mealID == fish.id })
        XCTAssertFalse(result.conflicts.isEmpty)
    }

    func testRepeatRuleCannotBeRelaxedForSmallLibrary() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "No repeats", constraint: .noRepeatWithin(weeks: 1))
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1)).generate(
            preferredMeals: [fish], allMeals: [fish], rules: [rule])
        XCTAssertLessThanOrEqual(result.plan.meals.filter { $0.mealID == fish.id }.count, 1)
        XCTAssertFalse(result.conflicts.isEmpty)
    }

    func testConsecutiveRuleDoesNotBridgeAnAwayDay() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "Space fish", constraint: .notOnConsecutiveDays(matcher: .tag(.fish)))
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1), orderedDays: Weekday.allCases).generate(
            preferredMeals: [fish], allMeals: [fish], rules: [rule], contexts: contexts(cooking: [.monday, .wednesday]))
        XCTAssertEqual(result.plan[.monday]?.mealID, fish.id)
        XCTAssertEqual(result.plan[.wednesday]?.mealID, fish.id)
        XCTAssertFalse(result.conflicts.contains { $0.ruleID == rule.id })
    }

    /// A slow fish would settle the fish minimum too, but the time limit rules it out.
    func testInteractingMinimumsAreSatisfiedWithoutBreakingTimeLimits() {
        let fish = meal("Fish", tags: [.fish])
        let slowFish = Meal(name: "Slow fish", subtitle: "", emoji: "", prepMinutes: 60, tags: [.fish], ingredients: [])
        let veg = meal("Veg", tags: [.vegetarian])
        let library = [slowFish, fish, veg]
        let rules = [
            PlanningRule(title: "Fish", constraint: .minimumPerWeek(matcher: .tag(.fish), count: 1)),
            PlanningRule(title: "Veg", constraint: .minimumPerWeek(matcher: .tag(.vegetarian), count: 1)),
            PlanningRule(title: "Quick", constraint: .maximumPrepTime(day: .everyDay, minutes: 30)),
        ]
        for seed in UInt64(1)...10 {
            let result = MealPlanGenerator(random: SeededRandomSource(seed: seed)).generate(
                preferredMeals: library, allMeals: library, rules: rules,
                contexts: contexts(cooking: [.monday, .tuesday]))
            XCTAssertEqual(Set(result.plan.meals.compactMap(\.mealID)), [fish.id, veg.id])
            XCTAssertTrue(result.conflicts.isEmpty)
        }
    }

    // MARK: - The repair search

    /// Monday needs the one dish Tuesday may also take; when the greedy pass gives it to
    /// Tuesday, the search repairs the week. It must reach for the household's own shelf
    /// before a dinner outside it.
    func testTheRepairSearchPrefersTheHouseholdsOwnMeals() {
        let (first, kept, outside) = (meal("First fish", tags: [.fish]), meal("Kept fish", tags: [.fish]), meal("Other fish", tags: [.fish]))
        let rules = repairRules(monday: first)
        for seed in UInt64(0)..<20 {
            let result = MealPlanGenerator(random: SeededRandomSource(seed: seed), orderedDays: [.tuesday, .monday]).generate(
                preferredMeals: [first, kept], allMeals: [first, kept, outside], rules: rules,
                contexts: contexts(cooking: [.monday, .tuesday]))
            XCTAssertEqual(result.plan[.monday]?.mealID, first.id)
            XCTAssertEqual(result.plan[.tuesday]?.mealID, kept.id, "Seed \(seed) reached outside the household's meals")
        }
    }

    /// A swap never hands back the dinner that was just swapped away, in the search either.
    func testTheRepairSearchHonoursASwap() {
        let (first, kept, outside) = (meal("First fish", tags: [.fish]), meal("Kept fish", tags: [.fish]), meal("Other fish", tags: [.fish]))
        let rules = repairRules(monday: first)
        for seed in UInt64(0)..<20 {
            let result = MealPlanGenerator(random: SeededRandomSource(seed: seed), orderedDays: [.tuesday, .monday]).generate(
                preferredMeals: [first, kept], allMeals: [first, kept, outside], rules: rules,
                contexts: contexts(cooking: [.monday, .tuesday]), avoidingMealOnDay: [.tuesday: kept.id])
            XCTAssertEqual(result.plan[.monday]?.mealID, first.id)
            XCTAssertEqual(result.plan[.tuesday]?.mealID, outside.id, "Seed \(seed) handed the swapped dinner back")
        }
    }

    private func repairRules(monday dish: Meal) -> [PlanningRule] {
        [
            PlanningRule(title: "That fish on Monday", constraint: .requiredOn(day: .day(.monday), matcher: .exactMeal(dish.id))),
            PlanningRule(title: "Fish on Tuesday", constraint: .requiredOn(day: .day(.tuesday), matcher: .tag(.fish))),
            PlanningRule(title: "No repeats", constraint: .noRepeatWithin(weeks: 1)),
        ]
    }

    // MARK: - Conflicts that explain themselves

    func testARepeatNamesTheDayItHappensOn() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "No repeats", constraint: .noRepeatWithin(weeks: 1))
        let plan = WeeklyPlan(meals: [
            PlannedMeal(day: .monday, mealID: fish.id, isLocked: true),
            PlannedMeal(day: .tuesday, mealID: fish.id, isLocked: true)
        ])
        let conflicts = MealPlanGenerator(orderedDays: [.monday, .tuesday]).validate(
            plan: plan, allMeals: [fish], rules: [rule], contexts: [:], taste: .empty, context: .empty)
        let expected = L10n.string("“%@” cannot be satisfied on %@.", rule.summary(meals: [fish]), Weekday.tuesday.nameInSentence)
        XCTAssertEqual(conflicts.filter { $0.ruleID == rule.id }.map(\.message), [expected])
    }

    func testADayPlanRuleNamesTheDayItIsBrokenOn() {
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "Takeaway Friday", constraint: .dinnerMode(day: .day(.friday), mode: .takeaway))
        let plan = WeeklyPlan(meals: [PlannedMeal(day: .friday, mealID: fish.id, isLocked: true)])
        let conflicts = MealPlanGenerator(orderedDays: Weekday.allCases).validate(
            plan: plan, allMeals: [fish], rules: [rule], contexts: [:], taste: .empty, context: .empty)
        let expected = L10n.string("“%@” cannot be satisfied on %@.", rule.summary(meals: [fish]), Weekday.friday.nameInSentence)
        XCTAssertTrue(conflicts.contains { $0.ruleID == rule.id && $0.message == expected })
    }

    /// A day emptied by one rule says which.
    func testAnEmptyDayNamesTheOneRuleThatEmptiedIt() {
        let slow = Meal(name: "Slow", subtitle: "", emoji: "", prepMinutes: 60, tags: [.meat], ingredients: [])
        let rule = PlanningRule(title: "Quick Monday", constraint: .maximumPrepTime(day: .day(.monday), minutes: 30))
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1), orderedDays: Weekday.allCases).generate(
            preferredMeals: [slow], allMeals: [slow], rules: [rule], contexts: contexts(cooking: [.monday]))
        let expected = L10n.string("No plan was found for %@: no dinner fits “%@”.", Weekday.monday.nameInSentence, rule.summary(meals: [slow]))
        XCTAssertTrue(result.conflicts.contains { $0.ruleID == rule.id && $0.message == expected })
    }

    /// An unknown cooking time never satisfies a time limit, so a locked one is flagged.
    func testAnUnknownCookingTimeBreaksATimeLimit() {
        let unknown = Meal(name: "Unknown", subtitle: "", emoji: "", prepMinutes: 0, tags: [.meat], ingredients: [])
        let rule = PlanningRule(title: "Quick", constraint: .maximumPrepTime(day: .everyDay, minutes: 30))
        let plan = WeeklyPlan(meals: [PlannedMeal(day: .monday, mealID: unknown.id, isLocked: true)])
        let generator = MealPlanGenerator(orderedDays: [.monday])
        let byRule = generator.validate(plan: plan, allMeals: [unknown], rules: [rule], contexts: [:], taste: .empty, context: .empty)
        XCTAssertTrue(byRule.contains { $0.ruleID == rule.id })
        let byDay = generator.validate(plan: plan, allMeals: [unknown], rules: [],
                                       contexts: [.monday: DayPlanContext(maximumPrepMinutes: 30)], taste: .empty, context: .empty)
        XCTAssertFalse(byDay.isEmpty)
    }

    /// The shortage found while laying out the week is the message the household sees: it
    /// says how many servings are made and how many are needed.
    func testALeftoversShortageExplainsItself() {
        let soup = meal("Soup", tags: [.soup])
        var days = contexts(cooking: [.monday])
        days[.monday] = DayPlanContext(diners: 4, extraServings: 0)
        days[.tuesday] = DayPlanContext(diners: 4, mode: .leftovers, leftoverSourceDay: .monday)
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1), orderedDays: Weekday.allCases).generate(
            preferredMeals: [soup], allMeals: [soup], rules: [], contexts: days)
        let specific = L10n.string("%ld extra servings are made on %@, but %ld people will eat leftovers on %@.",
                                   0, Weekday.monday.nameInSentence, 4, Weekday.tuesday.nameInSentence)
        XCTAssertTrue(result.conflicts.contains { $0.message == specific })
        XCTAssertFalse(result.conflicts.contains { $0.message == L10n.string("Not enough leftovers for %@.", Weekday.tuesday.nameInSentence) },
                       "Said once, not twice")
    }

    func testLeftoversWithNothingBeforeThemSaySo() {
        var days = contexts(cooking: [])
        days[.monday] = DayPlanContext(diners: 4, mode: .leftovers)
        let soup = meal("Soup", tags: [.soup])
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1), orderedDays: Weekday.allCases).generate(
            preferredMeals: [soup], allMeals: [soup], rules: [], contexts: days)
        let specific = L10n.string("%@ is set to leftovers, but no earlier dinner can be used.", Weekday.monday.name)
        XCTAssertTrue(result.conflicts.contains { $0.message == specific })
    }

    /// A "bring it back" preference that is not due changes nothing at all.
    func testAPreferredRecurrenceThatIsNotDueLeavesTheWeekAlone() throws {
        let meals = SampleMeals.all
        let soup = try XCTUnwrap(meals.first { $0.tags.contains(.soup) })
        let rule = PlanningRule(title: "Soup now and then", strength: .preferred,
                                constraint: .requiredEvery(weeks: 3, matcher: .tag(.soup)))
        let taste = TasteProfile(weeksSinceLastPlanned: [soup.id: 1])
        for seed in UInt64(0)..<10 {
            let with = MealPlanGenerator(random: SeededRandomSource(seed: seed)).generate(
                preferredMeals: meals, allMeals: meals, rules: [rule], taste: taste)
            let without = MealPlanGenerator(random: SeededRandomSource(seed: seed)).generate(
                preferredMeals: meals, allMeals: meals, rules: [], taste: taste)
            XCTAssertEqual(with.plan, without.plan, "Seed \(seed) leaned towards a recurrence that is not due")
        }
    }

    func testTwoLeftoverDaysCannotSpendTheSamePortions() {
        let soup = meal("Soup", tags: [.soup])
        var days = contexts(cooking: [.monday])
        days[.monday] = DayPlanContext(diners: 4, extraServings: 4)
        days[.tuesday] = DayPlanContext(diners: 4, mode: .leftovers, leftoverSourceDay: .monday)
        days[.wednesday] = DayPlanContext(diners: 4, mode: .leftovers, leftoverSourceDay: .monday)
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1), orderedDays: Weekday.allCases).generate(
            preferredMeals: [soup], allMeals: [soup], rules: [], contexts: days)
        XCTAssertFalse(result.conflicts.isEmpty)
    }

    func testAttendanceLimitsPersonalExclusions() {
        let member = UUID()
        let fish = meal("Fish", tags: [.fish])
        let rule = PlanningRule(title: "Personal taste", constraint: .excludedOn(day: .everyDay, matcher: .dislikedBy(memberID: member)))
        let context = MealMatcher.MatchContext(dislikes: [member: [fish.id]], attendance: [.monday: []])
        let result = MealPlanGenerator(random: SeededRandomSource(seed: 1)).generate(
            preferredMeals: [fish], allMeals: [fish], rules: [rule], contexts: contexts(cooking: [.monday]), matchContext: context)
        XCTAssertEqual(result.plan[.monday]?.mealID, fish.id)
    }

    func testAlternatingWeekAndCustomDaysRoundTrip() throws {
        var rule = PlanningRule(title: "Shift", constraint: .dinnerMode(day: .selected([.tuesday, .wednesday]), mode: .away))
        rule.firstWeek = WeekAnchor.startOfCurrentWeek()
        rule.repeatEveryWeeks = 2
        let next = WeekAnchor.startOfNextWeek(after: rule.firstWeek!)
        XCTAssertTrue(rule.isActive(inWeek: rule.firstWeek!))
        XCTAssertFalse(rule.isActive(inWeek: next))
        XCTAssertTrue(rule.isActive(inWeek: WeekAnchor.startOfNextWeek(after: next)))
        XCTAssertEqual(try JSONDecoder().decode(PlanningRule.self, from: JSONEncoder().encode(rule)), rule)
    }
    func testIngredientBansIncludeCookedLeftoverAndFreezerServings() {
        let dish = Meal(name: "Peanut stew", subtitle: "", emoji: "", prepMinutes: 20, tags: [],
                        ingredients: [Ingredient(name: "Peanuts", quantity: 100, unit: "g", aisle: .pantry)])
        let batch = FreezerBatch(recipe: dish, portions: 4, label: "Stew")
        for constraint: RuleConstraint in [.maximumPerWeek(matcher: .ingredient("peanut"), count: 0),
                                           .excludedOn(day: .everyDay, matcher: .ingredient("peanut"))] {
            let rule = PlanningRule(title: "No peanuts", constraint: constraint)
            var frozen = PlannedMeal(day: .wednesday, mealID: dish.id, isLocked: true, kind: .leftovers(sourceDay: .monday))
            frozen.freezerBatch = batch
            let plan = WeeklyPlan(meals: [
                PlannedMeal(day: .monday, mealID: dish.id, isLocked: true, servings: 8),
                PlannedMeal(day: .tuesday, mealID: dish.id, isLocked: true, kind: .leftovers(sourceDay: .monday)), frozen
            ])
            let generator = MealPlanGenerator(orderedDays: [.monday, .tuesday, .wednesday])
            let conflicts = generator.validate(plan: plan, allMeals: [dish], rules: [rule], contexts: [:], taste: .empty, context: .empty)
            XCTAssertEqual(conflicts.filter { $0.ruleID == rule.id }.count, 3)
            let frozenOnly = WeeklyPlan(meals: [frozen])
            let withoutLibrary = generator.validate(plan: frozenOnly, allMeals: [], rules: [rule], contexts: [:], taste: .empty, context: .empty)
            XCTAssertTrue(withoutLibrary.contains { $0.ruleID == rule.id })
        }
    }

}
