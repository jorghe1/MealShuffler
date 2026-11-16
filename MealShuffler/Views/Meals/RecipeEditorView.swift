import SwiftUI

struct RecipeEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let existingMeal: Meal?
    let originalSource: MealSource
    private let importedIngredients: [Ingredient]?
    private let importedIngredientText: String
    private let heroImageURL: URL?
    private let needsReview: Bool
    private let initialDraft: ImportedRecipeDraft
    private let sourceImages: [Data]
    @State private var ingredientEdits: [String: Ingredient] = [:]
    @State private var editingIngredient: Ingredient?
    @State private var photoIndex: Int?
    @State private var activeMinutes: Int
    @State private var knownActiveTime: Bool
    @State private var replacement: Meal?
    @State private var servingsConfirmed: Bool
    @State private var timingConfirmed: Bool
    @State private var didSave = false
    /// "Cancel" on an existing recipe: nothing of this session is kept.
    @State private var discarded = false
    /// The autosave has written a draft during this session.
    @State private var wroteDraft = false
    /// What the editor held when it opened. Opening a recipe and closing it again used to
    /// leave an "unfinished recipe" behind every time, because both saves ran regardless.
    @State private var openedContent: EditorContent?
    @State private var saveError: String?

    @State private var name: String
    @State private var subtitle: String
    @State private var emoji: String
    @State private var prepMinutes: Int
    @State private var servings: Int
    @State private var ingredientText: String
    @State private var instructionText: String
    @State private var tags: Set<MealTag>
    @State private var customTags: Set<String>
    @State private var newCustomTag = ""
    /// Aisle corrections, keyed by the parsed ingredient's own id.
    @State private var aisleOverrides: [String: GroceryAisle] = [:]

    init(existingMeal: Meal?, draft: ImportedRecipeDraft) {
        self.existingMeal = existingMeal
        initialDraft = draft
        sourceImages = draft.sourceImages.isEmpty ? (existingMeal?.sourceImageNames ?? []).compactMap { RecipeLibraryStorage.image(named: $0) } : draft.sourceImages
        _activeMinutes = State(initialValue: existingMeal?.activeMinutes ?? draft.activeMinutes ?? 15)
        _knownActiveTime = State(initialValue: (existingMeal?.activeMinutes ?? draft.activeMinutes) != nil)
        _replacement = State(initialValue: existingMeal)
        _timingConfirmed = State(initialValue: existingMeal != nil || draft.timingNeedsReview != true)
        _servingsConfirmed = State(initialValue: existingMeal?.servingsConfirmed ?? (existingMeal != nil || draft.servingsConfirmed))
        originalSource = existingMeal?.source ?? draft.source
        importedIngredients = existingMeal?.ingredients ?? draft.parsedIngredients
        heroImageURL = existingMeal?.heroImageURL ?? draft.heroImageURL
        needsReview = existingMeal == nil && draft.needsReview
        _name = State(initialValue: existingMeal?.name ?? draft.name)
        _subtitle = State(initialValue: existingMeal?.subtitle ?? draft.subtitle)
        _emoji = State(initialValue: existingMeal?.emoji ?? draft.emoji)
        _prepMinutes = State(initialValue: existingMeal?.prepMinutes ?? draft.prepMinutes)
        _servings = State(initialValue: existingMeal?.defaultServings ?? draft.servings)
        let ingredients = existingMeal?.ingredients.map(\.editableLine) ?? draft.ingredientLines
        let joinedIngredients = ingredients.joined(separator: "\n")
        importedIngredientText = joinedIngredients
        _ingredientText = State(initialValue: joinedIngredients)
        _instructionText = State(initialValue: (existingMeal?.instructions ?? draft.instructions).joined(separator: "\n"))
        _tags = State(initialValue: existingMeal?.tags ?? draft.tags)
        _customTags = State(initialValue: existingMeal?.customTags ?? draft.customTags)
    }

    var body: some View {
        // Each of these used to be computed several times per keystroke: the ingredient lines
        // were parsed again by every place that read them.
        let resolved = resolvedIngredients
        let blocker = saveBlocker(resolved)
        let duplicateMeal = duplicate
        return NavigationStack {
            Form {
                if let note = initialDraft.extractionNote { Section { Text(note).font(.caption) } }
                if needsReview {
                    Section {
                        Label("Read automatically — check the details before saving.",
                              systemImage: "exclamationmark.circle")
                            .font(.subheadline).foregroundStyle(AppTheme.warning)
                    }
                }
                if let duplicate = duplicateMeal {
                    Section {
                        Label(
                            L10n.string("You already have a meal called “%@”.", duplicate.name),
                            systemImage: "doc.on.doc"
                        )
                        .font(.subheadline).foregroundStyle(AppTheme.warning)
                        Button("Update this recipe") {
                            replacement = duplicate
                            customTags.formUnion(duplicate.customTags)
                        }
                        Button("Save as a variant") { replacement = nil }
                        if replacement?.id == duplicate.id {
                            Text("The existing recipe will be updated. Its previous version can be restored.")
                            DisclosureGroup("Compare with existing recipe") {
                                ForEach(duplicate.ingredients) { ingredient in Text(ingredient.editableLine) }
                                Text(duplicate.instructions.joined(separator: "\n"))
                            }
                            Button("Keep existing ingredients") { ingredientText = duplicate.ingredients.map(\.editableLine).joined(separator: "\n") }
                            Button("Keep existing instructions") { instructionText = duplicate.instructions.joined(separator: "\n") }
                        }
                    }
                }
                if let blocker {
                    // Seven things can keep "Save" disabled; say which one, in the order a
                    // household would fix them.
                    Section {
                        Label(blocker, systemImage: "info.circle")
                            .font(.subheadline).foregroundStyle(AppTheme.ink)
                    } footer: {
                        if existingMeal == nil { Text("You can save a draft and finish later.") }
                    }
                }
                if let saveError { Section { Text(saveError).foregroundStyle(AppTheme.warning) } }
                sourceSection
                if let heroImageURL {
                    Section {
                        MealArtwork(emoji: emoji, imageURL: heroImageURL, tags: tags)
                        .frame(height: 160)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .listRowInsets(EdgeInsets())
                        .accessibilityHidden(true)
                    }
                }
                Section("Meal") {
                    HStack {
                        TextField("🍽️", text: $emoji).frame(width: 44)
                        TextField("Meal name", text: $name)
                    }
                    TextField("Short description (optional)", text: $subtitle)
                    LabeledContent("Total elapsed time") { TextField("Minutes", value: $prepMinutes, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    Toggle("Active time known", isOn: $knownActiveTime)
                    if knownActiveTime { LabeledContent("Hands-on minutes") { TextField("Minutes", value: $activeMinutes, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing) } }
                    if needsReview || !timingConfirmed {
                        Toggle("Total time checked", isOn: $timingConfirmed)
                        if !timingConfirmed { Text("Total time was not supplied. Enter and check the time before using this recipe in time-limited plans.").font(.caption) }
                    }
                    LabeledContent("Original servings") { TextField("Servings", value: $servings, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing) }
                    Toggle("Original serving count checked", isOn: $servingsConfirmed)
                    if !servingsConfirmed { Text("Check the original yield before using scaled shopping quantities.").font(.caption) }
                }

                Section("Categories") {
                    TagCloud(selected: $tags)
                }

                labelSection

                Section("Ingredients – one per line") {
                    TextEditor(text: $ingredientText).frame(minHeight: 150)
                    Text("Example: 500 g chicken breast").font(.caption).foregroundStyle(AppTheme.muted)
                }

                ingredientPreview(resolved)

                Section("Instructions – one step per line") {
                    TextEditor(text: $instructionText).frame(minHeight: 120)
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle(
                existingMeal == nil
                    ? L10n.string("New meal")
                    : (isEditingBuiltIn ? L10n.string("Customize meal") : L10n.string("Edit meal"))
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if existingMeal == nil {
                        Button("Save draft") { dismiss() }
                    } else {
                        Button("Cancel") { discard() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // "Save", not "Save recipe": beside "Save draft" and an inline title, the
                    // longer label truncated on a small phone.
                    Button("Save") { save() }.fontWeight(.semibold).disabled(blocker != nil)
                }
            }
        }
        .task(id: content) {
            do {
                try await Task.sleep(for: .milliseconds(500))
                guard !didSave, !discarded, hasChanges, !isBlankNewRecipe else { return }
                let snapshot = currentDraft
                let revision = RecipeLibraryStorage.beginDraftSave(snapshot.id)
                try await Task.detached { try RecipeLibraryStorage.saveDraft(snapshot, revision: revision) }.value
                wroteDraft = true
            } catch is CancellationError { }
            catch { saveError = error.localizedDescription }
        }
        .sheet(item: $editingIngredient) { ingredient in
            IngredientEditorView(ingredient: ingredient) { ingredientEdits[ingredient.id] = $0 }
        }
        .sheet(isPresented: Binding(get: { photoIndex != nil }, set: { if !$0 { photoIndex = nil } })) {
            if let index = photoIndex, sourceImages.indices.contains(index) { SourcePhotoView(data: sourceImages[index]) }
        }
        .onAppear {
            var opening = replacement
            if opening == nil, let id = initialDraft.updatingMealID {
                opening = store.meal(id: id)
                replacement = opening
            }
            if openedContent == nil {
                var opened = content
                opened.replacementID = opening?.id
                openedContent = opened
            }
        }
        .onDisappear(perform: saveDraftOnClose)
    }

    // MARK: - Drafts

    /// Everything the household can change here, cheap to compare. It is also what restarts
    /// the autosave, rather than the whole draft with its parsed ingredients.
    private struct EditorContent: Equatable {
        var name: String
        var subtitle: String
        var emoji: String
        var prepMinutes: Int
        var servings: Int
        var ingredientText: String
        var instructionText: String
        var tags: Set<MealTag>
        var customTags: Set<String>
        var servingsConfirmed: Bool
        var timingConfirmed: Bool
        var knownActiveTime: Bool
        var activeMinutes: Int
        var ingredientEdits: [String: Ingredient]
        var aisleOverrides: [String: GroceryAisle]
        var replacementID: UUID?
    }

    private var content: EditorContent {
        EditorContent(
            name: name, subtitle: subtitle, emoji: emoji,
            prepMinutes: prepMinutes, servings: servings,
            ingredientText: ingredientText, instructionText: instructionText,
            tags: tags, customTags: customTags,
            servingsConfirmed: servingsConfirmed, timingConfirmed: timingConfirmed,
            knownActiveTime: knownActiveTime, activeMinutes: activeMinutes,
            ingredientEdits: ingredientEdits, aisleOverrides: aisleOverrides,
            replacementID: replacement?.id
        )
    }

    private var hasChanges: Bool {
        guard let openedContent else { return false }
        return openedContent != content
    }

    /// A new recipe with nothing written in it and nothing it was read from: not worth an
    /// "Unfinished recipe" card in the library.
    private var isBlankNewRecipe: Bool {
        guard existingMeal == nil else { return false }
        return name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ingredientText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && instructionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && initialDraft.sourceText == nil && sourceImages.isEmpty
    }

    /// Keeps a draft only when there is something in it the household would want back.
    private func saveDraftOnClose() {
        guard !didSave, !discarded else { return }
        let nothingToKeep = existingMeal != nil ? !hasChanges : isBlankNewRecipe
        if nothingToKeep {
            // An earlier autosave may have written changes that were undone since.
            if wroteDraft { RecipeLibraryStorage.removeDraft(initialDraft.id) }
            return
        }
        guard hasChanges || wroteDraft else { return }
        do { try RecipeLibraryStorage.saveDraft(currentDraft) } catch { store.persistenceError = error.localizedDescription }
    }

    /// "Cancel" on an existing recipe: the recipe stays as it was and no draft is left.
    private func discard() {
        discarded = true
        RecipeLibraryStorage.removeDraft(initialDraft.id)
        dismiss()
    }

    /// The first thing that keeps the recipe from being saved, in plain words.
    private func saveBlocker(_ resolved: [Ingredient]) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty {
            return L10n.string("Give the recipe a name to save it.")
        }
        if !(1...10080).contains(prepMinutes) {
            return L10n.string("The total time must be between 1 minute and a week.")
        }
        if knownActiveTime, activeMinutes < 1 || activeMinutes > prepMinutes {
            return L10n.string("Hands-on time must be between 1 minute and the total time.")
        }
        if resolved.contains(where: { $0.requiresReview == true }) {
            return L10n.string("Check the highlighted ingredient amounts before saving the recipe.")
        }
        if !(1...1000).contains(servings) {
            return L10n.string("Servings must be between 1 and 1000.")
        }
        if !servingsConfirmed {
            return L10n.string("Confirm the number of servings: switch on “Original serving count checked”.")
        }
        if !timingConfirmed {
            return L10n.string("Check the total time, then switch on “Total time checked”.")
        }
        return nil
    }

    private var sourceSection: some View {
        Section {
            DisclosureGroup("Original source") {
                if case .web(let url) = originalSource { Link("Open recipe website", destination: url) }
                if let text = initialDraft.sourceText ?? existingMeal?.sourceText { Text(text).font(.caption).textSelection(.enabled) }
                ForEach(Array(sourceImages.enumerated()), id: \.offset) { index, data in
                    if let image = UIImage(data: data) { Button { photoIndex = index } label: { Image(uiImage: image).resizable().scaledToFit() }.accessibilityLabel("Enlarge source photo") }
                }
            }
        }
    }

    private var currentDraft: ImportedRecipeDraft {
        var draft = initialDraft
        draft.name = name; draft.subtitle = subtitle; draft.emoji = emoji
        draft.prepMinutes = prepMinutes; draft.servings = servings
        draft.ingredientLines = ingredientText.components(separatedBy: .newlines)
        draft.parsedIngredients = resolvedIngredients
        draft.instructions = instructionText.components(separatedBy: .newlines)
        draft.tags = tags; draft.customTags = customTags
        draft.servingsConfirmed = servingsConfirmed
        draft.updatingMealID = replacement?.id
        draft.source = originalSource
        draft.heroImageURL = heroImageURL
        draft.sourceText = initialDraft.sourceText ?? existingMeal?.sourceText
        draft.sourceImages = sourceImages
        draft.activeMinutes = knownActiveTime ? activeMinutes : nil
        draft.timingNeedsReview = !timingConfirmed
        return draft
    }

    /// Labels beyond the fixed ten, so a rule can be written about them.
    private var labelSection: some View {
        Section {
            if !customTags.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: AppTheme.Space.s)], alignment: .leading, spacing: AppTheme.Space.xs) {
                    ForEach(customTags.sorted(), id: \.self) { label in
                        Button {
                            customTags.remove(label)
                        } label: {
                            HStack(spacing: 5) {
                                Text(label).lineLimit(1)
                                Image(systemName: "xmark.circle.fill").font(.caption2)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(AppTheme.accentSoft)
                            .foregroundStyle(AppTheme.accent)
                            .clipShape(Capsule())
                            // The pill stays small; the area that takes the tap does not.
                            .frame(minHeight: AppTheme.tapTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Remove the label %@", label))
                    }
                }
            }
            HStack {
                TextField("Add a label", text: $newCustomTag)
                    .textInputAutocapitalization(.never)
                    .onSubmit(addCustomTag)
                Button("Add", action: addCustomTag)
                    .disabled(newCustomTag.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !suggestedLabels.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppTheme.Space.s) {
                        ForEach(suggestedLabels, id: \.self) { label in
                            Button { customTags.insert(label) } label: {
                                Text(label).font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(AppTheme.raised)
                                    .foregroundStyle(AppTheme.ink)
                                    .clipShape(Capsule())
                                    .frame(minHeight: AppTheme.tapTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        } header: {
            Text("Your own labels")
        } footer: {
            Text("“Kid-friendly”, “cheap”, “freezer”. Rules can be written about any label you add here.")
        }
    }

    /// What the ingredient lines actually became.
    ///
    /// The lines are free text because that is the fastest thing to paste and correct, but
    /// nothing showed what the parser made of them -- so a mis-read amount or an ingredient
    /// filed in the wrong aisle only surfaced later, in the shop.
    private func ingredientPreview(_ resolved: [Ingredient]) -> some View {
        Section {
            if resolved.contains(where: { $0.requiresReview == true }) {
                Text("Check the highlighted ingredient amounts before saving the recipe.").foregroundStyle(AppTheme.warning)
            }
            if resolved.isEmpty {
                Text("Nothing recognized yet.").font(.subheadline).foregroundStyle(AppTheme.muted)
            }
            ForEach(resolved) { ingredient in ingredientRow(ingredient) }
        } header: {
            Text("How that reads")
        } footer: {
            Text("Amounts and aisles are what the shopping list is built from. Change an aisle here if something is filed in the wrong place.")
        }
    }

    /// Amount and name on the first line, the aisle under the name. All three on one line
    /// left about 70 points for the name on a 375-point phone, next to "Frukt og grønt".
    private func ingredientRow(_ ingredient: Ingredient) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(ingredient.amountText())
                .font(.caption.weight(.semibold))
                .foregroundStyle(ingredient.needsAmountReview ? AppTheme.warning : AppTheme.accent)
                .frame(minWidth: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: AppTheme.Space.xxs) {
                Button(ingredient.name) { editingIngredient = ingredient }
                    // Borderless, so the name and the aisle menu in the same row each take
                    // their own taps instead of the row taking both.
                    .buttonStyle(.borderless)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("", selection: Binding(
                    get: { aisleOverrides[ingredient.id] ?? ingredient.aisle },
                    set: { aisleOverrides[ingredient.id] = $0 }
                )) {
                    ForEach(GroceryAisle.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .font(.subheadline)
                .accessibilityLabel(L10n.string("Aisle for %@", ingredient.name))
            }
            Spacer(minLength: 0)
        }
    }

    private var suggestedLabels: [String] {
        store.customTagsInUse.filter { !customTags.contains($0) }
    }

    private func addCustomTag() {
        let cleaned = newCustomTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        customTags.insert(cleaned)
        newCustomTag = ""
    }

    /// A meal already in the library under this name. Only interesting for a new one.
    private var duplicate: Meal? {
        guard existingMeal == nil else { return nil }
        if let id = initialDraft.updatingMealID, let meal = store.meal(id: id) { return meal }
        if case .web(let url) = originalSource {
            // Normalised once, not once for every meal in the library.
            let target = RecipeURLIdentity.normalized(url)
            let match = store.meals.first { meal in
                if case .web(let other) = meal.source { return RecipeURLIdentity.normalized(other) == target }
                return false
            }
            if let match { return match }
        }
        return store.mealNamed(name)
    }

    private var resolvedIngredients: [Ingredient] {
        let base: [Ingredient]
        if let importedIngredients, ingredientText == importedIngredientText {
            base = importedIngredients
        } else {
            let lines = ingredientText.components(separatedBy: .newlines)
            let retained = (importedIngredients ?? []) + (replacement?.ingredients ?? [])
            base = IngredientParser.reconcile(lines: lines, originalLines: retained.map(\.editableLine), ingredients: retained)
        }
        return base.map { original in
            let ingredient = ingredientEdits[original.id] ?? original
            guard let aisle = aisleOverrides[ingredient.id], aisle != ingredient.aisle else { return ingredient }
            var corrected = ingredient
            corrected.aisle = aisle
            return corrected
        }
    }

    private func save() {
        var meal = Meal(
            // Keeps the id when customising a built-in, so the edit overrides the original
            // instead of adding a second copy of it to the library.
            id: replacement?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            subtitle: subtitle,
            emoji: emoji.isEmpty ? "🍽️" : emoji,
            prepMinutes: prepMinutes,
            tags: tags,
            customTags: customTags,
            ingredients: resolvedIngredients,
            defaultServings: servings,
            estimatedCost: replacement?.estimatedCost ?? existingMeal?.estimatedCost,
            instructions: instructionText.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
            source: originalSource == .builtIn ? .manual : originalSource,
            heroImageURL: heroImageURL
        )
        meal.sourceText = initialDraft.sourceText ?? existingMeal?.sourceText
        meal.servingsConfirmed = servingsConfirmed
        meal.activeMinutes = knownActiveTime ? activeMinutes : nil
        meal.parentRecipeID = replacement == nil ? (initialDraft.parentRecipeID ?? duplicate?.id) : replacement?.parentRecipeID
        do {
            meal.sourceImageNames = sourceImages.isEmpty ? (replacement?.sourceImageNames ?? existingMeal?.sourceImageNames)
                : try RecipeLibraryStorage.saveImages(sourceImages, recipeID: meal.id)
        } catch { saveError = error.localizedDescription; return }
        guard store.saveMeal(meal) else { saveError = store.persistenceError; return }
        didSave = true
        RecipeLibraryStorage.removeDraft(initialDraft.id)
        if let id = initialDraft.captureID, let capture = store.pendingCaptures.first(where: { $0.id == id }) { store.discardCapture(capture) }
        dismiss()
    }

    private var isEditingBuiltIn: Bool {
        if case .builtIn = originalSource { return existingMeal != nil }
        return false
    }
}

private struct TagCloud: View {
    @Binding var selected: Set<MealTag>
    let columns = [GridItem(.adaptive(minimum: 120), spacing: AppTheme.Space.s)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: AppTheme.Space.s) {
            ForEach(MealTag.allCases) { tag in
                Button {
                    if selected.contains(tag) { selected.remove(tag) } else { selected.insert(tag) }
                } label: {
                    // The shared chip, filling its grid column.
                    Label(tag.name, systemImage: tag.symbol)
                        .frame(maxWidth: .infinity)
                        .chipStyle(selected: selected.contains(tag))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected.contains(tag) ? [.isSelected] : [])
            }
        }
    }
}
