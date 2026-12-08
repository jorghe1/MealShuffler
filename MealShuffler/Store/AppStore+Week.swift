import Foundation

/// Small helpers for the week screens that need nothing private from the store.
extension AppStore {
    /// Whether to offer "Take a picture of it?" now that this dish has been cooked, claiming
    /// the offer if so.
    ///
    /// Once per dish: a household that cooks the same taco every Friday was asked every
    /// Friday. Never for a dish that already has a picture of its own, taken here or imported
    /// with the recipe. Remembered on this phone only; asking again on another is harmless.
    func claimPhotoOffer(for meal: Meal) -> Bool {
        let current = self.meal(id: meal.id) ?? meal
        guard current.photoName == nil, current.heroImageURL == nil else { return false }
        let key = "photo-offered-" + meal.id.uuidString
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }

    /// The day immediately following `day` in the displayed week, or nil on the last day.
    func nextWeekday(after day: Weekday) -> Weekday? {
        let ordered = Weekday.ordered()
        guard let index = ordered.firstIndex(of: day), index + 1 < ordered.count else { return nil }
        return ordered[index + 1]
    }

    /// Whether `day` has a cooked dinner that can be doubled for leftovers the next day.
    func canCookDoubleForTomorrow(on day: Weekday, nextWeek: Bool = false) -> Bool {
        guard let tomorrow = nextWeekday(after: day) else { return false }
        let target: WeeklyPlan? = nextWeek ? nextWeekPlan : plan
        guard let targetPlan = target,
              let item = targetPlan[day], item.kind == .meal, item.mealID != nil else { return false }
        return nextWeek || (!isCompleted(on: day) && !isCompleted(on: tomorrow))
    }

    /// Resolves a fridge ingredient ("rømme", "spinat", "laks") into a matcher, preferring
    /// vocabulary-backed readings from the rule parser and falling back to plain ingredient text.
    func useUpMatcher(for raw: String) -> MealMatcher? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let reading = RuleSentenceParser.read(
            "use up \(trimmed)",
            meals: meals,
            customTags: customTagsInUse,
            members: household.members
        )
        if let matcher = reading.food?.matcher { return matcher }
        return .ingredient(trimmed)
    }

    /// Meals in the library that use the given fridge ingredient.
    func mealsUsingUp(_ raw: String) -> [Meal] {
        guard let matcher = useUpMatcher(for: raw) else { return [] }
        let context = matchContext
        return meals.filter { matcher.matches($0, context: context) }
    }

    /// Adds a preferred, one-week-only rule to use up an ingredient in the fridge.
    @discardableResult
    func addUseUpRule(for raw: String, nextWeek: Bool = false) -> RuleAdditionOutcome {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let matcher = useUpMatcher(for: trimmed) else {
            return .impossible(reason: L10n.string("Type an ingredient to use up."))
        }
        let targetWeek = nextWeek ? WeekAnchor.startOfNextWeek(after: plan.startDate) : plan.startDate
        var rule = PlanningRule(
            title: L10n.string("Use up %@", trimmed),
            strength: .preferred,
            constraint: .minimumPerWeek(matcher: matcher, count: 1)
        )
        rule.expiresAfter = targetWeek
        if nextWeek { rule.firstWeek = targetWeek }
        return addRule(rule)
    }
}
