import SwiftUI

/// Full recipe reader: hero artwork, scaled ingredients (grouped by section when present),
/// step-by-step instructions, and an optional pinned action bar.
struct MealDetailView: View {
    @Environment(\.dismiss) private var dismiss
    let meal: Meal
    /// A bar pinned under the recipe, such as the library's "Add to the week" or tonight's "Start cooking".
    private let actions: AnyView?
    @State private var servings: Double
    @ScaledMetric(relativeTo: .caption) private var stepCircle: CGFloat = 26

    init(meal: Meal, initialServings: Double? = nil, actions: AnyView? = nil) {
        self.meal = meal
        self.actions = actions
        _servings = State(initialValue: initialServings ?? Double(meal.defaultServings))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    VStack(alignment: .leading, spacing: 7) {
                        Text(meal.name).font(.system(.title, design: .rounded, weight: .bold))
                        Text(meal.subtitle).foregroundStyle(AppTheme.muted)
                        Label(timingSummary, systemImage: "clock")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.accent)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Ingredients").font(AppTheme.Typography.section)
                        Stepper(L10n.portions(servings), value: $servings, in: 0.5...40, step: 0.5)
                        ForEach(meal.ingredients.groupedBySection()) { group in
                            if let sectionTitle = group.title {
                                Text(sectionTitle)
                                    .eyebrowStyle(color: AppTheme.muted)
                                    .padding(.top, group.index == 0 ? 0 : AppTheme.Space.s)
                            }
                            ForEach(group.ingredients) { ingredient in
                                HStack {
                                    Text(ingredient.name)
                                    Spacer()
                                    Text(ingredient.amountText(scale: Double(servings) / Double(max(meal.defaultServings, 1))))
                                        .foregroundStyle(AppTheme.muted)
                                }
                                Divider()
                            }
                        }
                    }
                    if !meal.instructions.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Instructions").font(AppTheme.Typography.section)
                            ForEach(Array(meal.instructions.enumerated()), id: \.offset) { index, instruction in
                                HStack(alignment: .top, spacing: 10) {
                                    Text("\(index + 1)").font(.caption.bold())
                                        .frame(width: stepCircle, height: stepCircle)
                                        .background(AppTheme.accentSoft).clipShape(Circle())
                                    Text(instruction)
                                }
                            }
                        }
                    }
                }.padding(20)
            }
            // On the scroll view itself, inside the navigation stack. Applied from outside the
            // stack, the inset never reached the scroll view, and the last steps of the recipe
            // sat under the bar where they could not be scrolled into view.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let actions { actions }
            }
            .appBackground()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }

    private var timingSummary: String {
        if let active = meal.activeMinutes, active > 0, meal.prepMinutes > 0, active != meal.prepMinutes {
            return L10n.string("%ld min active · %ld min total · %ld servings", active, meal.prepMinutes, meal.defaultServings)
        }
        if meal.prepMinutes > 0 {
            return L10n.string("%ld minutes · %ld servings", meal.prepMinutes, meal.defaultServings)
        }
        return L10n.string("Time not specified · %ld servings", meal.defaultServings)
    }

    /// Uses the imported photograph when the recipe came with one.
    private var hero: some View {
        MealArtwork(meal: meal)
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.heroRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}
