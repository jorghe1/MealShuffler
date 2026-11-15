import SwiftUI

struct FreezerView: View {
    @Environment(AppStore.self) private var store
    @State private var recipeID: UUID?
    @State private var portions = 4.0
    @State private var label = ""
    var body: some View {
        Form {
            Section("Add a batch") {
                Picker("Recipe", selection: $recipeID) {
                    Text("Choose a meal").tag(nil as UUID?)
                    ForEach(store.meals) { Text($0.name).tag($0.id as UUID?) }
                }
                TextField("Container label", text: $label)
                Stepper(L10n.portions(portions), value: $portions, in: 0.5...40, step: 0.5)
                Button("Add to freezer") {
                    if let id = recipeID, let recipe = store.meal(id: id) {
                        store.addFreezerBatch(recipe, portions: portions, label: label)
                        label = ""; recipeID = nil
                    }
                }.disabled(recipeID == nil)
            }
            Section("In the freezer") {
                if store.householdTools.freezer.isEmpty { Text("No batches saved yet.") }
                ForEach(store.householdTools.freezer) { batch in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(batch.recipe.name).font(.headline)
                        if !batch.label.isEmpty { Text(batch.label) }
                        Text(batch.frozenOn, format: .dateTime.day().month().year()).font(.caption)
                        Text(L10n.portions(batch.portions))
                        Menu("Use portions") {
                            ForEach(Array(stride(from: 0.5, through: batch.portions, by: 0.5)), id: \.self) { amount in
                                Button(L10n.portions(amount)) { store.consumeFreezerBatch(batch.id, portions: amount) }
                            }
                        }
                    }
                }
            }
        }.scrollContentBackground(.hidden).appBackground().navigationTitle("Freezer")
    }
}

struct RecipeCollectionsView: View {
    @Environment(AppStore.self) private var store
    @State private var name = ""
    @State private var selectedMeal: Meal?
    @State private var shareTooLarge = false
    var body: some View {
        List {
            Section("New collection") {
                TextField("Name", text: $name)
                Button("Add collection") {
                    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty, store.householdTools.collections[title] == nil { store.householdTools.collections[title] = [] }
                    name = ""
                }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(store.householdTools.collections.keys.sorted(), id: \.self) { title in
                NavigationLink(title) {
                    List {
                        ForEach(store.meals) { meal in
                            HStack {
                                Toggle(meal.name, isOn: Binding(
                                    get: { store.householdTools.collections[title]?.contains(meal.id) == true },
                                    set: { included in
                                        if included { store.householdTools.collections[title, default: []].insert(meal.id) }
                                        else { store.householdTools.collections[title]?.remove(meal.id) }
                                    }))
                                Button { selectedMeal = meal } label: { Image(systemName: "info.circle").iconButtonFrame() }
                                    .accessibilityLabel(L10n.string("View recipe: %@", meal.name))
                            }
                        }
                    }
                    .navigationTitle(title)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            // A collection is the natural unit to hand a friend: "our weeknight
                            // ten", "grandma's". It travels as one link.
                            let members = store.meals.filter { store.householdTools.collections[title]?.contains($0.id) == true }
                            if !members.isEmpty, let link = RecipeShare.link(meals: members, household: store.household.name) {
                                ShareLink(item: link, subject: Text(title), message: Text(RecipeShare.message(meals: members, household: store.household.name))) {
                                    Image(systemName: "square.and.arrow.up")
                                }
                                .accessibilityLabel("Share this collection")
                            } else if !members.isEmpty {
                                Button { shareTooLarge = true } label: { Image(systemName: "square.and.arrow.up") }
                                    .accessibilityLabel("Share this collection")
                            }
                        }
                    }
                }
            }.onDelete { offsets in
                let titles = store.householdTools.collections.keys.sorted()
                for offset in offsets { store.householdTools.collections.removeValue(forKey: titles[offset]) }
            }
        }.scrollContentBackground(.hidden).appBackground().navigationTitle("Collections")
            .alert("Cannot share this collection", isPresented: $shareTooLarge) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Share up to 24 recipes at a time. For large recipes, use a smaller collection.")
            }
            .sheet(item: $selectedMeal) { MealDetailView(meal: $0) }
    }
}
