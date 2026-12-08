import SwiftUI

/// Quick "use up what's in the fridge" sheet: type an ingredient, see dinners that use it,
/// and either put one directly on the week or add a one-week preferred rule and shuffle.
struct UseUpSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let nextWeek: Bool
    let onRuleAdded: () -> Void

    @State private var ingredient = ""
    @State private var feedback: String?
    @State private var pickingMeal: Meal?
    @FocusState private var isFocused: Bool

    private var quickIngredients: [String] {
        [
            L10n.string("Sour cream"),
            L10n.string("Spinach"),
            L10n.string("Cream"),
            L10n.string("Carrots"),
            L10n.string("Chicken"),
            L10n.string("Tomatoes"),
        ]
    }

    private var trimmed: String { ingredient.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let matches = store.mealsUsingUp(trimmed)
        NavigationStack {
            List {
                Section {
                    TextField("Sour cream, spinach, chicken…", text: $ingredient)
                        .focused($isFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("useUp.field")
                    if trimmed.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: AppTheme.Space.s) {
                                ForEach(quickIngredients, id: \.self) { suggestion in
                                    Button {
                                        ingredient = suggestion
                                    } label: {
                                        Text(suggestion)
                                            .chipStyle(selected: false)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, AppTheme.Space.xxs)
                        }
                        .listRowInsets(EdgeInsets(top: AppTheme.Space.xs, leading: AppTheme.Space.m, bottom: AppTheme.Space.xs, trailing: AppTheme.Space.m))
                    }
                    if let feedback {
                        Label(feedback, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.warning)
                    }
                } header: {
                    Text("What's in the fridge?")
                } footer: {
                    Text("Adds a soft rule for this week only so unlocked days prefer a dinner that uses it.")
                }

                if !trimmed.isEmpty {
                    Section {
                        if matches.isEmpty {
                            Text(L10n.string("No dinner in your library uses “%@” yet.", trimmed))
                                .font(.subheadline)
                                .foregroundStyle(AppTheme.muted)
                        } else {
                            Button {
                                applyRule()
                            } label: {
                                Label(
                                    L10n.string("Prefer “%@” this week", trimmed),
                                    systemImage: "sparkles"
                                )
                            }
                            .buttonStyle(.primary)
                            .listRowInsets(EdgeInsets(top: AppTheme.Space.s, leading: AppTheme.Space.m, bottom: AppTheme.Space.s, trailing: AppTheme.Space.m))
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("useUp.apply")

                            ForEach(matches.prefix(12)) { meal in
                                Button {
                                    pickingMeal = meal
                                } label: {
                                    HStack(spacing: AppTheme.Space.m) {
                                        MealThumbnail(meal: meal, size: AppTheme.rowThumbnail)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(meal.name)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(AppTheme.ink)
                                                .lineLimit(2)
                                            if meal.prepMinutes > 0 {
                                                Text(L10n.string("%ld min", meal.prepMinutes))
                                                    .font(.caption)
                                                    .foregroundStyle(AppTheme.muted)
                                            }
                                        }
                                        Spacer(minLength: AppTheme.Space.s)
                                        Text("Add")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                    .frame(minHeight: AppTheme.tapTarget)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        Text(matches.count == 1
                             ? L10n.string("1 matching dinner")
                             : L10n.string("%ld matching dinners", matches.count))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("Use up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear { isFocused = true }
            .onChange(of: ingredient) { _, _ in feedback = nil }
            .sheet(item: $pickingMeal) { meal in
                AddToWeekSheet(meal: meal) {
                    pickingMeal = nil
                    dismiss()
                }
                .environment(store)
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func applyRule() {
        switch store.addUseUpRule(for: trimmed, nextWeek: nextWeek) {
        case .added:
            Haptics.success()
            store.confirmation = L10n.string("Added a rule to use up %@.", trimmed)
            onRuleAdded()
            dismiss()
        case .duplicate(let existing):
            feedback = L10n.string("You already have this rule: %@", existing)
        case .contradiction(let existing):
            feedback = L10n.string("This cannot hold alongside “%@”.", existing)
        case .impossible(let reason):
            feedback = reason
        }
    }
}
