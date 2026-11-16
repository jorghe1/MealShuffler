import SwiftUI

struct MealHistoryView: View {
    @Environment(AppStore.self) private var store
    @State private var showingClear = false
    @State private var selectedMeal: Meal?
    @State private var addingToWeek: Meal?
    @State private var showingAllRotation = false

    /// How many dishes "Due a turn" shows before "Show all". The whole library used to stand
    /// above the archived weeks and the activity, so those were a long scroll away.
    private static let rotationPreview = 10

    /// Every meal in the library, longest-unused first.
    ///
    /// This is the app's actual promise made legible. A flat event log says what happened;
    /// it never answered "what have we not had in ages", which is the question a household
    /// planning for variety is really asking.
    private var rotation: [RotationEntry] {
        let cooked = store.lastCookedByMeal
        let snoozed = store.activeSnoozedMealIDs
        return store.meals
            .map { meal in
                RotationEntry(
                    meal: meal,
                    lastCooked: cooked[meal.id],
                    isSnoozed: snoozed.contains(meal.id)
                )
            }
            .sorted { lhs, rhs in
                switch (lhs.lastCooked, rhs.lastCooked) {
                case (nil, nil): return lhs.meal.name.localizedStandardCompare(rhs.meal.name) == .orderedAscending
                case (nil, _): return true
                case (_, nil): return false
                case (let left?, let right?): return left < right
                }
            }
    }

    private struct RotationEntry: Identifiable {
        let meal: Meal
        let lastCooked: Date?
        let isSnoozed: Bool

        var id: UUID { meal.id }

        var daysSince: Int? {
            guard let lastCooked else { return nil }
            return Calendar.current.dateComponents([.day], from: lastCooked, to: .now).day
        }

        /// How overdue this looks, 0...1. Capped at eight weeks: past that, everything is
        /// simply "a long time ago" and a longer bar says nothing more.
        var overdue: Double {
            guard let daysSince else { return 1 }
            return min(Double(daysSince) / 56.0, 1)
        }

        var label: String {
            if isSnoozed { return L10n.string("Paused") }
            guard let daysSince else { return L10n.string("Never cooked") }
            if daysSince <= 0 { return L10n.string("Today") }
            if daysSince == 1 { return L10n.string("Yesterday") }
            return L10n.string("%ld days ago", daysSince)
        }
    }

    private var distinctCooked: Int {
        Set(store.feedbackEvents.filter { $0.kind == .cooked }.map(\.mealID)).count
    }

    var body: some View {
        // Sorted once per render; it was sorted again by every use below.
        let events = store.feedbackEvents.sorted { $0.timestamp > $1.timestamp }
        List {
            Section {
                HStack(spacing: 10) {
                    stat(title: L10n.string("Cooked"),
                         value: events.filter { $0.kind == .cooked }.count,
                         symbol: "checkmark.seal.fill")
                    stat(title: L10n.string("Different meals"),
                         value: distinctCooked,
                         symbol: "square.grid.2x2")
                    stat(title: L10n.string("Paused"),
                         value: events.filter { $0.kind == .snoozed }.count,
                         symbol: "calendar.badge.minus")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: AppTheme.Space.xs, leading: 0, bottom: AppTheme.Space.xs, trailing: 0))
            }

            Section {
                NavigationLink { YearSummaryView() } label: {
                    Label(L10n.string("Dinner year %@", String(Calendar.current.component(.year, from: .now))),
                          systemImage: "sparkles")
                }
            }

            rotationSection

            // Only once a week has been archived; an empty heading said nothing.
            if !store.archivedWeeks.isEmpty {
                archivedWeeksSection
            }

            Section("Activity") {
                if events.isEmpty { Text("No activity yet.").foregroundStyle(AppTheme.muted) }
                ForEach(events) { event in
                    if let meal = event.recipeSnapshot ?? store.meal(id: event.mealID) {
                        HStack(spacing: AppTheme.Space.m) {
                            MealThumbnail(meal: meal, size: AppTheme.emojiTileCompact)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(meal.name).font(.headline)
                                Text(eventLabel(event)).font(.caption).foregroundStyle(AppTheme.muted)
                            }
                            Spacer()
                            Text(event.plannedDate ?? event.timestamp, format: .dateTime.day().month(.abbreviated))
                                .font(.caption).foregroundStyle(AppTheme.muted)
                        }
                    }
                }
            }

            Section {
                Text(L10n.household("Your history shapes the shuffle: meals you cook often come up a little more, and meals you cooked recently are held back for a while."))
                    .font(.caption).foregroundStyle(AppTheme.muted)
            }

            if !events.isEmpty {
                Section { Button("Clear history", role: .destructive) { showingClear = true } }
            }
        }
        .sheet(item: $selectedMeal) { MealDetailView(meal: $0) }
        // The same day picker as the recipe library: this week and next, past days left out,
        // and each day says what it would replace. The old seven-weekday menu said none of it.
        .sheet(item: $addingToWeek) { meal in
            AddToWeekSheet(meal: meal) { addingToWeek = nil }
                .environment(store)
                .presentationDetents([.medium, .large])
        }
        .scrollContentBackground(.hidden).appBackground()
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear history?", isPresented: $showingClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) { store.clearHistory() }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var rotationSection: some View {
        let rotation = self.rotation
        let shown = showingAllRotation ? rotation : Array(rotation.prefix(Self.rotationPreview))
        Section {
            ForEach(shown) { entry in
                rotationItem(entry)
            }
            if !showingAllRotation && rotation.count > Self.rotationPreview {
                Button {
                    showingAllRotation = true
                } label: {
                    Label("Show all", systemImage: "chevron.down")
                        .foregroundStyle(AppTheme.accent)
                }
                .accessibilityIdentifier("history.showAll")
            }
        } header: {
            Text("Due a turn")
        } footer: {
            Text(L10n.household("Longest since you cooked it, first. Long-press to put one on a day."))
        }
    }

    /// One dish, one row: the dish opens the recipe, the heart beside it marks a favourite,
    /// and a long press puts it on a day. The heart and a day menu used to be a second row.
    private func rotationItem(_ entry: RotationEntry) -> some View {
        let isFavorite = store.favoriteMealIDs.contains(entry.meal.id)
        return HStack(spacing: AppTheme.Space.xs) {
            Button {
                selectedMeal = entry.meal
            } label: {
                rotationRow(entry)
            }
            .buttonStyle(.plain)

            Button {
                store.toggleFavorite(entry.meal)
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(AppTheme.accent)
                    .iconButtonFrame()
            }
            // Two controls in one list row: without this a tap anywhere on the row fires the
            // first of them.
            .buttonStyle(.borderless)
            .accessibilityLabel(isFavorite
                ? L10n.string("Remove favorite")
                : L10n.string("Mark as favorite"))
        }
        .contextMenu {
            Button {
                addingToWeek = entry.meal
            } label: {
                Label("Add to the week", systemImage: "calendar.badge.plus")
            }
        }
    }

    private var archivedWeeksSection: some View {
        Section("Archived weeks") {
            ForEach(store.archivedWeeks) { archive in
                NavigationLink(WeekAnchor.label(forWeekStarting: archive.startDate)) {
                    List {
                        ForEach(archive.plan.meals) { item in
                            if let meal = item.mealID.flatMap({ id in item.freezerBatch?.recipe ?? archive.recipeSnapshots?.first(where: { $0.id == id }) ?? store.meal(id: id) }) {
                                Button { selectedMeal = meal } label: {
                                    VStack(alignment: .leading) { Text(archive.plan.date(for: item.day), format: .dateTime.weekday(.wide).day().month()); Text(meal.name) }
                                }
                            } else {
                                // The week's own wording, so leftovers are not "Not planned".
                                Text(DayRow.title(for: item, meal: nil))
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .appBackground()
                    .navigationTitle(WeekAnchor.label(forWeekStarting: archive.startDate))
                }
            }
        }
    }

    private func rotationRow(_ entry: RotationEntry) -> some View {
        HStack(spacing: AppTheme.Space.m) {
            MealThumbnail(meal: entry.meal, size: AppTheme.emojiTileCompact)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.meal.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                // The bar repeats what the label says rather than replacing it, so the row
                // still reads with colour vision differences or a screen reader.
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.ink.opacity(0.08))
                        Capsule()
                            .fill(entry.isSnoozed ? AppTheme.muted : AppTheme.accent)
                            .frame(width: max(proxy.size.width * entry.overdue, 3))
                    }
                }
                .frame(height: 5)
            }
            Spacer(minLength: AppTheme.Space.s)
            Text(entry.label)
                .font(.caption).foregroundStyle(AppTheme.muted)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.meal.name), \(entry.label)")
        .accessibilityHint(L10n.string("Opens the recipe"))
    }

    private func stat(title: String, value: Int, symbol: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.title3).foregroundStyle(AppTheme.accent)
            Text("\(value)").font(.title2.bold())
            Text(title).font(.caption2).foregroundStyle(AppTheme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 6)
        .mealCard()
        .accessibilityElement(children: .combine)
    }

    private func eventLabel(_ event: MealFeedbackEvent) -> String {
        let action: String
        switch event.kind {
        case .cooked: action = L10n.string("Cooked")
        case .skipped: action = L10n.string("Replaced")
        case .snoozed: action = L10n.string("Paused for 28 days")
        }
        return event.weekday.map { L10n.string("%@ on %@", action, $0.nameInSentence) } ?? action
    }
}
