import SwiftUI

struct FreezerView: View {
    @Environment(AppStore.self) private var store
    @State private var recipeID: UUID?
    @State private var portions = 4.0
    @State private var label = ""
    @State private var batchToRemove: FreezerBatch?

    /// The library by name: the picker opens as its own page, and a long unsorted menu of
    /// every dish was hard to find one in.
    private var sortedMeals: [Meal] {
        store.meals.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        Form {
            Section("Add a batch") {
                Picker("Recipe", selection: $recipeID) {
                    Text("Choose a meal").tag(nil as UUID?)
                    ForEach(sortedMeals) { Text($0.name).tag($0.id as UUID?) }
                }
                .pickerStyle(.navigationLink)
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
                    VStack(alignment: .leading, spacing: AppTheme.Space.s) {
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
                // A batch thrown out or eaten without the app could only go by "using" every
                // portion. Removing it is the same as using what is left.
                .onDelete { offsets in
                    let batches = store.householdTools.freezer
                    if let index = offsets.first, batches.indices.contains(index) {
                        batchToRemove = batches[index]
                    }
                }
            }
        }
        .scrollContentBackground(.hidden).appBackground().navigationTitle("Freezer")
        .confirmationDialog(
            Text(L10n.string("Remove “%@” from the freezer?", batchToRemove?.recipe.name ?? "")),
            isPresented: Binding(get: { batchToRemove != nil }, set: { if !$0 { batchToRemove = nil } }),
            titleVisibility: .visible,
            presenting: batchToRemove
        ) { batch in
            Button("Remove", role: .destructive) { store.consumeFreezerBatch(batch.id, portions: batch.portions) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

struct RecipeCollectionsView: View {
    @Environment(AppStore.self) private var store
    @State private var name = ""
    @State private var selectedMeal: Meal?
    @State private var shareTooLarge = false
    @State private var collectionToDelete: String?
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
                    CollectionMealsView(title: title, selectedMeal: $selectedMeal, shareTooLarge: $shareTooLarge)
                }
            }.onDelete { offsets in
                // A collection is the household's own work; a stray swipe should not lose it.
                let titles = store.householdTools.collections.keys.sorted()
                if let offset = offsets.first, titles.indices.contains(offset) {
                    collectionToDelete = titles[offset]
                }
            }
        }.scrollContentBackground(.hidden).appBackground().navigationTitle("Collections")
            .alert("Cannot share this collection", isPresented: $shareTooLarge) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Share up to 24 recipes at a time. For large recipes, use a smaller collection.")
            }
            .confirmationDialog(
                Text(L10n.string("Delete the collection “%@”?", collectionToDelete ?? "")),
                isPresented: Binding(get: { collectionToDelete != nil }, set: { if !$0 { collectionToDelete = nil } }),
                titleVisibility: .visible,
                presenting: collectionToDelete
            ) { title in
                Button("Delete", role: .destructive) { store.householdTools.collections.removeValue(forKey: title) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The recipes stay in your library.")
            }
            .sheet(item: $selectedMeal) { MealDetailView(meal: $0) }
    }
}

/// The recipes in one collection, with the whole library to choose from. Searchable, because
/// it is a list of every dish the household has.
private struct CollectionMealsView: View {
    @Environment(AppStore.self) private var store
    let title: String
    @Binding var selectedMeal: Meal?
    @Binding var shareTooLarge: Bool
    @State private var search = ""

    private var shownMeals: [Meal] {
        store.meals.filter { $0.matches(searchText: search) }
    }

    var body: some View {
        List {
            ForEach(shownMeals) { meal in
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
        .scrollContentBackground(.hidden)
        .appBackground()
        .navigationTitle(title)
        .searchable(text: $search, prompt: "Search meals")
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
}
