import Foundation
import Observation

/// The single write funnel for the app's state.
///
/// `@Observable` rather than `ObservableObject`: a view now redraws when a property it read
/// changes, not when any of 34 published properties does. Ticking a grocery item no longer
/// re-renders the week. Caches and bookkeeping are `@ObservationIgnored`, both because no
/// view reads them and because `meals` fills its cache while a view is reading it.
@MainActor
@Observable
final class AppStore {
    var hasCompletedOnboarding: Bool { didSet { save() } }
    var memberPreferences: [UUID: [UUID: MealPreference]] { didSet { save() } }
    var rules: [PlanningRule] { didSet { planningRevision += 1; save() } }
    var plan: WeeklyPlan { didSet { planningRevision += 1; groceryCache = nil; save() } }
    var conflicts: [PlanConflict] = []
    var checkedGroceryIDs: Set<String> { didSet { save() } }
    /// Items the household already has in. Kept apart from `checkedGroceryIDs` because
    /// "we own this" and "I picked this up just now" are different facts with different
    /// lifetimes -- one survives the shop, the other is the shop.
    var stockedGroceryIDs: Set<String> { didSet { save() } }
    var manualGroceryItems: [ManualGroceryItem] { didSet { groceryCache = nil; save() } }
    /// Things the household always has in: salt, oil, rice.
    ///
    /// Distinct from `stockedGroceryIDs`, which is "we happen to have this right now" and is
    /// meant to be put back. A staple is a standing fact, so it never reaches the list at all.
    var pantryStaples: Set<String> { didSet { save() } }
    /// The order aisles appear in the shopping list.
    ///
    /// A fixed order is wrong in every shop but one, and the walk through a supermarket is
    /// the whole reason the list is grouped at all.
    var aisleOrder: [GroceryAisle] { didSet { save() } }
    var customMeals: [Meal] { didSet { mealsCache = nil; groceryCache = nil; save() } }
    var favoriteMealIDs: Set<UUID> { didSet { save() } }
    var dayContexts: [Weekday: DayPlanContext] { didSet { planningRevision += 1; save() } }
    var feedbackEvents: [MealFeedbackEvent] { didSet { save() } }
    var householdSize: Int { didSet { save(); updateAddress() } }
    var household: Household { didSet { save(); updateAddress() } }
    var archivedWeeks: [ArchivedWeek] { didSet { groceryCache = nil; save() } }
    var nextWeekPlan: WeeklyPlan? { didSet { planningRevision += 1; groceryCache = nil; save() } }
    var dinnerReminderEnabled: Bool { didSet { save() } }
    var dinnerReminderHour: Int { didSet { save() } }
    /// A second, earlier nudge timed off the recipe's own prep time.
    var prepLeadReminderEnabled: Bool { didSet { save() } }
    var groceryReminderEnabled: Bool { didSet { save() } }
    var groceryReminderWeekday: Weekday { didSet { save() } }
    var groceryReminderHour: Int { didSet { save() } }
    var inviteNotice: String?
    /// Rules or recipes another household sent by link, waiting to be looked at.
    var incomingShare: IncomingShare?
    /// Recipes shared in from other apps, waiting to be turned into meals.
    var pendingCaptures: [CapturedRecipe] = []
    var persistenceError: String?
    var actionNotice: String?
    /// A short confirmation that fades on its own, for something that went as asked. An
    /// `actionNotice` is an alert to dismiss, which is right for a problem and too heavy for
    /// "Taco is planned for Thursday".
    var confirmation: String?
    private(set) var isGenerating = false
    /// Bumped by changes a background shuffle could overwrite: the plans, their day settings
    /// and the rules. Not by every save -- a grocery tick, a reminder toggle or an iCloud poll
    /// during a shuffle used to throw the shuffled week away, so the reels spun and landed on
    /// the week that was already there.
    @ObservationIgnored private var planningRevision = 0
    var nextWeekConflicts: [PlanConflict] = []
    var nextWeekContexts: [Weekday: DayPlanContext] = [:] { didSet { planningRevision += 1; save() } }
    var householdTools = HouseholdTools() { didSet { groceryCache = nil; save() } }
    @ObservationIgnored private var shoppingAmounts: [String: Double] = [:]
    /// Derived lists, rebuilt only when what they are built from changes. `meals` was
    /// resolved on every read (94 reads in the store alone) and the shopping list rebuilt
    /// about ten times for each render of the shopping screen.
    @ObservationIgnored private var mealsCache: [Meal]?
    @ObservationIgnored private var groceryCache: [GroceryItem]?
    /// Where state is written, one write at a time, so a background write can never land
    /// after a newer synchronous one.
    private let writeQueue = DispatchQueue(label: "no.mealshuffler.state-writes", qos: .utility)
    /// Evenings the calendar says are busy. Replaceable in tests.
    @ObservationIgnored var busyEvenings: any BusyEveningProviding = CalendarBusyEvenings()
    @ObservationIgnored private var reminderTask: Task<Void, Never>?

    /// The plan as it stood before the last change, so the signature action is reversible.
    ///
    /// Shuffle threw the previous week away with nothing to put it back, which is a hard
    /// thing to ship in an app named after shuffling. Session-only on purpose: an undo the
    /// user last saw a week ago is not an undo.
    private var undoCheckpoint: PlanCheckpoint?

    private struct PlanCheckpoint {
        let plan: WeeklyPlan
        let contexts: [Weekday: DayPlanContext]
        let feedbackEvents: [MealFeedbackEvent]
        let nextWeekPlan: WeeklyPlan?
        let nextWeekContexts: [Weekday: DayPlanContext]
        let freezer: [FreezerBatch]
        let label: String
    }

    private let generator: MealPlanGenerator
    @ObservationIgnored private var isRestoring = true
    private let repository: any AppStateRepository
    private let widgetRefresher: any WidgetRefreshing
    private let reminderService: any ReminderScheduling
    /// Hash of everything the widget and the notification schedule are derived from, so a
    /// grocery tick does not reschedule seven notifications.
    @ObservationIgnored private var lastBackgroundSignature: Int?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    /// Where the widget summary is written. The App Group in the app; a test's own suite in
    /// tests, which wrote into the real shared defaults before.
    private let widgetSummaryDefaults: UserDefaults
    /// Counts changes asked to be saved, and the newest of them a write has carried, so a
    /// flush with nothing new to write does not rewrite the whole state. Every move to the
    /// background and every `.inactive` flushed, changed or not.
    @ObservationIgnored private var saveRequests = 0
    @ObservationIgnored private var savedRequests = 0
    private var hasUnsavedChanges: Bool { saveRequests != savedRequests }
    private static let feedbackRetentionDays = 400
    private static let feedbackEventLimit = 2_000
    private static let archiveLimit = 26

    /// Custom meals that have not been deleted. Tombstones stay in `customMeals` so a future
    /// sync can tell "deleted here" apart from "never existed here".
    var activeCustomMeals: [Meal] { customMeals.filter { !$0.isDeleted } }
    var deletedRecipes: [Meal] { customMeals.filter(\.isDeleted) }

    /// Built-ins, with any customised version substituted in, followed by the user's own.
    ///
    /// Resolution lives in `MealCatalog` so the widget resolves the library identically.
    var meals: [Meal] {
        // Read the tracked source even on a cache hit. The cache itself is not observed, so a
        // view that only ever saw it warm registered no dependency and never learned that
        // recipes were imported, merged or restored.
        let custom = customMeals
        if let mealsCache { return mealsCache }
        let resolved = MealCatalog.resolve(custom: custom)
        mealsCache = resolved
        return resolved
    }

    /// Test seam: a disposable defaults suite instead of the shared container.
    ///
    /// Everything stays inside the test: the widget and the reminders are recorded rather
    /// than reloaded and scheduled, and the widget summary goes to the same suite. Such a
    /// store used to reload real widgets, ask for notification permission and write the
    /// summary into the App Group the installed app reads.
    convenience init(defaults: UserDefaults, random: RandomSource = SystemRandomSource()) {
        self.init(
            repository: UserDefaultsStateRepository(defaults: defaults),
            random: random,
            widgetRefresher: RecordingWidgetRefresher(),
            reminderService: RecordingReminderScheduler(authorized: false),
            widgetSummaryDefaults: defaults
        )
    }

    convenience init(random: RandomSource = SystemRandomSource()) {
        self.init(repository: FileStateRepository.live(), random: random)
    }

    init(
        repository: any AppStateRepository,
        random: RandomSource = SystemRandomSource(),
        widgetRefresher: any WidgetRefreshing = WidgetKitRefresher(),
        reminderService: any ReminderScheduling = DinnerReminderService(),
        widgetSummaryDefaults: UserDefaults = AppGroup.defaults
    ) {
        self.repository = repository
        self.widgetRefresher = widgetRefresher
        self.reminderService = reminderService
        self.widgetSummaryDefaults = widgetSummaryDefaults
        generator = MealPlanGenerator(random: random)
        var startedEmpty = false
        if let state = repository.load() {
            hasCompletedOnboarding = state.hasCompletedOnboarding
            memberPreferences = state.memberPreferences
            rules = state.rules
            plan = state.plan
            checkedGroceryIDs = state.checkedGroceryIDs
            stockedGroceryIDs = state.stockedGroceryIDs
            manualGroceryItems = state.manualGroceryItems
            pantryStaples = state.pantryStaples
            aisleOrder = AppStore.completeAisleOrder(state.aisleOrder)
            customMeals = state.customMeals
            favoriteMealIDs = state.favoriteMealIDs
            dayContexts = state.dayContexts
            feedbackEvents = AppStore.prunedFeedback(state.feedbackEvents)
            householdSize = state.householdSize
            household = state.household
            archivedWeeks = state.archivedWeeks
            nextWeekPlan = state.nextWeekPlan
            nextWeekContexts = state.nextWeekContexts
            householdTools = state.tools
            dinnerReminderEnabled = state.dinnerReminderEnabled
            dinnerReminderHour = state.dinnerReminderHour
            prepLeadReminderEnabled = state.prepLeadReminderEnabled
            groceryReminderEnabled = state.groceryReminderEnabled
            groceryReminderWeekday = state.groceryReminderWeekday
            groceryReminderHour = state.groceryReminderHour
        } else {
            hasCompletedOnboarding = false
            memberPreferences = [:]
            rules = PlanningRule.starterRules()
            plan = .empty
            checkedGroceryIDs = []
            stockedGroceryIDs = []
            manualGroceryItems = []
            pantryStaples = []
            aisleOrder = GroceryAisle.allCases
            customMeals = []
            favoriteMealIDs = []
            dayContexts = [:]
            feedbackEvents = []
            householdSize = 4
            household = Household()
            archivedWeeks = []
            nextWeekPlan = nil
            dinnerReminderEnabled = false
            dinnerReminderHour = 16
            prepLeadReminderEnabled = false
            groceryReminderEnabled = false
            groceryReminderWeekday = .saturday
            groceryReminderHour = 10
            startedEmpty = true
        }
        let memberIDs = Set(household.members.map(\.id))
        memberPreferences = memberPreferences.filter { memberIDs.contains($0.key) }
        rules.removeAll { rule in if case .dislikedBy(let id)? = rule.constraint.matcher { return !memberIDs.contains(id) }; return false }
        isRestoring = false
        seedFirstCookedIfNeeded()
        persistenceError = repository.recoveryNotice
        // Nothing readable on disk, or a household read from a backup copy: what is in memory
        // is not what the state file holds, so the first flush writes it.
        if startedEmpty || persistenceError != nil { saveRequests += 1 }
        shoppingAmounts = Dictionary(builtGroceryItems
            .map { ($0.id, $0.quantity) }, uniquingKeysWith: +)
        inviteNotice = nil
        updateAddress()
        pendingCaptures = RecipeInbox.all()
        rollOverIfNeeded()
        refreshConflicts()
        // A rollover at launch changed the saved week. Write it before the widget is told to
        // reload, because the widget reads the file: reloading first showed the old week, and
        // the write that followed matched the recorded signature and skipped the reload.
        if pendingSave != nil { flushPendingWrites() }
        // Unconditional: permission may have been granted in Settings.app since the last
        // launch, in which case nothing has changed here but nothing is scheduled either.
        refreshBackgroundSurfaces(force: true)
    }

    // MARK: - First cooked

    /// Remembers the earliest day each dish was cooked, which the feedback log cannot: it
    /// keeps 400 days, so a dish cooked every year looked new again once its first year had
    /// been pruned.
    private func noteFirstCooked(_ events: [MealFeedbackEvent]) {
        var dates = householdTools.firstCookedDates ?? [:]
        for event in events where event.kind == .cooked {
            let date = event.plannedDate ?? event.timestamp
            if let existing = dates[event.mealID], existing <= date { continue }
            dates[event.mealID] = date
        }
        if dates != householdTools.firstCookedDates { householdTools.firstCookedDates = dates }
    }

    /// Fills the map once from the history still kept, for a household saved before it existed.
    private func seedFirstCookedIfNeeded() {
        guard householdTools.firstCookedDates == nil, feedbackEvents.contains(where: { $0.kind == .cooked }) else { return }
        noteFirstCooked(feedbackEvents)
    }

    // MARK: - Week rollover

    /// Picks up anything the share extension left behind. Called when the app becomes
    /// active, because that is the only moment the extension's work becomes visible.
    func refreshPendingCaptures() {
        let waiting = RecipeInbox.all()
        if waiting.map(\.id) != pendingCaptures.map(\.id) { pendingCaptures = waiting }
    }

    func discardCapture(_ capture: CapturedRecipe) {
        RecipeInbox.remove(capture.id)
        pendingCaptures.removeAll { $0.id == capture.id }
    }

    /// Moves the calendar on. A finished week is archived, next week's plan is promoted if one
    /// was prepared, and otherwise the current plan is re-anchored so it stops claiming to be
    /// a week that has already passed.
    func rollOverIfNeeded(now: Date = .now, calendar: Calendar = .current) {
        let currentWeekStart = WeekAnchor.startOfWeek(containing: now, calendar: calendar)
        // The stored week is an instant: midnight Monday where it was planned. Flying west
        // makes local midnight Monday a later instant, which read as a new week and archived
        // and reshuffled the plan mid-week. A few hours either way is the same week, moved
        // to this time zone's calendar.
        if WeekAnchor.isSameWeek(plan.startDate, currentWeekStart) {
            if plan.startDate != currentWeekStart { reanchor(to: currentWeekStart, calendar: calendar) }
            return
        }
        guard plan.startDate < currentWeekStart else { return }
        // What was typed in by hand and not yet bought is still to buy: "batteries" does not
        // stop being needed because Monday came. The plan's own items follow the new week.
        let unboughtManualItems = manualGroceryItems.filter { !checkedGroceryIDs.contains($0.groceryID) }
        householdTools.shoppingSessions[shoppingPeriodID] = ShoppingSession(checked: checkedGroceryIDs, stocked: stockedGroceryIDs, manual: manualGroceryItems, amounts: shoppingAmounts)
        let wasDefaultPeriod = householdTools.shoppingStart == nil || shoppingEnd < currentWeekStart
        if wasDefaultPeriod { householdTools.shoppingStart = nil; householdTools.shoppingEnd = nil }

        if !plan.meals.isEmpty {
            archivedWeeks = Array((archivedWeeks + [ArchivedWeek(plan: plan, recipes: meals)])
                .sorted { $0.startDate > $1.startDate }
                .prefix(AppStore.archiveLimit))
        }

        // The same tolerance as the current week above. An exact match threw a prepared week
        // away, hand-picked dinners and all, when the time zone had changed since it was made.
        if let prepared = nextWeekPlan, WeekAnchor.isSameWeek(prepared.startDate, currentWeekStart) {
            dayContexts = nextWeekContexts
            nextWeekContexts = [:]
            plan = prepared.anchored(to: currentWeekStart)
            nextWeekPlan = nil
        } else {
            nextWeekContexts = [:]
            nextWeekPlan = nil
            dayContexts = [:]
            plan = WeeklyPlan(startDate: currentWeekStart, meals: [])
            if hasCompletedOnboarding { shuffleAll() }
        }
        // A week that has already turned cannot be undone back into.
        undoCheckpoint = nil
        if wasDefaultPeriod {
            let session = householdTools.shoppingSessions[shoppingPeriodID] ?? ShoppingSession()
            checkedGroceryIDs = session.checked; stockedGroceryIDs = session.stocked
            let present = Set(session.manual.map(\.id))
            manualGroceryItems = session.manual + unboughtManualItems.filter { !present.contains($0.id) }
        }
        pruneShoppingSessions(now: now, calendar: calendar)
        pruneCooks(before: currentWeekStart, calendar: calendar)
        refreshConflicts()
    }

    /// Cook assignments are kept by date, so they need no moving when the week turns, only
    /// clearing out once they are a fortnight old.
    private func pruneCooks(before weekStart: Date, calendar: Calendar) {
        guard let cooks = householdTools.cooks,
              let cutoffDate = calendar.date(byAdding: .day, value: -14, to: weekStart) else { return }
        // yyyy-MM-dd stamps sort as text in date order.
        let cutoff = WidgetSummary.stamp(for: cutoffDate, calendar: calendar)
        let kept = cooks.filter { $0.key >= cutoff }
        if kept.count != cooks.count { householdTools.cooks = kept }
    }

    /// The same week, on this time zone's calendar.
    private func reanchor(to weekStart: Date, calendar: Calendar) {
        plan = plan.anchored(to: weekStart)
        if let next = nextWeekPlan {
            nextWeekPlan = next.anchored(to: WeekAnchor.startOfNextWeek(after: weekStart, calendar: calendar))
        }
    }

    // MARK: - Next week

    /// Builds a plan for the week after this one, without disturbing the current week.
    func planNextWeek() {
        rememberForUndo(L10n.string("Next week"))
        generateNextWeek()
    }

    /// `planNextWeek` without taking an undo checkpoint, for a caller that took one already.
    private func generateNextWeek() {
        let start = WeekAnchor.startOfNextWeek(after: plan.startDate)
        let result = generator.generate(
            preferredMeals: preferredMeals,
            allMeals: meals,
            rules: rules,
            contexts: contexts(forWeek: start),
            taste: tasteForWeek(start),
            existingPlan: WeeklyPlan(startDate: start, meals: nextWeekPlan?.meals.filter(\.isLocked) ?? []),
            matchContext: matchContextForWeek(start)
        )
        nextWeekPlan = result.plan.anchored(to: start)
        nextWeekConflicts = result.conflicts
    }

    func discardNextWeek() {
        rememberForUndo(L10n.string("Discard next week"))
        nextWeekPlan = nil
        nextWeekContexts = [:]
        nextWeekConflicts = []
    }

    // MARK: - Reminders

    /// Turns the daily reminder on, asking for permission the first time.
    ///
    /// Returns whether it ended up on, so a caller that offered the toggle can say something
    /// useful when the system prompt was declined.
    @discardableResult
    func setDinnerReminder(enabled: Bool) async -> Bool {
        guard enabled else {
            dinnerReminderEnabled = false
            // Forced, so pending notifications are withdrawn now rather than after the
            // save debounce. Turning a reminder off should feel immediate.
            refreshBackgroundSurfaces(force: true)
            return false
        }
        let authorized = await reminderService.isAuthorized()
        if !authorized {
            guard await reminderService.requestAuthorization() else {
                dinnerReminderEnabled = false
                return false
            }
        }
        dinnerReminderEnabled = true
        refreshBackgroundSurfaces(force: true)
        return true
    }

    func setDinnerReminderHour(_ hour: Int) {
        dinnerReminderHour = max(0, min(hour, 23))
    }

    func setGroceryReminderHour(_ hour: Int) {
        groceryReminderHour = max(0, min(hour, 23))
    }

    /// The same permission gate as the dinner reminder, for the two secondary toggles.
    @discardableResult
    func setGroceryReminder(enabled: Bool) async -> Bool {
        guard enabled else {
            groceryReminderEnabled = false
            refreshBackgroundSurfaces(force: true)
            return false
        }
        let authorized = await reminderService.isAuthorized()
        if !authorized {
            guard await reminderService.requestAuthorization() else {
                groceryReminderEnabled = false
                return false
            }
        }
        groceryReminderEnabled = true
        refreshBackgroundSurfaces(force: true)
        return true
    }

    /// Acts on a button tapped on a dinner reminder, without the household opening the app.
    func handleReminderAction(_ action: DinnerReminderAction) {
        switch action {
        case .cooked(let mealID, let day, let date):
            guard let date else { return }
            let plans = [plan] + (nextWeekPlan.map { [$0] } ?? []) + archivedWeeks.map(\.plan)
            // Only a cooking day: a leftovers day carries the meal it reuses, and recording that
            // again as cooked would count one dinner twice.
            guard let datedPlan = plans.first(where: {
                Calendar.current.isDate($0.date(for: day), inSameDayAs: date) && $0[day]?.mealID == mealID && $0[day]?.kind == .meal
            }) else { return }
            let archivedRecipe = archivedWeeks.first { Calendar.current.isDate($0.plan.date(for: day), inSameDayAs: date) }?.recipeSnapshots?.first { $0.id == mealID }
            guard let meal = datedPlan[day]?.freezerBatch?.recipe ?? archivedRecipe ?? meal(id: mealID) else { return }
            recordCooked(meal, on: day, date: date)
        case .somethingElse(let mealID, let day, let date):
            guard let date, Calendar.current.isDateInToday(date) else {
                // A reminder answered the next day. Say so rather than doing nothing.
                actionNotice = L10n.string("That reminder was for an earlier day. Choose a dinner for today in the week.")
                return
            }
            guard Calendar.current.isDate(plan.date(for: day), inSameDayAs: date),
                  plan[day]?.mealID == mealID, plan[day]?.kind == .meal,
                  let meal = meal(id: mealID), !isCompleted(on: day) else { return }
            markSkipped(meal, on: day)
        }
    }

    /// Everything the notification schedule is derived from.
    private var reminderSchedule: ReminderSchedule {
        ReminderSchedule(
            plan: plan,
            nextWeekPlan: nextWeekPlan,
            meals: meals,
            dinnerEnabled: dinnerReminderEnabled,
            dinnerHour: dinnerReminderHour,
            targetDinnerHour: householdTools.dinnerHour,
            prepLeadEnabled: prepLeadReminderEnabled,
            groceryEnabled: groceryReminderEnabled,
            groceryWeekday: groceryReminderWeekday,
            groceryHour: groceryReminderHour,
            cooks: cookNamesByDay,
            // Only a period the household chose: without one the list follows the week, which
            // is what the reminder counts by itself.
            shoppingPeriodStart: householdTools.shoppingStart,
            shoppingPeriodEnd: householdTools.shoppingEnd
        )
    }

    /// Who cooks, by calendar day, for the reminders to say.
    private var cookNamesByDay: [String: String] {
        var names: [String: String] = [:]
        for (week, isNext) in [(Optional(plan), false), (nextWeekPlan, true)] {
            guard let week else { continue }
            for day in Weekday.allCases {
                if let cook = cook(for: day, nextWeek: isNext) {
                    names[WidgetSummary.stamp(for: week.date(for: day))] = cook.displayName
                }
            }
        }
        return names
    }

    private var backgroundSignature: Int {
        var hasher = Hasher()
        hasher.combine(plan)
        hasher.combine(nextWeekPlan)
        hasher.combine(customMeals)
        hasher.combine(dinnerReminderEnabled)
        hasher.combine(dinnerReminderHour)
        hasher.combine(householdTools.dinnerHour)
        hasher.combine(prepLeadReminderEnabled)
        hasher.combine(groceryReminderEnabled)
        hasher.combine(groceryReminderWeekday)
        hasher.combine(groceryReminderHour)
        hasher.combine(dayContexts)
        hasher.combine(nextWeekContexts)
        // The widget and the reminders name who cooks.
        hasher.combine(household.members)
        hasher.combine(householdTools.cooks)
        // The shopping reminder counts the dinners in the shopping period.
        hasher.combine(householdTools.shoppingStart)
        hasher.combine(householdTools.shoppingEnd)
        // Cooked days show a tick on the widget.
        hasher.combine(feedbackEvents.filter { $0.kind == .cooked }.count)
        return hasher.finalize()
    }

    /// Brings the widget and the notification schedule back in line with the state that was
    /// just written.
    ///
    /// Driven from the single write funnel rather than from each mutating method. Every
    /// place that forgot to call the old `refreshReminders()` was a day announcing the meal
    /// it replaced -- swapping two days was one of them -- and the widget had no such call
    /// anywhere at all, so it showed a stale dinner until its timeline happened to expire.
    ///
    /// Returns whether it refreshed, which is whether the widget was asked to reload.
    @discardableResult
    private func refreshBackgroundSurfaces(force: Bool = false) -> Bool {
        let signature = backgroundSignature
        guard force || signature != lastBackgroundSignature else { return false }
        lastBackgroundSignature = signature

        widgetRefresher.reload()

        let schedule = reminderSchedule
        let service = reminderService
        let previous = reminderTask
        reminderTask = Task {
            await previous?.value
            await service.reschedule(schedule)
        }
        return true
    }

    /// Re-derives the widget and the notification schedule from the plan as it stands.
    ///
    /// For the moments nothing in the plan changed but the world around it did: the app
    /// coming back to the foreground (notification permission granted in Settings, a new
    /// language), and a background refresh after the week turned. Returns the scheduling task
    /// so a background caller can wait for it before telling iOS it is done.
    @discardableResult
    func refreshRemindersAndWidget() -> Task<Void, Never>? {
        // The widget reads the file. A week that just turned on return to the foreground is
        // still waiting in the debounced save, so write it first, as `init` does: reloading
        // before the write showed the old week, and the write that followed matched the
        // signature recorded here and skipped the reload.
        if pendingSave != nil { flushPendingWrites() }
        refreshBackgroundSurfaces(force: true)
        return reminderTask
    }

    var preferredMeals: [Meal] {
        let snoozed = activeSnoozedMealIDs
        let accepted = meals.filter {
            preferences[$0.id] != .disliked && !snoozed.contains($0.id)
        }
        return accepted.isEmpty ? meals : accepted
    }

    /// Everything the plan calls for and anything typed in, before anything is set aside.
    private var builtGroceryItems: [GroceryItem] {
        // Touch everything the list is built from before the cache answers, for the same
        // reason as `meals`: a cache hit must still register what the view depends on.
        _ = plan; _ = nextWeekPlan; _ = archivedWeeks; _ = manualGroceryItems; _ = customMeals; _ = householdTools
        if let groceryCache { return groceryCache }
        let built = GroceryListBuilder.build(plan: shoppingPlan, meals: meals, manualItems: manualGroceryItems)
        groceryCache = built
        return built
    }

    /// Everything the plan calls for, plus anything typed in, minus the staples the
    /// household always has and anything set aside as already in.
    var groceryItems: [GroceryItem] {
        builtGroceryItems
            .filter { !stockedGroceryIDs.contains($0.id) && !isStaple($0) }
    }

    var shoppingStart: Date { householdTools.shoppingStart ?? plan.startDate }
    var shoppingEnd: Date { householdTools.shoppingEnd ?? Calendar.current.date(byAdding: .day, value: 6, to: plan.startDate)! }
    var shoppingPeriodID: String { "\(Int(shoppingStart.timeIntervalSince1970))-\(Int(shoppingEnd.timeIntervalSince1970))" }
    var shoppingPlan: WeeklyPlan {
        let plans = [plan] + (nextWeekPlan.map { [$0] } ?? []) + archivedWeeks.map(\.plan)
        let items = plans.flatMap { week in
            week.meals.filter {
                let date = week.date(for: $0.day)
                return date >= shoppingStart && date < Calendar.current.date(byAdding: .day, value: 1, to: shoppingEnd)!
            }
        }
        // A transient aggregation input; this is never saved as a calendar week.
        return WeeklyPlan(startDate: shoppingStart, meals: items)
    }

    func setShoppingPeriod(from start: Date, through end: Date) {
        householdTools.shoppingSessions[shoppingPeriodID] = ShoppingSession(checked: checkedGroceryIDs, stocked: stockedGroceryIDs, manual: manualGroceryItems, amounts: shoppingAmounts)
        householdTools.shoppingStart = Calendar.current.startOfDay(for: start)
        householdTools.shoppingEnd = Calendar.current.startOfDay(for: max(start, end))
        let session = householdTools.shoppingSessions[shoppingPeriodID] ?? ShoppingSession()
        checkedGroceryIDs = session.checked; stockedGroceryIDs = session.stocked; manualGroceryItems = session.manual
        shoppingAmounts = session.amounts ?? Dictionary(builtGroceryItems.map { ($0.id, $0.quantity) }, uniquingKeysWith: +)
        reconcileGroceryChecks()
        pruneShoppingSessions(now: .now, calendar: .current)
    }

    /// How long a finished shopping period's ticks are kept, in weeks.
    nonisolated static let shoppingSessionRetentionWeeks = 8

    /// One session is filed per shopping period and nothing ever removed them, so a household
    /// that has used the app for a year carries fifty-odd lists of ticks it will never look
    /// at again -- in every save, every backup and every iCloud upload. A period that ended
    /// two months ago is not going to be shopped again.
    private func pruneShoppingSessions(now: Date, calendar: Calendar) {
        let kept = Self.prunedShoppingSessions(householdTools.shoppingSessions, keeping: shoppingPeriodID,
                                               now: now, calendar: calendar)
        if kept.count != householdTools.shoppingSessions.count { householdTools.shoppingSessions = kept }
    }

    /// The sessions still worth keeping. The current period's is always kept, and so is any
    /// key this build cannot read: guessing would risk a list somebody is still using.
    nonisolated static func prunedShoppingSessions(
        _ sessions: [String: ShoppingSession], keeping currentID: String, now: Date, calendar: Calendar = .current
    ) -> [String: ShoppingSession] {
        guard let cutoff = calendar.date(byAdding: .weekOfYear, value: -shoppingSessionRetentionWeeks, to: now) else { return sessions }
        return sessions.filter { key, _ in
            guard key != currentID, let end = shoppingPeriodEnd(key) else { return true }
            return end >= cutoff
        }
    }

    /// The last day of the period a session key names.
    ///
    /// Keys are `shoppingPeriodID`: start and end as whole seconds since 1970, joined by a
    /// hyphen. A date before 1970 carries its own minus sign, so the separator is the first
    /// hyphen after the first character rather than any hyphen.
    nonisolated static func shoppingPeriodEnd(_ key: String) -> Date? {
        guard let separator = key.dropFirst().firstIndex(of: "-"),
              Int(key[..<separator]) != nil,
              let end = Int(key[key.index(after: separator)...]) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(end))
    }

    func updateGroceryItem(_ item: ManualGroceryItem) {
        guard let index = manualGroceryItems.firstIndex(where: { $0.id == item.id }) else { return }
        manualGroceryItems[index] = item
        reconcileGroceryChecks()
    }

    func cookingKey(meal: Meal, day: Weekday, date: Date? = nil) -> String {
        "\(Int((date ?? plan.date(for: day)).timeIntervalSince1970))-\(meal.id)-\(meal.updatedAt.timeIntervalSince1970)"
    }

    func addFreezerBatch(_ meal: Meal, portions: Double, label: String) {
        guard portions > 0, portions.isFinite else { return }
        householdTools.freezer.append(FreezerBatch(recipe: meal, portions: portions, label: label))
        // Undo puts the whole freezer back, which would now take this batch with it.
        undoCheckpoint = nil
        refreshConflicts()
    }

    /// Taking portions out by hand. Undo restores the freezer wholesale, so a checkpoint
    /// taken before this would put the portions back.
    func consumeFreezerBatch(_ id: UUID, portions: Double) {
        guard takeFromFreezer(id, portions: portions) else { return }
        undoCheckpoint = nil
    }

    /// The portions leave the freezer. Shared by the manual path and marking a freezer dinner
    /// cooked, which is itself the change its checkpoint undoes.
    @discardableResult
    private func takeFromFreezer(_ id: UUID, portions: Double) -> Bool {
        guard let index = householdTools.freezer.firstIndex(where: { $0.id == id }), portions > 0,
              householdTools.freezer[index].portions >= portions else { return false }
        householdTools.freezer[index].portions -= portions
        householdTools.freezer.removeAll { $0.portions <= 0 }
        refreshConflicts()
        return true
    }

    /// Matches on the name alone: a staple is "we always have olive oil", not "we always have
    /// exactly one bottle of it".
    func isStaple(_ item: GroceryItem) -> Bool {
        pantryStaples.contains(AppStore.stapleKey(item.name))
    }

    nonisolated static func stapleKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func setStaple(_ item: GroceryItem, isStaple: Bool) {
        let key = AppStore.stapleKey(item.name)
        if isStaple {
            rememberStapleName(item.name, for: key)
            pantryStaples.insert(key)
            checkedGroceryIDs.remove(item.id)
            stockedGroceryIDs.remove(item.id)
        } else {
            forgetStapleNames([key])
            pantryStaples.remove(key)
        }
    }

    /// A staple typed in on the staples screen, kept under the name it was typed as.
    func addStaple(named name: String) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = AppStore.stapleKey(cleaned)
        guard !key.isEmpty else { return }
        rememberStapleName(cleaned, for: key)
        pantryStaples.insert(key)
    }

    func removeStaples(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        forgetStapleNames(keys)
        pantryStaples.subtract(keys)
    }

    /// The match key is folded for matching ("kal" for "kål"), which is no way to show it.
    private func rememberStapleName(_ name: String, for key: String) {
        var names = householdTools.stapleNames ?? [:]
        guard names[key] != name else { return }
        names[key] = name
        householdTools.stapleNames = names
    }

    private func forgetStapleNames(_ keys: Set<String>) {
        guard var names = householdTools.stapleNames, keys.contains(where: { names[$0] != nil }) else { return }
        for key in keys { names.removeValue(forKey: key) }
        householdTools.stapleNames = names
    }

    /// Staples in the order they read, for a screen that lists them.
    var pantryStapleNames: [String] { pantryStaples.sorted() }

    /// Staples with the name to show for each: the name the household typed, or for a staple
    /// saved before names were kept, its key with a capital first letter.
    var pantryStapleList: [PantryStaple] {
        let names = householdTools.stapleNames ?? [:]
        return pantryStaples.map { key in
            PantryStaple(key: key, name: names[key] ?? (key.prefix(1).uppercased() + String(key.dropFirst())))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Items set aside as already owned. Surfaced so they can be put back.
    var stockedItems: [GroceryItem] {
        builtGroceryItems
            .filter { stockedGroceryIDs.contains($0.id) }
    }

    /// Keeps a stored order usable when the aisle set changes: unknown entries drop out,
    /// and any aisle added since is appended rather than silently disappearing.
    nonisolated static func completeAisleOrder(_ stored: [GroceryAisle]) -> [GroceryAisle] {
        let known = stored.filter(GroceryAisle.allCases.contains)
        return known + GroceryAisle.allCases.filter { !known.contains($0) }
    }

    func moveAisles(from offsets: IndexSet, to destination: Int) {
        var order = aisleOrder
        order.move(fromOffsets: offsets, toOffset: destination)
        aisleOrder = order
    }

    func resetAisleOrder() {
        aisleOrder = GroceryAisle.allCases
    }

    func addGroceryItem(name: String, quantity: Double?, unit: String, aisle: GroceryAisle) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        manualGroceryItems.append(ManualGroceryItem(
            name: cleanName,
            quantity: quantity,
            unit: unit.trimmingCharacters(in: .whitespacesAndNewlines),
            aisle: aisle
        ))
    }

    func removeManualGroceryItems(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        manualGroceryItems.removeAll { ids.contains($0.id) }
    }

    func manualItem(matching item: GroceryItem) -> ManualGroceryItem? {
        manualGroceryItems.first { $0.groceryID == item.id }
    }

    /// Sets an item aside as already owned, or puts it back on the list.
    func setStocked(_ item: GroceryItem, stocked: Bool) {
        if stocked {
            stockedGroceryIDs.insert(item.id)
            checkedGroceryIDs.remove(item.id)
        } else {
            stockedGroceryIDs.remove(item.id)
        }
    }

    /// Required rules the plan could not satisfy. These are what the warning banner counts.
    var blockingConflicts: [PlanConflict] { conflicts.filter { $0.severity == .blocking } }

    /// Observations about how the week was built. Nothing is wrong; shown quietly.
    var planNotes: [PlanConflict] { conflicts.filter { $0.severity == .informational } }

    /// The week as the shareable picture tells it.
    var weekPoster: WeekPosterContent {
        var content = WeekPosterContent.make(
            plan: plan,
            meals: meals,
            rules: rules,
            household: household.name,
            context: matchContext
        )
        let broken = Set(blockingConflicts.compactMap(\.ruleID))
        content.rulesKept = rules.filter { $0.isActive(inWeek: plan.startDate) && !broken.contains($0.id) }.count
        return content
    }

    /// The dinners actually being cooked this week, for sending the recipes along.
    var plannedMeals: [Meal] { dinners(in: plan) }

    /// This week's or next week's picture, so next week can be shared and printed the way
    /// this week can rather than as plain text only.
    func weekPoster(nextWeek: Bool) -> WeekPosterContent {
        guard nextWeek, let next = nextWeekPlan else { return weekPoster }
        var content = WeekPosterContent.make(
            plan: next,
            meals: meals,
            rules: rules,
            household: household.name,
            context: matchContextForWeek(next.startDate)
        )
        let broken = Set(nextWeekConflicts.filter { $0.severity == .blocking }.compactMap(\.ruleID))
        content.rulesKept = rules.filter { $0.isActive(inWeek: next.startDate) && !broken.contains($0.id) }.count
        return content
    }

    func plannedMeals(nextWeek: Bool) -> [Meal] {
        guard nextWeek else { return plannedMeals }
        return nextWeekPlan.map(dinners(in:)) ?? []
    }

    private func dinners(in week: WeeklyPlan) -> [Meal] {
        var seen = Set<UUID>()
        return Weekday.ordered().compactMap { day -> Meal? in
            guard let item = week[day], item.kind == .meal, let id = item.mealID,
                  seen.insert(id).inserted else { return nil }
            return meal(id: id)
        }
    }

    /// Everything the generator should know about this household's taste.
    private var taste: TasteProfile {
        TasteProfile(
            favoriteMealIDs: favoriteMealIDs,
            previousWeekDinner: previousDinner(before: plan.startDate),
            freezerBatches: householdTools.freezer,
            likedMealIDs: Set(preferences.filter { $0.value == .liked }.keys),
            dislikedMealIDs: Set(preferences.filter { $0.value == .disliked }.keys),
            learnedScores: learnedMealScores,
            recentlyCookedMealIDs: recentlyCookedMealIDs,
            weeksSinceLastPlanned: weeksSinceLastPlanned,
            sharesIngredients: householdTools.sharesIngredients ?? false
        )
    }

    var activeSnoozedMealIDs: Set<UUID> {
        let cutoff = Calendar.current.date(byAdding: .day, value: -28, to: .now) ?? .distantPast
        return Set(feedbackEvents.filter { $0.kind == .snoozed && $0.timestamp >= cutoff }.map(\.mealID))
    }

    var learnedMealScores: [UUID: Int] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -120, to: .now) ?? .distantPast
        return Dictionary(grouping: feedbackEvents.filter { $0.timestamp >= cutoff }, by: \.mealID)
            .mapValues { events in
                let rawScore = events.reduce(0) { score, event in
                    switch event.kind {
                    case .cooked: return score + 3
                    case .skipped: return score - 2
                    case .snoozed: return score - 6
                    }
                }
                return min(max(rawScore, -10), 10)
            }
    }

    /// When each meal was last actually cooked.
    ///
    /// The rotation view's whole content: "what have we not had in a while" is the question
    /// a variety-driven planner should be able to answer, and history could only show a flat
    /// list of events.
    var lastCookedByMeal: [UUID: Date] {
        var latest: [UUID: Date] = [:]
        for event in feedbackEvents where event.kind == .cooked {
            let date = event.plannedDate ?? event.timestamp
            if let existing = latest[event.mealID], existing >= date { continue }
            latest[event.mealID] = date
        }
        return latest
    }

    var recentlyCookedMealIDs: Set<UUID> {
        let cutoff = Calendar.current.date(byAdding: .day, value: -14, to: .now) ?? .distantPast
        return Set(feedbackEvents.filter { $0.kind == .cooked && ($0.plannedDate ?? $0.timestamp) >= cutoff }.map(\.mealID))
    }

    func meal(id: UUID) -> Meal? {
        meals.first(where: { $0.id == id }) ?? householdTools.freezer.first(where: { $0.recipe.id == id })?.recipe
            ?? (plan.meals + (nextWeekPlan?.meals ?? [])).compactMap { $0.freezerBatch?.recipe }.first(where: { $0.id == id })
    }

    /// A meal already in the library under this name.
    ///
    /// Importing the same page twice used to produce two meals with no hint that it had
    /// happened, and the second one then competed with the first for every day of the week.
    func mealNamed(_ name: String) -> Meal? {
        let target = AppStore.stapleKey(name)
        guard !target.isEmpty else { return nil }
        return meals.first { AppStore.stapleKey($0.name) == target }
    }

    func context(for day: Weekday, nextWeek: Bool = false) -> DayPlanContext {
        let start = nextWeek ? WeekAnchor.startOfNextWeek(after: plan.startDate) : plan.startDate
        return contexts(forWeek: start, includingCalendar: false)[day] ?? DayPlanContext(diners: householdSize)
    }

    func updateNextWeekContext(_ context: DayPlanContext, for day: Weekday) {
        // Taken before the context changes, so undo puts the day settings back too. Planning
        // a week that did not exist yet used to take a second checkpoint after the change.
        rememberForUndo(L10n.string("Next week"))
        let start = WeekAnchor.startOfNextWeek(after: plan.startDate)
        let before = contexts(forWeek: start)[day] ?? DayPlanContext(diners: householdSize)
        nextWeekContexts[day] = context
        guard let next = nextWeekPlan else { generateNextWeek(); return }
        let after = contexts(forWeek: start)[day] ?? context
        if let item = next[day], dinnerStillFits(item, from: before, to: after) {
            var kept = next
            kept[day] = rescaled(item, to: after)
            nextWeekPlan = kept
            refreshConflicts()
            reconcileGroceryChecks()
            return
        }
        let previousMeal = next[day]?.kind == .meal ? next[day]?.mealID : nil
        let locks = Dictionary(uniqueKeysWithValues: next.meals.map { ($0.day, $0.isLocked) })
        var pinned = next
        for index in pinned.meals.indices { pinned.meals[index].isLocked = pinned.meals[index].day != day }
        let result = generator.generate(preferredMeals: preferredMeals, allMeals: meals, rules: rules,
            contexts: contexts(forWeek: next.startDate), taste: tasteForWeek(next.startDate), existingPlan: pinned,
            matchContext: matchContextForWeek(next.startDate))
        var updated = result.plan
        for index in updated.meals.indices { updated.meals[index].isLocked = locks[updated.meals[index].day] ?? false }
        nextWeekPlan = updated
        nextWeekConflicts = result.conflicts
        // As `updateContext` does for this week: leftovers relinked, and ticks kept only for
        // what is still on the list.
        refreshConflicts()
        reconcileGroceryChecks()
        noteReplacedDinner(previousMeal, by: updated[day], mode: before.mode == after.mode ? after.mode : nil)
    }

    func shuffleNextWeek(day: Weekday, intent: MealSwapIntent) {
        guard let original = nextWeekPlan else { return }
        let old = original[day]?.mealID.flatMap { meal(id: $0) }
        let pinned = WeeklyPlan(startDate: original.startDate, meals: original.meals.map { item in
            var copy = item; copy.isLocked = item.day != day; return copy
        })
        var result = generator.generate(preferredMeals: preferredMeals, allMeals: meals, rules: rules,
            contexts: contexts(forWeek: original.startDate), taste: tasteForWeek(original.startDate), existingPlan: pinned,
            avoidingMealOnDay: old.map { [day: $0.id] } ?? [:], swapIntents: [day: intent], matchContext: matchContextForWeek(original.startDate))
        if let old {
            guard let new = result.plan[day]?.mealID.flatMap({ meal(id: $0) }), new.id != old.id,
                  intent != .quicker || (new.prepMinutes > 0 && new.prepMinutes < old.prepMinutes),
                  intent != .cheaper || new.costPerServing < old.costPerServing,
                  intent != .favorite || favoriteMealIDs.contains(new.id) else {
                actionNotice = L10n.string("No replacement matched that request. Your dinner has been kept."); return
            }
        }
        rememberForUndo(L10n.string("Next week"))
        for index in result.plan.meals.indices { result.plan.meals[index].isLocked = original[result.plan.meals[index].day]?.isLocked ?? false }
        nextWeekPlan = result.plan; nextWeekConflicts = result.conflicts; refreshConflicts(); reconcileGroceryChecks()
    }

    func swapNextWeek(between firstDay: Weekday, and secondDay: Weekday) {
        guard var next = nextWeekPlan, var first = next[firstDay], var second = next[secondDay], first.kind == .meal, second.kind == .meal else {
            actionNotice = L10n.string("Only dinners still to cook can be swapped. Change other arrangements in the day settings."); return
        }
        rememberForUndo(L10n.string("Next week"))
        // As `swapMeals` does for this week: each dinner is cooked for the day it moves to,
        // and neither day stays locked to a dish it no longer has.
        let firstID = first.mealID; first.mealID = second.mealID; second.mealID = firstID
        let firstContext = context(for: firstDay, nextWeek: true)
        let secondContext = context(for: secondDay, nextWeek: true)
        first.servings = firstContext.cookedServings; first.portionScale = firstContext.portionScale; first.isLocked = false
        second.servings = secondContext.cookedServings; second.portionScale = secondContext.portionScale; second.isLocked = false
        next[firstDay] = first; next[secondDay] = second; nextWeekPlan = next
        refreshConflicts(); reconcileGroceryChecks()
    }

    func setNextWeekMeal(_ meal: Meal, on day: Weekday) {
        rememberForUndo(L10n.string("Next week"))
        let start = WeekAnchor.startOfNextWeek(after: plan.startDate)
        var context = self.context(for: day, nextWeek: true)
        // Stored only when the evening changes, as `setMeal` does: storing the resolved day
        // every time froze its diners and attendance, so it no longer followed the household
        // size or the home patterns.
        if context.mode != .cook {
            context.mode = .cook; context.overridesDinnerMode = true
            context.leftoverSourceDay = nil
            nextWeekContexts[day] = context
        }
        var next = nextWeekPlan ?? WeeklyPlan(startDate: start, meals: [])
        next[day] = PlannedMeal(day: day, mealID: meal.id, isLocked: true, servings: context.cookedServings, portionScale: context.portionScale)
        nextWeekPlan = next
        refreshConflicts()
    }

    func toggleNextWeekLock(day: Weekday) {
        guard var next = nextWeekPlan, var item = next[day] else { return }
        item.isLocked.toggle(); next[day] = item; nextWeekPlan = next
    }

    /// Records a taste opinion against a specific member.
    ///
    /// Preferences are stored per person because that is the one thing about them that cannot
    /// be reconstructed later -- a flat map cannot say afterwards whose dislike it was. The
    /// swipe UI still speaks for the household owner; the storage shape is ready for the day
    /// it asks who is swiping.
    func setPreference(_ preference: MealPreference, for meal: Meal, member: UUID? = nil) {
        let memberID = member ?? primaryMemberID
        memberPreferences[memberID, default: [:]][meal.id] = preference
        refreshConflicts()
    }

    var primaryMemberID: UUID {
        household.members.first(where: { $0.role == .owner })?.id
            ?? household.members.first?.id
            ?? household.id
    }

    /// One opinion per meal for the household as a whole.
    ///
    /// A dislike from anyone wins: someone at the table will not eat it.
    var preferences: [UUID: MealPreference] {
        var merged: [UUID: MealPreference] = [:]
        for (memberID, opinions) in memberPreferences where household.members.contains(where: { $0.id == memberID }) {
            for (mealID, preference) in opinions {
                if merged[mealID] == .disliked { continue }
                if preference == .disliked || merged[mealID] == nil { merged[mealID] = preference }
            }
        }
        return merged
    }

    /// Marks onboarding done without discarding a week the user has already been shown.
    ///
    /// The last step now previews a real plan, so re-shuffling here would replace the very
    /// week they just approved.
    func completeOnboarding() {
        hasCompletedOnboarding = true
        if plan.meals.isEmpty { shuffleAll() }
        // There is nothing sensible to undo back into before the first week existed.
        undoCheckpoint = nil
    }

    // MARK: - Undo

    var canUndo: Bool { undoCheckpoint != nil }

    /// What undoing would put back, for a button that says so rather than just "Undo".
    var undoLabel: String? { undoCheckpoint?.label }

    /// Remembers the plan before a change that replaces dinners.
    ///
    /// Feedback events come along because snoozing and skipping write one before re-rolling
    /// the day; restoring the plan without them would leave the meal quietly suppressed for
    /// four weeks with no visible cause.
    private func rememberForUndo(_ label: String) {
        undoCheckpoint = PlanCheckpoint(
            plan: plan,
            contexts: dayContexts,
            feedbackEvents: feedbackEvents,
            nextWeekPlan: nextWeekPlan,
            nextWeekContexts: nextWeekContexts,
            freezer: householdTools.freezer,
            label: label
        )
    }

    func undoLastChange() {
        guard let restore = undoCheckpoint else { return }
        undoCheckpoint = nil
        dayContexts = restore.contexts
        feedbackEvents = restore.feedbackEvents
        plan = restore.plan
        nextWeekPlan = restore.nextWeekPlan
        nextWeekContexts = restore.nextWeekContexts
        householdTools.freezer = restore.freezer
        refreshConflicts()
        reconcileGroceryChecks()
    }

    // MARK: - Choosing a dinner

    /// Puts a specific meal on a specific day.
    ///
    /// The one thing the app could not express: rules, intents and locks all describe what
    /// the generator should pick, and none of them says "Thursday is lasagne". The day is
    /// locked afterwards because a dinner chosen by hand should survive the next shuffle.
    func setMeal(_ meal: Meal, on day: Weekday) {
        guard !isCompleted(on: day) else { actionNotice = L10n.string("Mark this dinner as not cooked before replacing it."); return }
        rememberForUndo(L10n.string("Dinner on %@", day.nameInSentence))

        var context = context(for: day)
        // Choosing a dinner for a day nobody was eating at home means eating at home again.
        if context.mode != .cook {
            context.mode = .cook
            context.overridesDinnerMode = true
            context.leftoverSourceDay = nil
            dayContexts[day] = context
        }

        var item = plan[day] ?? PlannedMeal(day: day, mealID: nil, isLocked: false)
        item.mealID = meal.id
        item.kind = .meal
        item.freezerBatch = nil; item.freezerConsumed = nil
        item.servings = context.cookedServings
        item.portionScale = context.portionScale
        item.isLocked = true
        plan[day] = item

        refreshConflicts()
        reconcileGroceryChecks()
    }

    func generateInBackground(nextWeek: Bool = false) async {
        guard !isGenerating else { return }
        isGenerating = true
        defer { isGenerating = false }
        let revision = planningRevision
        let start = nextWeek ? WeekAnchor.startOfNextWeek(after: plan.startDate) : plan.startDate
        let original = nextWeek ? (nextWeekPlan ?? WeeklyPlan(startDate: start, meals: [])) : plan
        let pinned = original.meals.filter { item in
            item.isLocked || (!nextWeek && (isCompleted(on: item.day) || (hasCompletedOnboarding && plan.date(for: item.day) < Calendar.current.startOfDay(for: .now))))
        }.map { item in var copy = item; copy.isLocked = true; return copy }
        let preferred = preferredMeals; let library = meals; let constraints = rules
        let contexts = contexts(forWeek: start); let profile = tasteForWeek(start); let match = matchContextForWeek(start)
        // The store's own generator, so the injected random source drives this path too and a
        // test can pin it. Nothing else draws from it while a generation runs: the UI is
        // disabled until it finishes.
        let generator = self.generator
        let worker = Task.detached(priority: .userInitiated) {
            generator.generate(preferredMeals: preferred, allMeals: library, rules: constraints,
                contexts: contexts, taste: profile, existingPlan: WeeklyPlan(startDate: start, meals: pinned), matchContext: match)
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, revision == planningRevision else { return }
        rememberForUndo(nextWeek ? L10n.string("Next week") : L10n.string("Shuffle week"))
        var updated = result
        for index in updated.plan.meals.indices { updated.plan.meals[index].isLocked = original[updated.plan.meals[index].day]?.isLocked ?? false }
        if nextWeek { nextWeekPlan = updated.plan; nextWeekConflicts = updated.conflicts; refreshConflicts() }
        else { apply(updated) }
    }

    /// Re-rolls every unlocked day. This is the explicit "shuffle the week" action.
    func shuffleAll(now: Date = .now) {
        rememberForUndo(L10n.string("Shuffle week"))
        let result = generator.generate(
            preferredMeals: preferredMeals,
            allMeals: meals,
            rules: rules,
            contexts: resolvedContexts,
            taste: taste,
            existingPlan: WeeklyPlan(startDate: plan.startDate, meals: plan.meals.filter {
                $0.isLocked || isCompleted(on: $0.day) || (hasCompletedOnboarding && plan.date(for: $0.day) < Calendar.current.startOfDay(for: now))
            }.map { item in var copy = item; copy.isLocked = true; return copy }),
            matchContext: matchContext
        )
        var updated = result
        for index in updated.plan.meals.indices {
            let day = updated.plan.meals[index].day
            updated.plan.meals[index].isLocked = plan[day]?.isLocked ?? false
        }
        apply(updated)
    }

    /// Re-rolls only `days`, leaving every other day exactly as it stands.
    ///
    /// Editing one day used to run `shuffleAll()`, so adjusting Wednesday's diner count
    /// replaced the whole week. Scoping regeneration to the days an edit can actually
    /// invalidate keeps the rest of the user's week intact.
    ///
    /// - Parameter respectingLocks: `false` when the user acted on those days directly
    ///   (a per-day reshuffle, a day-plan edit), so their own lock should not block the
    ///   action. `true` for indirect changes like a rule edit, where locks must survive.
    func regenerate(
        days: Set<Weekday>,
        respectingLocks: Bool = true,
        intents: [Weekday: MealSwapIntent] = [:],
        avoiding: [Weekday: UUID] = [:]
    ) {
        guard !days.isEmpty else { return }
        let userLocks = Dictionary(plan.meals.map { ($0.day, $0.isLocked) }, uniquingKeysWith: { $1 })
        // Pin everything outside the requested set for this pass, then restore real locks.
        let pinned = WeeklyPlan(startDate: plan.startDate, meals: plan.meals.map { item in
            var copy = item
            let isTarget = days.contains(item.day)
            copy.isLocked = respectingLocks ? (item.isLocked || !isTarget || isCompleted(on: item.day) || (hasCompletedOnboarding && plan.date(for: item.day) < Calendar.current.startOfDay(for: .now))) : !isTarget
            return copy
        })
        let result = generator.generate(
            preferredMeals: preferredMeals,
            allMeals: meals,
            rules: rules,
            contexts: resolvedContexts,
            taste: taste,
            existingPlan: pinned,
            avoidingMealOnDay: avoiding,
            swapIntents: intents,
            matchContext: matchContext
        )
        var updated = result.plan.anchored(to: plan.startDate)
        for index in updated.meals.indices {
            updated.meals[index].isLocked = userLocks[updated.meals[index].day] ?? false
        }
        plan = updated
        conflicts = result.conflicts
        refreshConflicts()
        reconcileGroceryChecks()
    }

    func shuffle(day: Weekday, intent: MealSwapIntent = .different) {
        guard !isCompleted(on: day) else { actionNotice = L10n.string("Mark this dinner as not cooked before replacing it."); return }
        let previous = plan[day]?.mealID.flatMap { meal(id: $0) }
        rememberForUndo(L10n.string("Dinner on %@", day.nameInSentence))
        let currentID = plan[day]?.mealID
        regenerate(
            days: [day],
            respectingLocks: false,
            intents: [day: intent],
            avoiding: currentID.map { [day: $0] } ?? [:]
        )
        if previous != nil, plan[day]?.mealID == nil { undoLastChange(); actionNotice = L10n.string("No replacement matched that request. Your dinner has been kept."); return }
        if let previous, let replacement = plan[day]?.mealID.flatMap({ meal(id: $0) }) {
            let achieved: Bool
            switch intent {
            case .quicker: achieved = replacement.prepMinutes > 0 && replacement.prepMinutes < previous.prepMinutes
            case .cheaper: achieved = replacement.costPerServing < previous.costPerServing
            case .favorite: achieved = favoriteMealIDs.contains(replacement.id)
            default: achieved = replacement.id != previous.id
            }
            if !achieved { undoLastChange(); actionNotice = L10n.string("No replacement matched that request. Your dinner has been kept.") }
        }
    }

    func toggleLock(day: Weekday) {
        guard var item = plan[day] else { return }
        item.isLocked.toggle()
        plan[day] = item
    }

    func updateContext(_ context: DayPlanContext, for day: Weekday) {
        guard !isCompleted(on: day) else { actionNotice = L10n.string("Mark this dinner as not cooked before replacing it."); return }
        rememberForUndo(L10n.string("Plan for %@", day.nameInSentence))
        let before = resolvedContexts[day] ?? DayPlanContext(diners: householdSize)
        dayContexts[day] = context
        let after = resolvedContexts[day] ?? context
        // More guests or smaller portions are the same dinner in a different quantity. Only an
        // edit the planned dinner no longer fits picks a new one; adding two guests on taco
        // Friday used to replace the taco, even a locked one.
        if let item = plan[day], dinnerStillFits(item, from: before, to: after) {
            plan[day] = rescaled(item, to: after)
            refreshConflicts()
            reconcileGroceryChecks()
            return
        }
        let previousMeal = plan[day]?.kind == .meal ? plan[day]?.mealID : nil
        // Days eating this day's leftovers depend on what it cooks, so they re-roll too.
        var affected: Set<Weekday> = [day]
        for item in plan.meals {
            if case .leftovers(let source) = item.kind, source == day { affected.insert(item.day) }
        }
        for (other, otherContext) in dayContexts
        where otherContext.mode == .leftovers && otherContext.leftoverSourceDay == day {
            affected.insert(other)
        }
        regenerate(days: affected, respectingLocks: false)
        noteReplacedDinner(previousMeal, by: plan[day], mode: before.mode == after.mode ? after.mode : nil)
    }

    /// Whether an edit to "Plan this day" leaves the planned dinner standing.
    ///
    /// It does unless the edit changes what kind of evening it is, where leftovers come from,
    /// sets a time limit the dish is too slow for, or seats someone who dislikes it.
    private func dinnerStillFits(_ item: PlannedMeal, from before: DayPlanContext, to after: DayPlanContext) -> Bool {
        guard before.mode == after.mode, item.kind.mode == after.mode else { return false }
        switch after.mode {
        case .away, .takeaway:
            return true
        case .leftovers:
            return before.leftoverSourceDay == after.leftoverSourceDay && before.freezerBatchID == after.freezerBatchID
        case .cook:
            guard let mealID = item.mealID, let meal = self.meal(id: mealID) else { return false }
            // Only a limit this edit set: a busy evening's limit was already there, and a
            // dinner locked in spite of it should not be swept away by a change of diners.
            if let limit = after.maximumPrepMinutes, limit != before.maximumPrepMinutes, meal.prepMinutes > limit { return false }
            let everyone = Set(household.members.map(\.id))
            let joining = (after.attendingMemberIDs ?? everyone).subtracting(before.attendingMemberIDs ?? everyone)
            return !joining.contains { memberPreferences[$0]?[mealID] == .disliked }
        }
    }

    /// The same dinner, cooked for the day's new number of diners and portion size.
    private func rescaled(_ item: PlannedMeal, to context: DayPlanContext) -> PlannedMeal {
        var item = item
        item.portionScale = context.portionScale
        switch item.kind {
        case .meal: item.servings = context.cookedServings
        case .leftovers, .takeaway: item.servings = context.diners
        case .away: item.servings = 0
        }
        return item
    }

    /// Says so when a day edit had to replace the dinner itself, so it does not just change
    /// under the household's hands. Silent when the edit changed the kind of evening, where a
    /// new dinner is the point.
    private func noteReplacedDinner(_ previous: UUID?, by item: PlannedMeal?, mode: DayDinnerMode?) {
        guard mode == .cook, let previous, let item, item.kind == .meal, item.mealID != previous,
              let old = meal(id: previous) else { return }
        actionNotice = L10n.string("%@ did not fit the new plan for the day, so the dinner was replaced.", old.name)
    }

    /// One-tap leftovers: cook enough extra on `day` to feed the household the next day,
    /// set the next day to leftovers from `day`, and lock both so the arrangement holds.
    @discardableResult
    func cookDoubleForTomorrow(on day: Weekday, nextWeek: Bool = false) -> Bool {
        guard let tomorrow = nextWeekday(after: day) else { return false }
        guard nextWeek || (!isCompleted(on: day) && !isCompleted(on: tomorrow)) else {
            actionNotice = L10n.string("Mark this dinner as not cooked before replacing it.")
            return false
        }
        let existingPlan: WeeklyPlan? = nextWeek ? nextWeekPlan : plan
        guard var targetPlan = existingPlan,
              let item = targetPlan[day],
              item.kind == .meal,
              let mealID = item.mealID,
              let dish = meal(id: mealID) else { return false }

        rememberForUndo(L10n.string("Leftovers on %@", tomorrow.nameInSentence))

        var todayContext = context(for: day, nextWeek: nextWeek)
        var tomorrowContext = context(for: tomorrow, nextWeek: nextWeek)
        todayContext.extraServings = max(todayContext.extraServings, tomorrowContext.diners)
        tomorrowContext.mode = .leftovers
        tomorrowContext.overridesDinnerMode = true
        tomorrowContext.leftoverSourceDay = day
        tomorrowContext.freezerBatchID = nil

        if nextWeek {
            nextWeekContexts[day] = todayContext
            nextWeekContexts[tomorrow] = tomorrowContext
        } else {
            dayContexts[day] = todayContext
            dayContexts[tomorrow] = tomorrowContext
        }

        var updatedToday = rescaled(item, to: todayContext)
        updatedToday.isLocked = true
        targetPlan[day] = updatedToday
        targetPlan[tomorrow] = PlannedMeal(
            day: tomorrow,
            mealID: mealID,
            isLocked: true,
            servings: tomorrowContext.diners,
            kind: .leftovers(sourceDay: day),
            portionScale: tomorrowContext.portionScale
        )

        if nextWeek {
            nextWeekPlan = targetPlan
        } else {
            plan = targetPlan
        }
        refreshConflicts()
        reconcileGroceryChecks()
        confirmation = L10n.string("Cooking double %@ for leftovers on %@.", dish.name, tomorrow.nameInSentence)
        return true
    }

    func swapMeals(between firstDay: Weekday, and secondDay: Weekday) {
        guard var first = plan[firstDay], var second = plan[secondDay] else { return }
        guard first.kind == .meal, second.kind == .meal, !isCompleted(on: firstDay), !isCompleted(on: secondDay) else {
            actionNotice = L10n.string("Only dinners still to cook can be swapped. Change other arrangements in the day settings."); return
        }
        rememberForUndo(L10n.string("Swap of two days"))
        let firstPayload = (first.mealID, first.kind)
        first.mealID = second.mealID
        first.kind = second.kind
        first.servings = context(for: firstDay).cookedServings
        first.portionScale = context(for: firstDay).portionScale
        first.isLocked = false
        second.mealID = firstPayload.0
        second.kind = firstPayload.1
        second.servings = context(for: secondDay).cookedServings
        second.portionScale = context(for: secondDay).portionScale
        second.isLocked = false
        plan[firstDay] = first
        plan[secondDay] = second
        refreshConflicts()
        reconcileGroceryChecks()
    }

    /// Takes the value rather than flipping the current one, so a duplicate send from a
    /// SwiftUI toggle cannot leave the switch and the model disagreeing.
    func setRule(_ rule: PlanningRule, enabled: Bool) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }),
              rules[index].isEnabled != enabled else { return }
        rules[index].isEnabled = enabled
        regenerate(days: rules[index].constraint.affectedDays)
    }

    func setRuleStrength(_ strength: RuleStrength, ruleID: UUID) {
        guard let index = rules.firstIndex(where: { $0.id == ruleID }) else { return }
        rules[index].strength = rules[index].supportsPreference ? strength : .required
        regenerate(days: rules[index].constraint.affectedDays)
    }

    /// What happened when a rule was offered.
    enum RuleAdditionOutcome: Equatable {
        case added
        /// An enabled rule already says exactly this.
        case duplicate(existingTitle: String)
        /// An enabled rule says the opposite, so one of them can never hold.
        case contradiction(existingTitle: String)
        /// Together with the rules already here, no week can satisfy it. Says why.
        case impossible(reason: String)
    }

    /// Adds a rule unless the rule list already answers it.
    ///
    /// `addRule` used to append unconditionally, so a household could hold "fish on Tuesday"
    /// twice and learn about a flat contradiction only from a conflict banner after the week
    /// was built. Both are cheap to answer at the moment of asking.
    @discardableResult
    func addRule(_ rule: PlanningRule, replacingID: UUID? = nil) -> RuleAdditionOutcome {
        if let existing = rules.first(where: {
            $0.id != replacingID && $0.isEnabled && $0.hasSameSchedule(as: rule) && $0.constraint.saysTheSameAs(rule.constraint)
        }) {
            return .duplicate(existingTitle: existing.summary(meals: meals, context: matchContext))
        }
        if let existing = rules.first(where: {
            $0.id != replacingID && $0.isEnabled && $0.strength == .required && rule.strength == .required
                && ($0.repeatEveryWeeks ?? 1) == 1 && (rule.repeatEveryWeeks ?? 1) == 1
                && $0.constraint.contradicts(rule.constraint)
        }) {
            return .contradiction(existingTitle: existing.summary(meals: meals, context: matchContext))
        }
        if rule.isEnabled, rule.strength == .required,
           let reason = impossibility(of: rule, alongside: rules.filter { $0.id != replacingID }) {
            return .impossible(reason: reason)
        }
        let previous = rules.first { $0.id == replacingID }
        if let index = rules.firstIndex(where: { $0.id == replacingID }) { rules[index] = rule }
        else { rules.append(rule) }
        regenerate(days: rule.constraint.affectedDays.union(previous?.constraint.affectedDays ?? []))
        return .added
    }

    /// Why a required rule cannot hold alongside the others, when that is plain from the
    /// library alone: two kinds of dinner required on the same evening that no dish is both,
    /// a time limit no fitting dish meets, or weekly minimums of different proteins that add
    /// up to more evenings than are cooked.
    ///
    /// The generator still reports anything subtler as a conflict; these are the ones a
    /// household writes by accident and should hear about before the week is built.
    func impossibility(of rule: PlanningRule, alongside others: [PlanningRule]) -> String? {
        let required = others.filter { $0.isEnabled && $0.strength == .required && ($0.repeatEveryWeeks ?? 1) == 1 }
        let library = meals
        // Built once: assembling it walks every member and day, and it was read per meal.
        let match = matchContext

        switch rule.constraint {
        case .requiredOn(let scope, let matcher):
            for other in required {
                switch other.constraint {
                case .requiredOn(let otherScope, let otherMatcher) where otherMatcher != matcher:
                    guard !scope.days().isDisjoint(with: otherScope.days()) else { continue }
                    if !library.contains(where: { matcher.matches($0, context: match) && otherMatcher.matches($0, context: match) }) {
                        return L10n.string("No dinner in your library is both %@ and %@.",
                                           matcher.sentenceLabel(meals: library, context: match),
                                           otherMatcher.sentenceLabel(meals: library, context: match))
                    }
                case .maximumPrepTime(let otherScope, let minutes):
                    guard !scope.days().isDisjoint(with: otherScope.days()) else { continue }
                    if !library.contains(where: { matcher.matches($0, context: match) && $0.prepMinutes > 0 && $0.prepMinutes <= minutes }) {
                        return L10n.string("None of your %@ is ready in %ld minutes.",
                                           matcher.sentenceLabel(meals: library, context: match), minutes)
                    }
                default:
                    continue
                }
            }
        case .maximumPrepTime(let scope, let minutes):
            for other in required {
                guard case .requiredOn(let otherScope, let matcher) = other.constraint,
                      !scope.days().isDisjoint(with: otherScope.days()) else { continue }
                if !library.contains(where: { matcher.matches($0, context: match) && $0.prepMinutes > 0 && $0.prepMinutes <= minutes }) {
                    return L10n.string("None of your %@ is ready in %ld minutes.",
                                       matcher.sentenceLabel(meals: library, context: match), minutes)
                }
            }
        case .minimumPerWeek(.tag(let tag), let count) where Self.proteins.contains(tag):
            // Different proteins cannot share an evening, so their minimums add up.
            var total = count
            var seen: Set<MealTag> = [tag]
            for other in required {
                if case .minimumPerWeek(.tag(let otherTag), let otherCount) = other.constraint,
                   Self.proteins.contains(otherTag), seen.insert(otherTag).inserted {
                    total += otherCount
                }
            }
            let cookedEvenings = Weekday.allCases.filter { day in
                !required.contains { other in
                    if case .dinnerMode(let scope, let mode) = other.constraint { return scope.covers(day) && mode != .cook }
                    return false
                }
            }.count
            if total > cookedEvenings {
                return L10n.string("Together your rules ask for %ld dinners a week of different kinds, but only %ld evenings are cooked.",
                                   total, cookedEvenings)
            }
        default:
            break
        }
        return nil
    }

    private static let proteins: Set<MealTag> = [.fish, .chicken, .meat, .vegetarian]

    /// What happened to a batch of rules another household sent.
    struct SharedRulesOutcome: Equatable {
        var added = 0
        /// Already said by a rule here.
        var duplicates = 0
        /// Cannot hold alongside a rule here; this household's own rule wins.
        var conflicts = 0
    }

    /// Adds rules from another household one by one, through the same duplicate and
    /// contradiction checks as a rule typed here, so a friend's list never overrides this one.
    @discardableResult
    func importSharedRules(_ incoming: [PlanningRule]) -> SharedRulesOutcome {
        var outcome = SharedRulesOutcome()
        for rule in HouseRulesShare.sanitized(incoming, meals: meals) {
            switch addRule(rule) {
            case .added: outcome.added += 1
            case .duplicate: outcome.duplicates += 1
            case .contradiction, .impossible: outcome.conflicts += 1
            }
        }
        return outcome
    }

    /// Adds another household's recipes as new meals of this one.
    ///
    /// Always new identities: a friend's lasagne must never overwrite this household's own
    /// edits to a recipe that happens to share an id. A dish already in the library by name
    /// is skipped rather than doubled. Returns how many were added, or nil if saving failed.
    func importSharedRecipes(_ incoming: [SharedRecipe]) -> Int? {
        var seen = Set(meals.map { AppStore.stapleKey($0.name) })
        let fresh = incoming.compactMap { $0.meal() }.filter { meal in
            seen.insert(AppStore.stapleKey(meal.name)).inserted
        }
        guard !fresh.isEmpty else { return 0 }
        return mergeRecipes(fresh) ? fresh.count : nil
    }

    func resetRecipeToOriginal(_ meal: Meal) {
        guard SampleMeals.all.contains(where: { $0.id == meal.id }) else { return }
        customMeals.removeAll { $0.id == meal.id }
        refreshConflicts()
        reconcileGroceryChecks()
    }

    func deleteRules(at offsets: IndexSet) {
        let affected = offsets
            .filter { rules.indices.contains($0) }
            .reduce(into: Set<Weekday>()) { $0.formUnion(rules[$1].constraint.affectedDays) }
        for index in offsets.sorted(by: >) where rules.indices.contains(index) { rules.remove(at: index) }
        regenerate(days: affected)
    }

    func toggleFavorite(_ meal: Meal) {
        if favoriteMealIDs.contains(meal.id) { favoriteMealIDs.remove(meal.id) }
        else { favoriteMealIDs.insert(meal.id) }
    }

    func snooze(_ meal: Meal, on day: Weekday) {
        rememberForUndo(L10n.string("Pausing %@", meal.name))
        appendFeedback(MealFeedbackEvent(mealID: meal.id, kind: .snoozed, weekday: day))
        regenerate(days: [day], respectingLocks: false, intents: [day: .different], avoiding: [day: meal.id])
    }

    func markCooked(_ meal: Meal, on day: Weekday) {
        guard plan[day]?.mealID == meal.id else { return }
        recordCooked(plan[day]?.freezerBatch?.recipe ?? meal, on: day, date: plan.date(for: day))
    }

    private func recordCooked(_ meal: Meal, on day: Weekday, date: Date) {
        guard !feedbackEvents.contains(where: { $0.kind == .cooked && $0.mealID == meal.id && $0.plannedDate.map { Calendar.current.isDate($0, inSameDayAs: date) } == true }) else { return }
        var freezerDinner: PlannedMeal?
        if Calendar.current.isDate(date, inSameDayAs: plan.date(for: day)), let item = plan[day], let batch = item.freezerBatch, item.freezerConsumed != true {
            guard householdTools.freezer.first(where: { $0.id == batch.id }).map({ $0.portions >= item.effectiveServings }) == true else {
                actionNotice = L10n.string("Not enough freezer portions for %@.", day.nameInSentence); return
            }
            freezerDinner = item
        }
        // Only once the action is going ahead: a refused one used to replace the checkpoint
        // of the change before it with a copy of the unchanged state.
        rememberForUndo(L10n.string("Cooked"))
        if var item = freezerDinner, let batch = item.freezerBatch {
            item.freezerConsumed = true; plan[day] = item
            takeFromFreezer(batch.id, portions: item.effectiveServings)
        }
        appendFeedback(MealFeedbackEvent(mealID: meal.id, kind: .cooked, weekday: day, plannedDate: date, recipeSnapshot: meal))
        // A toast, not an alert: it went as asked. The alert also collided with the photo sheet
        // that follows, and greeted the next launch after a tap in the widget or a notification.
        confirmation = L10n.string("Dinner marked as cooked.")
    }

    func isCompleted(on day: Weekday) -> Bool {
        // The day's date once, not once per event: this runs several times per row over up
        // to two thousand events.
        let calendar = Calendar.current
        let target = plan.date(for: day, calendar: calendar)
        return feedbackEvents.contains { $0.kind == .cooked && $0.plannedDate.map { calendar.isDate($0, inSameDayAs: target) } == true }
    }

    func clearCompletion(on day: Weekday) {
        rememberForUndo(L10n.string("Cooked"))
        if var item = plan[day], let batch = item.freezerBatch, item.freezerConsumed == true {
            if let index = householdTools.freezer.firstIndex(where: { $0.id == batch.id }) { householdTools.freezer[index].portions += item.effectiveServings }
            else { var restored = batch; restored.portions = item.effectiveServings; householdTools.freezer.append(restored) }
            item.freezerConsumed = false; plan[day] = item
        }
        feedbackEvents.removeAll { $0.kind == .cooked && $0.plannedDate.map { Calendar.current.isDate($0, inSameDayAs: plan.date(for: day)) } == true }
        refreshConflicts()
    }

    var remainingDinnerCount: Int {
        plan.meals.filter { !$0.isLocked && !isCompleted(on: $0.day) && plan.date(for: $0.day) >= Calendar.current.startOfDay(for: .now) && $0.kind == .meal }.count
    }

    func markSkipped(_ meal: Meal, on day: Weekday) {
        guard !isCompleted(on: day) else { return }
        rememberForUndo(L10n.string("Replacing %@", meal.name))
        appendFeedback(MealFeedbackEvent(mealID: meal.id, kind: .skipped, weekday: day, plannedDate: plan.date(for: day), recipeSnapshot: meal))
        regenerate(days: [day], respectingLocks: false, intents: [day: .different], avoiding: [day: meal.id])
    }

    private func appendFeedback(_ event: MealFeedbackEvent) {
        if event.kind == .cooked {
            seedFirstCookedIfNeeded()
            noteFirstCooked([event])
        }
        feedbackEvents = Self.prunedFeedback(feedbackEvents + [event])
    }

    /// Caps the history that is rewritten on every change. Scoring only looks back 120 days,
    /// but the log was kept forever, so the blob re-encoded on each tap grew for the life of
    /// the install. The retained window still comfortably outlives anything the UI shows.
    private static func prunedFeedback(_ events: [MealFeedbackEvent]) -> [MealFeedbackEvent] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -feedbackRetentionDays, to: .now)
            ?? .distantPast
        let recent = events.filter { $0.timestamp >= cutoff }
        guard recent.count > feedbackEventLimit else { return recent }
        return Array(recent.sorted { $0.timestamp > $1.timestamp }.prefix(feedbackEventLimit))
    }

    func clearHistory() {
        feedbackEvents = []
        // The history is gone, so no dish has been cooked before.
        householdTools.firstCookedDates = nil
        // Undo restores the feedback wholesale and would bring the history back.
        undoCheckpoint = nil
    }

    @discardableResult
    func saveMeal(_ meal: Meal) -> Bool {
        let previous = customMeals
        do {
            if let old = meals.first(where: { $0.id == meal.id }) { try RecipeLibraryStorage.retainRevision(old) }
        } catch { persistenceError = error.localizedDescription; return false }
        let stamped = meal.touched()
        if let index = customMeals.firstIndex(where: { $0.id == meal.id }) {
            customMeals[index] = stamped
        } else {
            customMeals.append(stamped)
        }
        pendingSave?.cancel()
        guard writeState() else { customMeals = previous; pendingSave?.cancel(); return false }
        refreshConflicts()
        reconcileGroceryChecks()
        return true
    }

    @discardableResult
    func mergeRecipes(_ imported: [Meal]) -> Bool {
        let previous = customMeals
        do {
            for meal in imported {
                if let old = meals.first(where: { $0.id == meal.id }) { try RecipeLibraryStorage.retainRevision(old) }
            }
            let ids = Set(imported.map(\.id))
            customMeals = customMeals.filter { !ids.contains($0.id) } + imported.map { $0.touched() }
            pendingSave?.cancel()
            guard writeState() else { customMeals = previous; pendingSave?.cancel(); return false }
            refreshConflicts()
            return true
        } catch { persistenceError = error.localizedDescription; return false }
    }

    func deleteMeal(_ meal: Meal) {
        if !customMeals.contains(where: { $0.id == meal.id }) { customMeals.append(meal) }
        removeMeals([meal.id])
    }

    /// Marks meals deleted and re-plans only the days that used them.
    ///
    /// Deletion is a tombstone rather than a removal: once two devices compare libraries, a
    /// missing row is indistinguishable from one that was never there, which is how deleted
    /// meals reappear.
    private func removeMeals(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let now = Date.now
        for index in customMeals.indices where ids.contains(customMeals[index].id) {
            customMeals[index].deletedAt = now
            customMeals[index].updatedAt = now
            customMeals[index].updatedBy = DeviceIdentity.current
        }
        favoriteMealIDs.subtract(ids)
        // Undo would put the deleted dish back on the plan.
        undoCheckpoint = nil
        // Only days still to come are drawn again. A dinner already cooked, or an evening
        // already past, happened: re-rolling it rewrote what the household ate.
        let today = Calendar.current.startOfDay(for: .now)
        let affected = Set(plan.meals.filter { item in
            guard item.mealID.map(ids.contains) ?? false else { return false }
            let isPast = hasCompletedOnboarding && plan.date(for: item.day) < today
            return !isPast && !isCompleted(on: item.day)
        }.map(\.day))
        plan.meals.removeAll { affected.contains($0.day) }
        if var next = nextWeekPlan {
            // A dinner day left with no dish read as planned; without its entry it reads as
            // not planned, which is what it is.
            next.meals.removeAll { $0.kind == .meal && ($0.mealID.map(ids.contains) ?? false) }
            for index in next.meals.indices where next.meals[index].mealID.map(ids.contains) ?? false {
                next.meals[index].mealID = nil
                next.meals[index].isLocked = false
            }
            nextWeekPlan = next
        }
        regenerate(days: affected)
        refreshConflicts()
    }

    func renameHousehold(_ name: String) {
        household.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? L10n.string("My family") : name
    }

    func addHouseholdMember(named name: String, role: HouseholdRole = .adult) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        household.members.append(HouseholdMember(displayName: cleanName, role: role))
    }

    /// Saves a member's name, role and home pattern.
    ///
    /// A changed pattern changes who is expected at the table on days nobody has planned by
    /// hand, so the portions follow at once; the dinners themselves stay until the next shuffle.
    func updateMember(_ member: HouseholdMember) {
        guard let index = household.members.firstIndex(where: { $0.id == member.id }) else { return }
        var updated = member
        updated.displayName = member.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if updated.displayName.isEmpty { updated.displayName = household.members[index].displayName }
        if updated.homePattern?.isAlwaysHome == true { updated.homePattern = nil }
        guard updated != household.members[index] else { return }
        let patternChanged = updated.homePattern != household.members[index].homePattern
        household.members[index] = updated
        if patternChanged { rescalePlanServings() }
    }

    /// One person at the table and on the list is addressed as "du"; a family as "dere".
    private func updateAddress() {
        L10n.speaksToOne = householdSize == 1 && household.members.count <= 1
    }

    /// A day nobody has planned by hand: the usual table, less whoever's home pattern has them
    /// away that day.
    func defaultContext(for day: Weekday, inWeekStarting start: Date) -> DayPlanContext {
        var context = DayPlanContext(diners: householdSize)
        let away = household.members.filter { !$0.isHome(on: day, inWeekStarting: start) }.map(\.id)
        guard !away.isEmpty else { return context }
        context.attendingMemberIDs = Set(household.members.map(\.id)).subtracting(away)
        context.diners = max(1, householdSize - away.count)
        return context
    }

    /// Who the home patterns expect at the table on a day, for showing guests as the
    /// difference between that and the number planned.
    func expectedDiners(on day: Weekday, nextWeek: Bool = false) -> Int {
        let attending = context(for: day, nextWeek: nextWeek).attendingMemberIDs
        let everyone = Set(household.members.map(\.id))
        let absent = everyone.subtracting(attending ?? everyone).count
        return max(1, householdSize - absent)
    }

    func removeHouseholdMembers(at offsets: IndexSet) {
        let removable = offsets
            .filter { household.members.indices.contains($0) }
            .filter { household.members[$0].role != .owner }
        let ids = Set(removable.map { household.members[$0].id })
        for id in ids { memberPreferences.removeValue(forKey: id) }
        rules.removeAll { rule in
            if case .dislikedBy(let memberID)? = rule.constraint.matcher { return ids.contains(memberID) }
            return false
        }
        for day in Weekday.allCases {
            dayContexts[day]?.attendingMemberIDs?.subtract(ids)
            nextWeekContexts[day]?.attendingMemberIDs?.subtract(ids)
        }
        for index in removable.sorted(by: >) { household.members.remove(at: index) }
        refreshConflicts()
    }

    /// How many people typically eat here. The single source of truth for servings.
    ///
    /// The member roster no longer writes this. It records who is in the family, which is a
    /// different question -- adding one child to the list used to silently reset dinner from
    /// six servings to two.
    func setHouseholdSize(_ size: Int) {
        let clamped = max(1, min(size, 20))
        guard clamped != householdSize else { return }
        householdSize = clamped
        rescalePlanServings()
    }

    /// Brings the current plan's servings, and so the grocery quantities, back in line with
    /// the household size. Days carrying an explicit per-day override keep it.
    private func rescalePlanServings() {
        plan.meals = plan.meals.map { rescaled($0, to: context(for: $0.day)) }
        if var next = nextWeekPlan {
            next.meals = next.meals.map { rescaled($0, to: context(for: $0.day, nextWeek: true)) }
            nextWeekPlan = next
        }
        refreshConflicts()
        reconcileGroceryChecks()
    }

    func handleIncomingURL(_ url: URL) {
        do {
            if let share = try IncomingShare.parse(url) {
                incomingShare = share
                return
            }
        } catch {
            actionNotice = error.localizedDescription
            return
        }
        guard url.scheme == "mealshuffler", url.host == "join" else { return }
        let code = url.pathComponents.last?.uppercased() ?? ""
        guard !code.isEmpty else { return }
        inviteNotice = L10n.string(
            "Invitation code %@ is no longer supported. Ask the household owner for an iCloud invitation.",
            code
        )
    }

    func toggleGroceryItem(_ item: GroceryItem) {
        shoppingAmounts[item.id] = item.quantity
        if checkedGroceryIDs.contains(item.id) { checkedGroceryIDs.remove(item.id) }
        else { checkedGroceryIDs.insert(item.id) }
    }

    func resetForPreview() {
        undoCheckpoint = nil
        hasCompletedOnboarding = false
        memberPreferences = [:]
        plan = .empty
        dayContexts = [:]
        conflicts = []
        // "Start over" says the weekly plan is reset; next week is part of it.
        nextWeekPlan = nil
        nextWeekContexts = [:]
        nextWeekConflicts = []
        checkedGroceryIDs = []
        stockedGroceryIDs = []
    }

    func explanation(for day: Weekday, nextWeek: Bool = false) -> String? {
        let target: WeeklyPlan? = nextWeek ? nextWeekPlan : plan
        guard let targetPlan = target, let item = targetPlan[day] else { return nil }
        switch item.kind {
        case .away: return L10n.string("Nobody is home for dinner.")
        case .takeaway: return L10n.string("This day is set aside for takeaway.")
        case .leftovers(let source):
            return L10n.string("Leftovers from %@ reduce both work and food waste.", source.nameInSentence)
        case .meal: break
        }
        guard let mealID = item.mealID, let meal = meal(id: mealID) else { return nil }
        let match = matchContextForWeek(targetPlan.startDate)
        let matching = rules.filter { rule in
            guard rule.isActive(inWeek: targetPlan.startDate) else { return false }
            switch rule.constraint {
            case .requiredOn(let scope, let matcher):
                return scope.covers(day) && matcher.matches(meal, context: match)
            case .maximumPrepTime(let scope, let minutes):
                // An unknown time (0) does not meet a limit anywhere else; do not credit it here.
                return scope.covers(day) && meal.prepMinutes > 0 && meal.prepMinutes <= minutes
            case .requiredEvery(_, let matcher):
                return matcher.matches(meal, context: match)
            default: return false
            }
        }
        if let rule = matching.first {
            return L10n.string(
                "Chosen because the rule “%@” applies on this day.",
                rule.summary(meals: meals, context: match)
            )
        }
        if context(for: day, nextWeek: nextWeek).maximumPrepMinutes != nil {
            return L10n.string("Fits the time limit you set for %@.", day.nameInSentence)
        }
        if busyDays(inWeekStarting: targetPlan.startDate).contains(day) {
            return L10n.string("Your calendar has something on this evening, so this one is quick.")
        }
        return favoriteMealIDs.contains(meal.id)
            ? L10n.string("One of the family's favorites.")
            : L10n.string("Adds variety to the rest of the week.")
    }

    /// Everything a rule needs that does not live on the meal.
    ///
    /// Per-member dislikes have been stored since preferences became per-person; nothing read
    /// them until `.dislikedBy` gave a rule a way to ask.
    var matchContext: MealMatcher.MatchContext {
        var dislikes: [UUID: Set<UUID>] = [:]
        for (memberID, opinions) in memberPreferences {
            dislikes[memberID] = Set(opinions.filter { $0.value == .disliked }.map(\.key))
        }
        let names = Dictionary(
            household.members.map { ($0.id, $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )
        // Resolved rather than stored contexts, so a day nobody touched still knows who its
        // home patterns leave out -- and whose dislikes therefore do not count.
        return MealMatcher.MatchContext(dislikes: dislikes, memberNames: names,
            attendance: contexts(forWeek: plan.startDate, includingCalendar: false).compactMapValues(\.attendingMemberIDs))
    }

    func matchContextForWeek(_ start: Date) -> MealMatcher.MatchContext {
        var result = matchContext
        result.attendance = contexts(forWeek: start, includingCalendar: false).compactMapValues(\.attendingMemberIDs)
        return result
    }

    /// Whole weeks since each meal was last on a plan, read from the archive.
    ///
    /// What `noRepeatWithin` and `requiredEvery` measure against. The archive holds 26 weeks,
    /// which is further back than any sensible rule reaches.
    var weeksSinceLastPlanned: [UUID: Int] {
        let calendar = Calendar.current
        let thisWeek = WeekAnchor.startOfWeek(containing: .now, calendar: calendar)
        var result: [UUID: Int] = [:]
        for archived in archivedWeeks {
            let weeks = calendar
                .dateComponents([.weekOfYear], from: archived.startDate, to: thisWeek).weekOfYear ?? 0
            guard weeks > 0 else { continue }
            for item in archived.plan.meals where item.kind == .meal {
                guard let id = item.mealID else { continue }
                if let existing = result[id], existing <= weeks { continue }
                result[id] = weeks
            }
        }
        return result
    }

    /// Every custom label in use across the library, for the rule builder to offer.
    var customTagsInUse: [String] {
        Array(Set(meals.flatMap(\.customTags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The per-day plan, with any dinner-mode rule applied over the top.
    ///
    /// A rule is the household's standing statement -- "we eat out on Fridays" -- so it wins
    /// over the day's stored defaults. "Plan this day" still owns how many are eating, the
    /// extra servings and the time limit.
    private var resolvedContexts: [Weekday: DayPlanContext] {
        contexts(forWeek: plan.startDate)
    }

    /// Days the calendar says are busy around dinner, when the household turned that on.
    func busyDays(inWeekStarting start: Date) -> Set<Weekday> {
        // Read so a view showing busy evenings redraws when the calendar setting changes.
        _ = calendarRevision
        return busyEvenings.busyDays(inWeekStarting: start, dinnerHour: householdTools.dinnerHour)
    }

    /// Bumped when the calendar setting changes or the app returns, so busy evenings are
    /// read again.
    private(set) var calendarRevision = 0

    func calendarChanged() {
        (busyEvenings as? CalendarBusyEvenings)?.invalidate()
        calendarRevision += 1
    }

    /// - Parameter includingCalendar: false for what "Plan this day" shows and stores, so a
    ///   calendar event never becomes a saved time limit that outlives it.
    private func contexts(forWeek start: Date, includingCalendar: Bool = true) -> [Weekday: DayPlanContext] {
        let stored = start == plan.startDate ? dayContexts : nextWeekContexts
        var contexts = Dictionary(uniqueKeysWithValues: Weekday.allCases.map { ($0, stored[$0] ?? defaultContext(for: $0, inWeekStarting: start)) })
        for rule in rules where rule.isActive(inWeek: start) && rule.strength == .required {
            guard case .dinnerMode(let scope, let mode) = rule.constraint else { continue }
            for day in scope.days() where contexts[day]?.overridesDinnerMode != true {
                contexts[day]?.mode = mode
                if mode != .leftovers { contexts[day]?.leftoverSourceDay = nil }
            }
        }
        if includingCalendar {
            // A busy evening is a quick dinner, unless the day already has its own limit.
            for day in busyDays(inWeekStarting: start)
            where contexts[day]?.mode == .cook && contexts[day]?.maximumPrepMinutes == nil {
                contexts[day]?.maximumPrepMinutes = CalendarBusyEvenings.minutes
            }
        }
        return contexts
    }

    /// The dinner-mode rule governing a day, if one does. Views show it so a household can
    /// see why "Plan this day" will not stick.
    func dinnerModeRule(for day: Weekday, nextWeek: Bool = false) -> PlanningRule? {
        let start = nextWeek ? WeekAnchor.startOfNextWeek(after: plan.startDate) : plan.startDate
        return rules.first { rule in
            guard rule.isActive(inWeek: start), rule.strength == .required, case .dinnerMode(let scope, _) = rule.constraint else { return false }
            return scope.covers(day)
        }
    }

    private func refreshConflicts() {
        let linked = generator.resolvingLeftovers(in: plan, contexts: resolvedContexts, allMeals: meals, rules: rules, matchContext: matchContext)
        if linked != plan { plan = linked }
        let preferred = Set(preferredMeals.map(\.id))
        let outside = plan.meals.filter { $0.kind == .meal }.compactMap { item -> String? in
            guard let id = item.mealID, !preferred.contains(id) else { return nil }; return meal(id: id)?.name
        }
        let notes = outside.isEmpty ? [] : [PlanConflict(message: L10n.string("To satisfy your rules we also used: %@.", Array(Set(outside)).sorted().joined(separator: ", ")),
            suggestion: L10n.string("Add more meals in these categories to get more choice."), severity: .informational)]
        conflicts = generator.validate(plan: plan, allMeals: meals, rules: rules, contexts: resolvedContexts,
                                       taste: taste, context: matchContext) + notes
        if let next = nextWeekPlan {
            let linkedNext = generator.resolvingLeftovers(in: next, contexts: contexts(forWeek: next.startDate), allMeals: meals, rules: rules, matchContext: matchContextForWeek(next.startDate))
            if linkedNext != next { nextWeekPlan = linkedNext }
            nextWeekConflicts = generator.validate(plan: linkedNext, allMeals: meals, rules: rules, contexts: contexts(forWeek: next.startDate),
                                                   taste: tasteForWeek(next.startDate), context: matchContextForWeek(next.startDate))
        } else { nextWeekConflicts = [] }
    }

    private func previousDinner(before start: Date) -> Meal? {
        guard let date = Calendar.current.date(byAdding: .day, value: -1, to: start) else { return nil }
        let weeks = [ArchivedWeek(plan: plan, recipes: meals)] + archivedWeeks
        for archive in weeks {
            guard let item = archive.plan.meals.first(where: { Calendar.current.isDate(archive.plan.date(for: $0.day), inSameDayAs: date) }), item.kind == .meal,
                  let id = item.mealID else { continue }
            return archive.recipeSnapshots?.first { $0.id == id } ?? meal(id: id)
        }
        return nil
    }

    private func tasteForWeek(_ start: Date) -> TasteProfile {
        var result = taste
        result.previousWeekDinner = previousDinner(before: start)
        let calendar = Calendar.current
        let weeksAhead = calendar.dateComponents([.weekOfYear], from: plan.startDate, to: start).weekOfYear ?? 0
        result.weeksSinceLastPlanned = result.weeksSinceLastPlanned.mapValues { $0 + weeksAhead }
        if weeksAhead > 0 {
            for item in plan.meals where item.freezerConsumed != true {
                if let batch = item.freezerBatch, let index = result.freezerBatches.firstIndex(where: { $0.id == batch.id }) { result.freezerBatches[index].portions -= item.effectiveServings }
            }
            for item in plan.meals where item.kind == .meal {
                if let id = item.mealID { result.weeksSinceLastPlanned[id] = weeksAhead }
            }
        }
        return result
    }

    private func apply(_ result: GenerationResult) {
        // The generator solves rules; it does not own the calendar. Keep the week's anchor.
        plan = result.plan.anchored(to: plan.startDate)
        conflicts = result.conflicts
        refreshConflicts()
        reconcileGroceryChecks()
    }

    /// Keeps ticks for items that are still on the list and drops the rest. Wiping the whole
    /// set on every plan change discarded a shopper's progress mid-aisle for edits — a day
    /// swap, a single-day reshuffle — that often leave the list almost unchanged.
    private func reconcileGroceryChecks() {
        // Built from the unfiltered list: an item set aside as already owned is still a
        // real item, and its tick should not be discarded for being hidden.
        let amounts = Dictionary(builtGroceryItems
            .map { ($0.id, $0.quantity) }, uniquingKeysWith: +)
        let liveIDs = Set(amounts.keys.filter { amounts[$0, default: 0] <= shoppingAmounts[$0, default: 0] })
        let reconciled = checkedGroceryIDs.intersection(liveIDs)
        if reconciled != checkedGroceryIDs { checkedGroceryIDs = reconciled }
        let stocked = stockedGroceryIDs.intersection(liveIDs)
        if stocked != stockedGroceryIDs { stockedGroceryIDs = stocked }
        shoppingAmounts = amounts
    }

    /// Coalesces writes. Every published property triggers a save, and a save encodes the
    /// whole state, so a single shuffle used to write the entire blob several times over.
    private func save() {
        guard !isRestoring else { return }
        saveRequests += 1
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.writeStateInBackground()
        }
    }

    /// The debounced path: the snapshot is taken here, encoding and writing happen on the
    /// write queue. Every edit used to encode the whole state, re-read and re-decode the old
    /// file, and write two files on the main thread.
    private func writeStateInBackground() {
        reconcileGroceryChecks()
        let snapshot = makeSnapshot()
        let request = saveRequests
        let repository = self.repository
        writeQueue.async {
            // A `let`: a captured `var` in the main-actor task is a concurrency error.
            let failure: String?
            do { try repository.saveOrThrow(snapshot); failure = nil } catch { failure = error.localizedDescription }
            Task { @MainActor [weak self] in self?.finishWrite(failure: failure, request: request) }
        }
    }

    private func finishWrite(failure: String?, request: Int) {
        if let failure {
            persistenceError = failure
            return
        }
        persistenceError = nil
        // Changes asked for after this snapshot was taken are still unsaved.
        savedRequests = max(savedRequests, request)
        // After the write, never before: the widget reads the saved blob in another process.
        refreshAfterWrite()
    }

    /// The widget summary first, then the plan-derived surfaces, so a reload never reads the
    /// summary from before the write.
    ///
    /// A grocery tick changes the summary but not the background signature, which leaves
    /// grocery state out so a tick does not reschedule every reminder. The widget's shopping
    /// count still has to move, so a changed summary reloads the widget by itself -- once,
    /// and not when the plan-derived refresh reloaded it already.
    private func refreshAfterWrite(force: Bool = false) {
        let summaryChanged = writeWidgetSummary(reloadingWidget: false)
        let reloaded = refreshBackgroundSurfaces(force: force)
        if summaryChanged && !reloaded { widgetRefresher.reload() }
    }

    /// What the widget shows but cannot compute: the shopping list, and which days are cooked.
    ///
    /// Returns whether the summary changed. A changed summary reloads the widget, which reads
    /// it only on a timeline pass.
    @discardableResult
    func publishWidgetSummary() -> Bool {
        writeWidgetSummary(reloadingWidget: true)
    }

    private func writeWidgetSummary(reloadingWidget: Bool) -> Bool {
        let remaining = groceryItems.filter { !checkedGroceryIDs.contains($0.id) }
        let ordered = aisleOrder.flatMap { aisle in remaining.filter { $0.aisle == aisle } }
        let cutoff = Calendar.current.date(byAdding: .day, value: -8, to: .now) ?? .distantPast
        let cooked = Set(feedbackEvents.compactMap { event -> String? in
            guard event.kind == .cooked, let date = event.plannedDate, date >= cutoff else { return nil }
            return WidgetSummary.stamp(for: date)
        })
        let summary = WidgetSummary(groceryRemaining: remaining.count,
                                    groceryPreview: ordered.prefix(4).map(\.name),
                                    cookedStamps: cooked)
        guard summary != WidgetSummary.load(from: widgetSummaryDefaults) else { return false }
        summary.save(to: widgetSummaryDefaults)
        if reloadingWidget { widgetRefresher.reload() }
        return true
    }

    /// Records dinners marked cooked from the widget, which cannot reach the store itself.
    func drainWidgetActions() {
        for note in WidgetActionInbox.drain() {
            handleReminderAction(.cooked(mealID: note.mealID, day: note.day, date: note.date))
        }
    }

    /// Writes any debounced change straight away. Call before the app can be suspended,
    /// otherwise a change made in the last fraction of a second is lost.
    ///
    /// A no-op when everything is written already, except after a failed write: "Try again"
    /// relies on this writing whatever the state.
    func flushPendingWrites() {
        pendingSave?.cancel()
        pendingSave = nil
        guard hasUnsavedChanges || persistenceError != nil else { return }
        writeState()
    }

    func makeSnapshot() -> AppStateSnapshot {
        var snapshot = AppStateSnapshot(
            hasCompletedOnboarding: hasCompletedOnboarding,
            memberPreferences: memberPreferences,
            rules: rules,
            plan: plan,
            checkedGroceryIDs: checkedGroceryIDs,
            stockedGroceryIDs: stockedGroceryIDs,
            manualGroceryItems: manualGroceryItems,
            pantryStaples: pantryStaples,
            aisleOrder: aisleOrder,
            customMeals: customMeals,
            favoriteMealIDs: favoriteMealIDs,
            dayContexts: dayContexts,
            feedbackEvents: feedbackEvents,
            householdSize: householdSize,
            household: household,
            archivedWeeks: archivedWeeks,
            nextWeekPlan: nextWeekPlan,
            dinnerReminderEnabled: dinnerReminderEnabled,
            dinnerReminderHour: dinnerReminderHour,
            prepLeadReminderEnabled: prepLeadReminderEnabled,
            groceryReminderEnabled: groceryReminderEnabled,
            groceryReminderWeekday: groceryReminderWeekday,
            groceryReminderHour: groceryReminderHour
        )
        snapshot.nextWeekContexts = nextWeekContexts
        snapshot.tools = householdTools
        return snapshot
    }

    func restoreSnapshot(_ state: AppStateSnapshot, sharedOnly: Bool = false) throws {
        // Decoded snapshots arrive repaired already; one built in memory may not have been.
        var state = state
        state.repairOutOfRangeValues()
        try state.validateStructure()
        let previous = makeSnapshot()
        let previousAmounts = shoppingAmounts
        let previousUndo = undoCheckpoint
        // A debounced save still waiting would write the pre-restore state over the restored
        // one when it fires. Cancelled and forgotten here; one that already fired is queued on
        // `writeQueue`, which the restore's own write waits behind below.
        pendingSave?.cancel()
        pendingSave = nil
        isRestoring = true
        defer { isRestoring = false }
        func applyFields(_ state: AppStateSnapshot) {
        hasCompletedOnboarding = state.hasCompletedOnboarding
        memberPreferences = state.memberPreferences; rules = state.rules; plan = state.plan
        checkedGroceryIDs = state.checkedGroceryIDs; stockedGroceryIDs = state.stockedGroceryIDs
        manualGroceryItems = state.manualGroceryItems; pantryStaples = state.pantryStaples
        aisleOrder = Self.completeAisleOrder(state.aisleOrder); customMeals = state.customMeals
        favoriteMealIDs = state.favoriteMealIDs; dayContexts = state.dayContexts
        feedbackEvents = state.feedbackEvents; householdSize = state.householdSize; household = state.household
        archivedWeeks = state.archivedWeeks; nextWeekPlan = state.nextWeekPlan; nextWeekContexts = state.nextWeekContexts
        let localCooking = householdTools.cooking
        householdTools = state.tools
        if sharedOnly { householdTools.cooking = localCooking }
        else {
            dinnerReminderEnabled = state.dinnerReminderEnabled; dinnerReminderHour = state.dinnerReminderHour
            prepLeadReminderEnabled = state.prepLeadReminderEnabled; groceryReminderEnabled = state.groceryReminderEnabled
            groceryReminderWeekday = state.groceryReminderWeekday; groceryReminderHour = state.groceryReminderHour
        }
        }
        applyFields(state)
        undoCheckpoint = nil
        shoppingAmounts = Dictionary(builtGroceryItems.map { ($0.id, $0.quantity) }, uniquingKeysWith: +)
        refreshConflicts()
        seedFirstCookedIfNeeded()
        let restored = makeSnapshot()
        let request = saveRequests
        let repository = self.repository
        // Through the write queue, like `writeState()`. Written straight from here, a
        // background write already queued with the old state could land after this one and
        // put the household back the way it was before the restore.
        do { try writeQueue.sync { try repository.saveOrThrow(restored) } }
        catch {
            applyFields(previous)
            shoppingAmounts = previousAmounts
            undoCheckpoint = previousUndo
            refreshConflicts()
            // The cancelled debounce may have been carrying the last edits before the
            // restore. They are back in memory now, so schedule them to be written again.
            isRestoring = false
            save()
            throw error
        }
        savedRequests = request
        // The widget's shopping count and cooked ticks come from the summary, not the file.
        refreshPendingCaptures()
        refreshAfterWrite(force: true)
    }

    @discardableResult
    private func writeState() -> Bool {
        let previousChecks = checkedGroceryIDs
        let previousStock = stockedGroceryIDs
        let previousAmounts = shoppingAmounts
        reconcileGroceryChecks()
        let snapshot = makeSnapshot()
        let request = saveRequests
        let repository = self.repository
        // Through the write queue, so it waits for any background write still in flight and
        // nothing older can land after it.
        do { try writeQueue.sync { try repository.saveOrThrow(snapshot) } }
        catch {
            checkedGroceryIDs = previousChecks
            stockedGroceryIDs = previousStock
            shoppingAmounts = previousAmounts
            pendingSave?.cancel()
            persistenceError = error.localizedDescription
            return false
        }
        persistenceError = nil
        savedRequests = max(savedRequests, request)
        // After the write, never before: the widget reads the saved blob in another process.
        refreshAfterWrite()
        return true
    }
}

/// A pantry staple: the folded key it matches by, and the name it is shown as.
struct PantryStaple: Identifiable, Hashable {
    let key: String
    let name: String
    var id: String { key }
}
