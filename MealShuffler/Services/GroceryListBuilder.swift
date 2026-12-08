import Foundation

/// Aggregates and scales ingredients across a shopping period's planned dinners,
/// merging matching manual items and ordering by supermarket aisle.
enum GroceryListBuilder {
    static func build(
        plan: WeeklyPlan,
        meals: [Meal],
        manualItems: [ManualGroceryItem] = []
    ) -> [GroceryItem] {
        struct Contribution {
            let name: String
            let quantity: Double
            let unit: String
            let aisle: GroceryAisle
            let mealName: String
            var amountNote: String?
            var key: String { IngredientUnits.key(name: name, unit: unit) }
        }

        let contributions: [Contribution] = plan.meals.flatMap { item in
            guard item.kind == .meal,
                  let mealID = item.mealID,
                  let meal = meals.first(where: { $0.id == mealID }) else { return [Contribution]() }
            let scale = item.effectiveServings / Double(max(meal.defaultServings, 1))
            return meal.ingredients.map { ingredient in
                let amount = (ingredient.upperQuantity ?? ingredient.quantity) * (ingredient.packageQuantity ?? 1)
                let normalized = IngredientUnits.normalize(quantity: amount * scale, unit: ingredient.packageUnit ?? ingredient.unit)
                return Contribution(name: ingredient.name, quantity: normalized.quantity, unit: normalized.unit, aisle: ingredient.aisle, mealName: meal.name, amountNote: ingredient.amountNote)
            }
        }
        let grouped = Dictionary(grouping: contributions, by: \.key)

        var items = grouped.values.compactMap { matches -> GroceryItem? in
            guard let first = matches.first else { return nil }
            return GroceryItem(
                name: first.name,
                quantity: matches.reduce(0) { $0 + $1.quantity },
                unit: first.unit,
                aisle: first.aisle,
                mealNames: Set(matches.map(\.mealName)),
                hasUnspecifiedAmount: matches.contains { $0.quantity <= 0 },
                amountNote: matches.contains { $0.quantity <= 0 && $0.amountNote == nil } ? nil : Array(Set(matches.compactMap(\.amountNote))).sorted().joined(separator: ", ")
            )
        }

        // A manual entry that names something the plan already needs adds to it rather
        // than sitting as a duplicate line.
        for manual in manualItems {
            let normalized = IngredientUnits.normalize(quantity: manual.quantity ?? 0, unit: manual.unit)
            if let index = items.firstIndex(where: { $0.id == manual.groceryID }) {
                let existing = items[index]
                items[index] = GroceryItem(
                    name: existing.name,
                    quantity: existing.quantity + normalized.quantity,
                    unit: existing.unit,
                    aisle: existing.aisle,
                    mealNames: existing.mealNames,
                    isManual: existing.isManual,
                    hasUnspecifiedAmount: existing.hasUnspecifiedAmount || manual.quantity == nil,
                    amountNote: manual.quantity == nil ? nil : existing.amountNote
                )
            } else {
                items.append(GroceryItem(
                    name: manual.name,
                    quantity: normalized.quantity,
                    unit: normalized.unit,
                    aisle: manual.aisle,
                    mealNames: [],
                    isManual: true
                ))
            }
        }

        return items.sorted {
            if $0.aisle != $1.aisle {
                return GroceryAisle.allCases.firstIndex(of: $0.aisle)! < GroceryAisle.allCases.firstIndex(of: $1.aisle)!
            }
            return $0.name < $1.name
        }
    }
}
