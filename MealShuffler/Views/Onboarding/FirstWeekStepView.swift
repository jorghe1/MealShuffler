import SwiftUI

/// The last onboarding step: a real week, already generated.
///
/// Onboarding used to run welcome -> seven swipes -> rule toggles -> and only then produce
/// anything. That asks for the work before showing the payoff. Generating the week first
/// makes the rules something you adjust because you can see why, rather than a form to fill
/// in before you know what the app does.
struct FirstWeekStepView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let finished: () -> Void

    @State private var isTuning = false
    @State private var remindersDeclined = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    Stepper(L10n.string("%ld at dinner", store.householdSize), value: Binding(get: { store.householdSize }, set: { store.setHouseholdSize($0) }), in: 1...20)

                    ForEach(Weekday.ordered()) { day in
                        if let item = store.plan[day] {
                            let meal = item.freezerBatch?.recipe ?? item.mealID.flatMap { store.meal(id: $0) }
                            // The week's own wording and symbols, so a freezer day reads the same
                            // here as on the Week tab.
                            FirstWeekRow(
                                day: day,
                                title: DayRow.title(for: item, meal: meal),
                                emoji: DayRow.fallbackSymbol(for: item, meal: meal),
                                meal: item.kind == .meal ? meal : nil,
                                minutes: item.mealID.flatMap { store.meal(id: $0)?.prepMinutes }
                            )
                        }
                    }

                    Button {
                        Haptics.shuffle()
                        Task { await store.generateInBackground() }
                    } label: {
                        Label("Try another week", systemImage: "shuffle")
                    }
                    .buttonStyle(.secondaryFullWidth)
                    .disabled(store.isGenerating)

                    // The household's own rules, said the way they say them. Adding one
                    // re-plans the days it touches right here, so "taco Friday" visibly turns
                    // Friday into tacos -- the clearest way to show what rules are for.
                    RuleComposer()

                    reminderCard
                    rules

                    Color.clear.frame(height: 12)
                }
                .padding(.horizontal, 24)
            }

            Button(action: finished) {
                Text("Start planning")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("onboarding.startPlanning")
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
            .padding(.top, 6)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.household("Here's your week"))
                .font(AppTheme.Typography.display)
                .foregroundStyle(AppTheme.ink)
            Text(L10n.household("Built from what you liked. Nothing is fixed — change any of it later."))
                .foregroundStyle(AppTheme.muted).lineSpacing(3)
        }
        .padding(.top, 20)
    }

    /// Asks for notifications here, and only here.
    ///
    /// The only way to find this was a toggle buried in a section called "Settings" inside
    /// the Rules tab, default off -- so most households never learned the feature existed.
    /// This is the moment it makes sense: a real week is on screen, and the offer is about
    /// that week rather than about permissions.
    private var reminderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { store.dinnerReminderEnabled },
                set: { wanted in
                    Task { @MainActor in
                        let granted = await store.setDinnerReminder(enabled: wanted)
                        remindersDeclined = wanted && !granted
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remind me what's for dinner")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    Text("One notification a day, at a time you choose.")
                        .font(.caption).foregroundStyle(AppTheme.muted)
                }
            }
            // The card promises a time the household chooses, so the choice is here too.
            // The label is drawn beside it: outside a form a menu picker shows only its value.
            if store.dinnerReminderEnabled {
                HStack {
                    Label("Reminder time", systemImage: "clock")
                        .font(.subheadline).foregroundStyle(AppTheme.ink)
                    Spacer(minLength: AppTheme.Space.s)
                    Picker("Reminder time", selection: Binding(
                        get: { store.dinnerReminderHour },
                        set: { store.setDinnerReminderHour($0) }
                    )) {
                        ForEach(HourOption.all, id: \.self) { hour in
                            Text(HourOption.label(hour)).tag(hour)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(AppTheme.accent)
                }
                .frame(minHeight: AppTheme.tapTarget)
            }
            if remindersDeclined {
                Text("Notifications are off for Meal Shuffler. You can turn them on later in Settings.")
                    .font(.caption).foregroundStyle(AppTheme.warning)
            }
        }
        .padding(16)
        .mealCard()
    }

    /// Folded away by default. The rules are worth adjusting once you can see their effect,
    /// not before.
    private var rules: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .snappy) { isTuning.toggle() }
            } label: {
                HStack {
                    Label("Rules we assumed", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    Spacer()
                    Image(systemName: isTuning ? "chevron.up" : "chevron.down")
                        .font(.caption.bold()).foregroundStyle(AppTheme.muted)
                }
            }
            .buttonStyle(.plain)

            if isTuning {
                ForEach(store.rules) { rule in
                    Toggle(isOn: Binding(
                        get: { store.rules.first(where: { $0.id == rule.id })?.isEnabled ?? false },
                        set: { store.setRule(rule, enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.title).font(.subheadline.weight(.semibold))
                            Text(rule.summary(meals: store.meals, context: store.matchContext))
                                .font(.caption).foregroundStyle(AppTheme.muted)
                        }
                    }
                    .accessibilityLabel(rule.title)
                }
            }
        }
        .padding(16)
        .mealCard()
    }

}

private struct FirstWeekRow: View {
    let day: Weekday
    let title: String
    let emoji: String
    let meal: Meal?
    let minutes: Int?

    var body: some View {
        HStack(spacing: 12) {
            MealThumbnail(meal: meal, fallbackEmoji: emoji, size: AppTheme.emojiTileCompact)
            VStack(alignment: .leading, spacing: 2) {
                Text(day.name).eyebrowStyle()
                Text(title).font(.headline).foregroundStyle(AppTheme.ink).lineLimit(2)
            }
            Spacer(minLength: 0)
            if let minutes {
                Text(L10n.string("%ld min", minutes))
                    .font(.caption).foregroundStyle(AppTheme.muted)
            }
        }
        .padding(12)
        .mealCard()
        .accessibilityElement(children: .combine)
    }
}
