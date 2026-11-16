import Combine
import SwiftUI
import UIKit

/// The week on the kitchen wall: an iPad on the fridge or the counter, readable from across
/// the room, that never goes to sleep while it is showing.
///
/// The days in a grid, with today highlighted, and a panel for what the room needs now: what
/// is still to buy, and the kids' wishes. On a phone the days stack instead.
struct KitchenBoardView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Held here and moved on at midnight: the board is left on overnight, and the highlighted
    /// day used to stay on yesterday until it was closed and opened again.
    @State private var today = Date.now
    /// Items ticked on the board while it is open. They stay on the list, struck through, so
    /// a tick by mistake can be taken back; they leave when the board is closed.
    @State private var tickedHere: Set<String> = []

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .regular {
                    HStack(alignment: .top, spacing: AppTheme.Space.l) {
                        // Both scroll: seven equal columns beside the panel left a phrase of
                        // text per column, and a long shopping list ran off the bottom.
                        ScrollView { days }
                        ScrollView { panel }
                            .frame(width: 320)
                    }
                    .padding(AppTheme.Space.xl)
                } else {
                    ScrollView {
                        VStack(spacing: AppTheme.Space.l) {
                            panel
                            days
                        }
                        .padding(AppTheme.Space.screen)
                    }
                }
            }
            .appBackground()
            .navigationTitle(WeekAnchor.label(forWeekStarting: store.plan.startDate))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            today = .now
        }
    }

    // MARK: - Days

    @ViewBuilder private var days: some View {
        if sizeClass == .regular {
            // As many columns of at least 150pt as the width holds, the rest of the week on
            // the next row: on an 11" iPad in landscape that is five, then two.
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), spacing: AppTheme.Space.s, alignment: .top)],
                alignment: .leading,
                spacing: AppTheme.Space.s
            ) {
                ForEach(Weekday.ordered(), id: \.self) { day in
                    BoardDayColumn(day: day, today: today)
                }
            }
        } else {
            VStack(spacing: AppTheme.Space.s) {
                ForEach(Weekday.ordered(), id: \.self) { day in BoardDayColumn(day: day, today: today) }
            }
        }
    }

    // MARK: - Panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.l) {
            groceries
            wishes
        }
    }

    private var groceries: some View {
        let checked = store.checkedGroceryIDs
        // What is still to buy, plus what was ticked here, so a tick can be taken back.
        let shown = store.groceryItems.filter { !checked.contains($0.id) || tickedHere.contains($0.id) }
        let remainingCount = shown.filter { !checked.contains($0.id) }.count
        return VStack(alignment: .leading, spacing: AppTheme.Space.s) {
            HStack {
                Text("Still to buy").eyebrowStyle()
                Spacer()
                Text("\(remainingCount)").font(.headline.monospacedDigit()).foregroundStyle(AppTheme.muted)
            }
            if shown.isEmpty {
                Label("Everything is bought", systemImage: "checkmark.circle")
                    .foregroundStyle(AppTheme.accent)
            } else {
                ForEach(shown.prefix(10)) { item in
                    groceryRow(item, isTicked: checked.contains(item.id))
                }
                if shown.count > 10 {
                    Text(L10n.string("+ %ld more", shown.count - 10))
                        .font(.subheadline).foregroundStyle(AppTheme.muted)
                }
            }
        }
        .padding(AppTheme.Space.l)
        .mealCard()
    }

    private func groceryRow(_ item: GroceryItem, isTicked: Bool) -> some View {
        Button {
            Haptics.check()
            if !isTicked { tickedHere.insert(item.id) }
            store.toggleGroceryItem(item)
        } label: {
            HStack(spacing: AppTheme.Space.s) {
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isTicked ? AppTheme.accent : AppTheme.muted)
                Text(item.name)
                    .foregroundStyle(isTicked ? AppTheme.muted : AppTheme.ink)
                    .strikethrough(isTicked)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.title3)
            .frame(minHeight: AppTheme.tapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : [.isButton])
    }

    @ViewBuilder private var wishes: some View {
        let wishes = store.pendingWishes.compactMap { wish -> (id: UUID, name: String, meal: Meal)? in
            guard let member = store.household.members.first(where: { $0.id == wish.memberID }),
                  let meal = store.meal(id: wish.mealID) else { return nil }
            return (id: wish.id, name: member.displayName, meal: meal)
        }
        if !wishes.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Space.s) {
                Text("Wishes").eyebrowStyle()
                ForEach(wishes, id: \.id) { wish in
                    HStack(spacing: AppTheme.Space.s) {
                        Text("⭐️")
                        Text(L10n.string("%@ wishes for %@", wish.name, wish.meal.name))
                            .foregroundStyle(AppTheme.ink)
                    }
                    .font(.title3)
                }
            }
            .padding(AppTheme.Space.l)
            .mealCard()
        }
    }
}

/// One day of the board: big enough to read from the other side of the kitchen.
private struct BoardDayColumn: View {
    @Environment(AppStore.self) private var store
    let day: Weekday
    /// The board's own "now", which it moves on at midnight.
    let today: Date

    var body: some View {
        let date = store.plan.date(for: day)
        let isToday = Calendar.current.isDate(date, inSameDayAs: today)
        let isPast = !isToday && date < Calendar.current.startOfDay(for: today)
        let item = store.plan[day]
        let meal = item?.freezerBatch?.recipe ?? item?.mealID.flatMap { store.meal(id: $0) }
        let cook = store.cook(for: day)

        VStack(alignment: .leading, spacing: AppTheme.Space.s) {
            HStack {
                Text(day.name)
                    .font(.headline)
                    .foregroundStyle(isToday ? AppTheme.onAccent : AppTheme.ink)
                Spacer(minLength: 0)
                if store.isCompleted(on: day) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(isToday ? AppTheme.onAccent : AppTheme.accent)
                }
            }
            Group {
                if let item, item.kind == .meal, let meal {
                    MealArtwork(meal: meal)
                } else {
                    Text(item.map { DayRow.fallbackSymbol(for: $0, meal: meal) } ?? "·").font(.system(size: 40))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AppTheme.raised)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 220)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
            .accessibilityHidden(true)
            Text(item.map { DayRow.title(for: $0, meal: meal) } ?? L10n.string("Not planned"))
                .font(.headline)
                .foregroundStyle(isToday ? AppTheme.onAccent : AppTheme.ink)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
            if let item, item.kind == .meal, meal != nil {
                Text(DayRow.metadata(for: item, meal: meal))
                    .font(.subheadline)
                    .foregroundStyle(isToday ? AppTheme.onAccent.opacity(0.85) : AppTheme.muted)
            }
            if let cook {
                Label(cook.displayName, systemImage: "frying.pan")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isToday ? AppTheme.onAccent : AppTheme.accent)
            }
            Spacer(minLength: 0)
        }
        .padding(AppTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isToday ? AppTheme.accent : AppTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
        .opacity(isPast ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }
}

