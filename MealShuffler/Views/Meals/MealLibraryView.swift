import PhotosUI
import SwiftUI

/// The household's cookbook: browsed by picture, narrowed by category, added to from wherever
/// a recipe happens to be.
///
/// It was a one-column list of 40 rows under a full-width "Add recipe" button, with filtering
/// in three places -- chips, a "Filter and sort" link and a "Manage collections" link, the last
/// two as plain blue text -- and a five-item menu whose longest label wrapped mid-word
/// ("oppskriftste-kst"). Picking dinner is a visual decision, so the dishes are a grid; the
/// rare filters sit behind one icon; and adding is a sheet of five short, parallel sources.
struct MealLibraryView: View {
    /// One value drives what is presented.
    ///
    /// Four booleans and two payload properties used to coordinate two sheets, and handing
    /// off from the link importer to the editor needed a 250ms timer to let the first sheet
    /// finish dismissing -- timing-dependent, and wrong on a slow device or with reduced
    /// motion. Changing the item swaps the sheet directly.
    private enum LibrarySheet: Identifiable {
        case addSource
        case editor(existing: Meal?, draft: ImportedRecipeDraft)
        case linkImport
        case paste(ImportedRecipeDraft)
        case detail(Meal)
        case photos(ImportedRecipeDraft)
        case capture(CapturedRecipe)
        case addToWeek(Meal)

        var id: String {
            switch self {
            case .addSource: "add"
            case .editor(_, let draft): "editor-\(draft.id)"
            case .linkImport: "link"
            case .paste: "paste"
            case .detail(let meal): "detail-\(meal.id)"
            case .photos: "photos"
            case .capture(let capture): "capture-\(capture.id)"
            case .addToWeek(let meal): "add-to-week-\(meal.id)"
            }
        }
    }

    /// Something full-screen to open once the add sheet has gone: the camera and the photo
    /// picker cannot be presented over a sheet that is still dismissing.
    private enum AfterDismiss { case scan, photos }

    @Environment(AppStore.self) private var store

    @State private var searchText = ""
    @State private var filter: MealFilter = .all
    @State private var category: MealTag?
    @State private var collection: String?
    @State private var reviewOnly = false
    @State private var sortOrder = 0
    @State private var customLabel: String?
    @State private var quickOnly = false
    @State private var sheet: LibrarySheet?
    @State private var afterDismiss: AfterDismiss?
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var drafts: [ImportedRecipeDraft] = []
    @State private var importError: String?
    @State private var isImportingPhoto = false
    @State private var isScanning = false
    @State private var isPickingPhotos = false
    @State private var showingCollections = false
    @State private var showingFreezer = false
    @State private var showingHistory = false
    @State private var showingRecipeFiles = false
    /// "Add to the week" from an open recipe, presented over it.
    @State private var addingToWeek: Meal?
    /// A recipe waiting for "Delete" to be confirmed, from a card's menu or from the open
    /// recipe. Deleting used to be one unconfirmed tap, one row under "Send to a friend".
    @State private var pendingDeletion: Meal?
    @State private var pendingDetailDeletion: Meal?
    @State private var draftToDiscard: ImportedRecipeDraft?
    /// The recipe being read again from its website, so the control can show it.
    @State private var updatingSourceID: UUID?
    /// Shown over the open recipe; an alert on the library underneath the sheet never showed.
    @State private var detailError: String?
    @AppStorage("meals.layout") private var layout: LibraryLayout = .grid

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The card picture grows a little with the text, so a two-line name is not squeezed
    /// under a picture sized for the smallest text.
    @ScaledMetric(relativeTo: .subheadline) private var cardArtwork: CGFloat = 112

    /// Two columns, or one at the accessibility text sizes, where two cards side by side
    /// leave each name a word per line.
    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: AppTheme.Space.m), count: count)
    }

    private var filteredMeals: [Meal] {
        let collectionIDs = collection.flatMap { store.householdTools.collections[$0] }
        let matches: [Meal] = store.meals.filter { meal in
            matchesFilters(meal, collectionIDs: collectionIDs)
        }
        let lastCooked: [UUID: Date] = sortOrder == 3 ? store.lastCookedByMeal : [:]
        return matches.sorted { left, right in
            comesBefore(left, right, lastCooked: lastCooked)
        }
    }

    private func matchesFilters(_ meal: Meal, collectionIDs: Set<UUID>?) -> Bool {
        guard filter.matches(meal, favorites: store.favoriteMealIDs),
              meal.matches(searchText: searchText) else { return false }
        if let category, !meal.tags.contains(category) { return false }
        if collection != nil, collectionIDs?.contains(meal.id) != true { return false }
        if let customLabel, !meal.customTags.contains(customLabel) { return false }
        if quickOnly, meal.prepMinutes <= 0 || meal.prepMinutes > 30 { return false }
        if reviewOnly {
            let needsReview = meal.servingsConfirmed == false || meal.prepMinutes <= 0
                || meal.ingredients.contains(where: { $0.needsAmountReview })
            if !needsReview { return false }
        }
        return true
    }

    private func comesBefore(_ left: Meal, _ right: Meal, lastCooked: [UUID: Date]) -> Bool {
        switch sortOrder {
        case 1:
            let leftMinutes = left.prepMinutes > 0 ? left.prepMinutes : Int.max
            let rightMinutes = right.prepMinutes > 0 ? right.prepMinutes : Int.max
            return leftMinutes < rightMinutes
        case 2:
            return left.updatedAt > right.updatedAt
        case 3:
            let leftDate = lastCooked[left.id] ?? Date.distantPast
            let rightDate = lastCooked[right.id] ?? Date.distantPast
            return leftDate < rightDate
        default:
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    /// Shelves are for browsing; while searching or filtering they only get in the way.
    private var isBrowsing: Bool {
        searchText.isEmpty && filter == .all && category == nil && collection == nil
            && customLabel == nil && !quickOnly && !reviewOnly
    }

    private var hasExtraFilters: Bool {
        // Only what the filter menu holds. Sorting sits in the layout menu and is not a filter.
        collection != nil || customLabel != nil || reviewOnly
    }

    var body: some View {
        libraryContent
            .appBackground()
            .navigationTitle("Meals")
            .searchable(text: $searchText, prompt: "Search meals")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { sheet = .addSource } label: {
                        if isImportingPhoto { ProgressView() } else { Image(systemName: "plus") }
                    }
                    .disabled(isImportingPhoto)
                    .accessibilityLabel("Add recipe")
                    .accessibilityIdentifier("meals.add")
                }
                ToolbarItem(placement: .topBarTrailing) { placesMenu }
            }
            .sheet(item: $sheet, onDismiss: {
                reloadDrafts()
                switch afterDismiss {
                case .scan: isScanning = true
                case .photos: isPickingPhotos = true
                case nil: break
                }
                afterDismiss = nil
            }) { presented in
                sheetContent(presented)
            }
            .fullScreenCover(isPresented: $isScanning) { scanner }
            .photosPicker(isPresented: $isPickingPhotos, selection: $photoItems, maxSelectionCount: 5, matching: .images)
            .alert("Import stopped", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(importError ?? L10n.string("Unknown error"))
            }
            .confirmationDialog(
                deletionTitle(pendingDeletion),
                isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { meal in
                deletionButtons(meal, closesRecipe: false)
            } message: { _ in
                Text("It is taken off the week plan. You can restore it under Recipe files → Recently deleted.")
            }
            .confirmationDialog(
                "Delete this draft?",
                isPresented: Binding(get: { draftToDiscard != nil }, set: { if !$0 { draftToDiscard = nil } }),
                titleVisibility: .visible,
                presenting: draftToDiscard
            ) { draft in
                Button("Delete", role: .destructive) {
                    RecipeLibraryStorage.removeDraft(draft.id)
                    reloadDrafts()
                }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear {
                reloadDrafts()
                clearStaleFilters()
            }
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty else { return }
                Task { @MainActor in await importPhotos(items) }
            }
    }

    private var libraryContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppTheme.Space.l) {
                ForEach(drafts) { draft in draftRow(draft) }
                if !store.pendingCaptures.isEmpty { sharedCard }

                // Favourites and Mine are the first chips; the segmented control above them
                // made five rows of controls before the first recipe.
                chipRow

                if isBrowsing {
                    shelves
                }

                // Filtered and sorted once per render; the heading's count read it a second time.
                let meals = filteredMeals
                HStack(alignment: .firstTextBaseline) {
                    Text(isBrowsing ? L10n.string("All meals") : L10n.string("%ld meals", meals.count))
                        .font(AppTheme.Typography.section).foregroundStyle(AppTheme.ink)
                    Spacer()
                    layoutMenu
                }

                if meals.isEmpty {
                    emptyState
                } else if layout == .grid {
                    LazyVGrid(columns: columns, spacing: AppTheme.Space.m) {
                        ForEach(meals) { meal in mealCard(meal) }
                    }
                } else {
                    mealList(meals)
                }
                Color.clear.frame(height: AppTheme.Space.xl)
            }
            .padding(.horizontal, AppTheme.Space.screen)
            .padding(.top, AppTheme.Space.s)
        }
        .navigationDestination(isPresented: $showingCollections) { RecipeCollectionsView() }
        .navigationDestination(isPresented: $showingFreezer) { FreezerView() }
        .navigationDestination(isPresented: $showingHistory) { MealHistoryView() }
        .navigationDestination(isPresented: $showingRecipeFiles) { LibraryTransferView() }
    }

    // MARK: - Filters

    /// Categories as chips, with the rare filters behind one icon at the start.
    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.Space.s) {
                filterMenu
                ForEach([MealFilter.favourites, MealFilter.mine]) { option in
                    Button {
                        withAnimation(.snappy) { filter = filter == option ? .all : option }
                    } label: {
                        Text(option.name).chipStyle(selected: filter == option)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == option ? [.isButton, .isSelected] : [.isButton])
                }
                Button {
                    withAnimation(.snappy) { quickOnly.toggle() }
                } label: {
                    Label("30 min or less", systemImage: "bolt")
                        .chipStyle(selected: quickOnly)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(quickOnly ? [.isButton, .isSelected] : [.isButton])
                ForEach(MealTag.allCases.filter { $0 != .quick }) { tag in
                    Button {
                        withAnimation(.snappy) { category = category == tag ? nil : tag }
                    } label: {
                        Text(tag.name).chipStyle(selected: category == tag)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(category == tag ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.vertical, AppTheme.Space.xxs)
        }
        .scrollClipDisabled()
    }

    private var filterMenu: some View {
        Menu {
            Picker("Collection", selection: $collection) {
                Text("All").tag(nil as String?)
                ForEach(store.householdTools.collections.keys.sorted(), id: \.self) { name in
                    Text(name).tag(name as String?)
                }
            }
            Picker("Label", selection: $customLabel) {
                Text("All").tag(nil as String?)
                ForEach(store.customTagsInUse, id: \.self) { name in Text(name).tag(name as String?) }
            }
            Toggle("Needs review", isOn: $reviewOnly)
        } label: {
            Image(systemName: hasExtraFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .chipStyle(selected: hasExtraFilters)
        }
        .accessibilityLabel("More filters")
    }

    /// Pictures, a list, or names only: a library of 80 recipes is a long scroll as a grid
    /// when the household already knows what it is looking for.
    /// Sorting lives here too, so one icon holds "how the list looks" -- a separate "Sort"
    /// control beside it was one more thing in the row, and smaller than a finger.
    private var layoutMenu: some View {
        Menu {
            Picker("View", selection: $layout) {
                ForEach(LibraryLayout.allCases) { option in
                    Label(option.name, systemImage: option.symbol).tag(option)
                }
            }
            Divider()
            Picker("Sort", selection: $sortOrder) {
                Text("Name").tag(0)
                Text("Quickest first").tag(1)
                Text("Recently updated").tag(2)
                Text("Longest since cooked").tag(3)
            }
        } label: {
            Image(systemName: layout.symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
                .iconButtonFrame()
        }
        .accessibilityLabel(L10n.string("View: %@", layout.name))
        .accessibilityIdentifier("meals.layout")
    }

    /// The places that belong to the cookbook but are not filters: what was cooked, the
    /// household's collections, the freezer, and recipe files in and out. Collections and the
    /// freezer used to sit inside the filter menu; history was only reachable from a shelf that
    /// shows while browsing, once something had been cooked.
    private var placesMenu: some View {
        Menu {
            Button { showingHistory = true } label: { Label("History", systemImage: "clock.arrow.circlepath") }
            Button { showingCollections = true } label: { Label("Collections", systemImage: "folder") }
            // Always reachable, because the freezer screen is also where a batch is added.
            Button { showingFreezer = true } label: { Label("Freezer", systemImage: "snowflake") }
            Button { showingRecipeFiles = true } label: {
                Label("Recipe files", systemImage: "square.and.arrow.up.on.square")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.string("More in Meals"))
        .accessibilityIdentifier("meals.more")
    }

    // MARK: - Shelves

    /// "What have we not had in a while" -- the question History used to answer from a link
    /// below the week -- and what is waiting in the freezer.
    @ViewBuilder private var shelves: some View {
        let lastCooked = store.lastCookedByMeal
        let rotation = store.meals
            .filter { lastCooked[$0.id] != nil }
            .sorted { (lastCooked[$0.id] ?? .distantPast) < (lastCooked[$1.id] ?? .distantPast) }
            .prefix(8)
        if !rotation.isEmpty {
            VStack(alignment: .leading, spacing: AppTheme.Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Longest since cooked").font(AppTheme.Typography.section).foregroundStyle(AppTheme.ink)
                    Spacer()
                    NavigationLink { MealHistoryView() } label: {
                        Text("History").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.accent)
                            .frame(minHeight: AppTheme.tapTarget)
                            .contentShape(Rectangle())
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AppTheme.Space.m) {
                        ForEach(Array(rotation)) { meal in
                            mealCard(meal, note: lastCooked[meal.id].map {
                                L10n.string("Cooked %@", $0.formatted(.relative(presentation: .named)))
                            })
                            .frame(width: 150)
                        }
                    }
                    .padding(.vertical, AppTheme.Space.xxs)
                }
                .scrollClipDisabled()
            }
        }
        if !store.householdTools.freezer.isEmpty {
            NavigationLink { FreezerView() } label: {
                HStack(spacing: AppTheme.Space.m) {
                    Image(systemName: "snowflake")
                        .font(.title3).foregroundStyle(AppTheme.categoryFish)
                        .frame(width: AppTheme.tapTarget, height: AppTheme.tapTarget)
                        .background(AppTheme.categoryFish.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: AppTheme.chipRadius, style: .continuous))
                    VStack(alignment: .leading, spacing: AppTheme.Space.xxs) {
                        Text("In the freezer").font(.headline).foregroundStyle(AppTheme.ink)
                        Text(store.householdTools.freezer.map(\.recipe.name).joined(separator: ", "))
                            .font(.caption).foregroundStyle(AppTheme.muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(AppTheme.muted)
                }
                .padding(AppTheme.Space.m)
                .mealCard()
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Cards

    private func mealCard(_ meal: Meal, note: String? = nil) -> some View {
        let isFavorite = store.favoriteMealIDs.contains(meal.id)
        return ZStack(alignment: .topTrailing) {
            Button { sheet = .detail(meal) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    MealArtwork(meal: meal)
                        .frame(height: min(cardArtwork, 160))
                        .clipped()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(meal.name)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                        Text(note ?? cardMetadata(meal))
                            .font(.caption).foregroundStyle(AppTheme.muted).lineLimit(1)
                    }
                    .padding(AppTheme.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .mealCard()
            }
            .buttonStyle(.plain)
            .contextMenu { mealActions(meal) }
            .accessibilityLabel(L10n.string("View recipe: %@", meal.name))

            // Beside the card rather than inside it: a button inside a button's label does
            // not reliably get its own taps.
            Button { store.toggleFavorite(meal) } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isFavorite ? AppTheme.destructive : AppTheme.ink)
                    .frame(width: 32, height: 32)
                    .background(AppTheme.surface.opacity(0.92))
                    .clipShape(Circle())
                    .frame(width: AppTheme.tapTarget, height: AppTheme.tapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFavorite ? L10n.string("Remove favorite") : L10n.string("Mark as favorite"))
        }
    }

    private func mealList(_ meals: [Meal]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(meals.enumerated()), id: \.element.id) { index, meal in
                if index > 0 { Divider().padding(.leading, layout == .list ? 66 : AppTheme.Space.l) }
                MealRow(
                    meal: meal,
                    isFavorite: store.favoriteMealIDs.contains(meal.id),
                    showsThumbnail: layout == .list,
                    openMeal: { sheet = .detail(meal) },
                    toggleFavorite: { store.toggleFavorite(meal) }
                )
                .contextMenu { mealActions(meal) }
            }
        }
        .mealCard()
    }

    private func cardMetadata(_ meal: Meal) -> String {
        var parts: [String] = []
        if meal.prepMinutes > 0 { parts.append(L10n.string("%ld min", meal.prepMinutes)) }
        if !meal.isBuiltIn { parts.append(L10n.string("Your own")) }
        return parts.isEmpty ? L10n.string("Time not specified") : parts.joined(separator: " · ")
    }

    private func reloadDrafts() {
        drafts = RecipeLibraryStorage.drafts()
    }

    private func draftRow(_ draft: ImportedRecipeDraft) -> some View {
        HStack(spacing: AppTheme.Space.s) {
            Label(draft.name.isEmpty ? L10n.string("Unfinished recipe") : draft.name, systemImage: "doc.badge.clock")
                .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink).lineLimit(1)
            Spacer()
            Button("Resume") { resumeDraft(draft) }
                .buttonStyle(.secondary)
            // Asks first: it sits beside "Resume", and a draft can hold five scanned pages.
            Button { draftToDiscard = draft } label: {
                Image(systemName: "xmark").foregroundStyle(AppTheme.muted).iconButtonFrame()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Discard")
        }
        .padding(.leading, AppTheme.Space.l)
        .padding(.vertical, AppTheme.Space.xs)
        .mealCard()
    }

    /// A draft that is nothing but its source goes back to the screen that reads it; one the
    /// editor has already filled opens in the editor, so reading again cannot overwrite edits.
    private func resumeDraft(_ draft: ImportedRecipeDraft) {
        let hasContent = !draft.name.isEmpty
            || draft.ingredientLines.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            || draft.instructions.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !hasContent, !draft.sourceImages.isEmpty { sheet = .photos(draft) }
        else if !hasContent, draft.sourceText != nil { sheet = .paste(draft) }
        else { sheet = .editor(existing: nil, draft: draft) }
    }

    @ViewBuilder private func mealActions(_ meal: Meal) -> some View {
        Button { sheet = .addToWeek(meal) } label: {
            Label("Add to the week", systemImage: "calendar.badge.plus")
        }
        Button(store.favoriteMealIDs.contains(meal.id)
            ? L10n.string("Remove favorite")
            : L10n.string("Mark as favorite")) {
            store.toggleFavorite(meal)
        }
        if let link = BringExport.deeplink(for: meal, servings: store.householdSize) {
            Link(destination: link) { Label("Add to Bring!", systemImage: "cart.badge.plus") }
        }
        RecipeShareMenuItem(meal: meal, household: store.household.name)
        ResetToOriginalMenuItem(meal: meal) { store.resetRecipeToOriginal(meal) }
        Divider()
        Button(meal.isBuiltIn ? L10n.string("Hide recipe") : L10n.string("Delete"), role: .destructive) {
            pendingDeletion = meal
        }
    }

    private func deletionTitle(_ meal: Meal?) -> String {
        guard let meal else { return "" }
        return meal.isBuiltIn ? L10n.string("Hide “%@”?", meal.name) : L10n.string("Delete “%@”?", meal.name)
    }

    @ViewBuilder private func deletionButtons(_ meal: Meal, closesRecipe: Bool) -> some View {
        Button(meal.isBuiltIn ? L10n.string("Hide recipe") : L10n.string("Delete"), role: .destructive) {
            if closesRecipe { sheet = nil }
            store.deleteMeal(meal)
        }
        Button("Cancel", role: .cancel) {}
    }

    @ViewBuilder private func sheetContent(_ presented: LibrarySheet) -> some View {
        switch presented {
        case .addSource:
            AddRecipeSheet(canScan: DocumentScannerView.isAvailable) { source in
                switch source {
                case .link: sheet = .linkImport
                case .paste: sheet = .paste(ImportedRecipeDraft())
                // Servings typed by hand are the household's own number; asking them to tick
                // "checked" as well, before "Save" would work, made no sense.
                case .write: sheet = .editor(existing: nil, draft: ImportedRecipeDraft(servingsConfirmed: true))
                case .scan: afterDismiss = .scan; sheet = nil
                case .photos: afterDismiss = .photos; sheet = nil
                }
            }
            // Large too: at the bigger text sizes the five sources do not fit half a screen.
            .presentationDetents([.medium, .large])
        case .capture(let capture):
            CapturedRecipeImportView(capture: capture) { draft in
                sheet = .editor(existing: nil, draft: draft)
            } cancel: { sheet = nil }
        case .editor(let existing, let draft):
            RecipeEditorView(existingMeal: existing, draft: draft).environment(store)
        case .linkImport:
            RecipeLinkImportView { draft in sheet = .editor(existing: nil, draft: draft) }
        case .paste(let draft):
            PasteRecipeView(draft: draft) { imported in sheet = .editor(existing: nil, draft: imported) }
        case .photos(let draft):
            PhotoRecipeImportView(draft: draft) { imported in sheet = .editor(existing: nil, draft: imported) }
        case .detail(let meal):
            MealDetailView(meal: meal, actions: AnyView(detailActions(meal)))
        case .addToWeek(let meal):
            AddToWeekSheet(meal: meal) { sheet = nil }
                .environment(store)
                .presentationDetents([.medium, .large])
        }
    }

    /// One main action -- put it in the week -- and the rest behind "More".
    private func detailActions(_ meal: Meal) -> some View {
        HStack(spacing: AppTheme.Space.s) {
            Button { addingToWeek = meal } label: {
                Label("Add to the week", systemImage: "calendar.badge.plus")
            }
            .buttonStyle(.primary)
            .accessibilityIdentifier("meals.addToWeek")
            Button { sheet = .editor(existing: meal, draft: ImportedRecipeDraft()) } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.icon)
            .accessibilityLabel("Edit")
            moreActions(meal)
        }
        .padding(.horizontal, AppTheme.Space.l)
        .padding(.vertical, AppTheme.Space.s)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .sheet(item: $addingToWeek) { meal in
            AddToWeekSheet(meal: meal) { addingToWeek = nil; sheet = nil }
                .environment(store)
                .presentationDetents([.medium, .large])
        }
        // Attached here, inside the recipe sheet, so they show over the open recipe.
        .confirmationDialog(
            deletionTitle(pendingDetailDeletion),
            isPresented: Binding(get: { pendingDetailDeletion != nil }, set: { if !$0 { pendingDetailDeletion = nil } }),
            titleVisibility: .visible,
            presenting: pendingDetailDeletion
        ) { meal in
            deletionButtons(meal, closesRecipe: true)
        } message: { _ in
            Text("It is taken off the week plan. You can restore it under Recipe files → Recently deleted.")
        }
        .alert("Import stopped", isPresented: Binding(
            get: { detailError != nil },
            set: { if !$0 { detailError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(detailError ?? L10n.string("Unknown error"))
        }
    }

    private func moreActions(_ meal: Meal) -> some View {
        let isUpdating = updatingSourceID == meal.id
        return Menu {
            RecipeShareMenuItem(meal: meal, household: store.household.name)
            Button("Save as a variant") { createVariant(of: meal) }
            if case .web(let url) = meal.source {
                Button("Update from source") { Task { @MainActor in await updateFromSource(meal, url: url) } }
                    .disabled(updatingSourceID != nil)
            }
            collectionMenu(meal)
            revisionActions(meal)
            Divider()
            Button(meal.isBuiltIn ? L10n.string("Hide recipe") : L10n.string("Delete"), role: .destructive) {
                pendingDetailDeletion = meal
            }
        } label: {
            // The menu closes as soon as "Update from source" is chosen, so the fetch shows
            // on the button that opened it.
            Group {
                if isUpdating { ProgressView() } else { Image(systemName: "ellipsis") }
            }
            .font(.body.weight(.semibold))
            .frame(width: AppTheme.tapTarget, height: AppTheme.tapTarget)
            .background(AppTheme.raised)
            .foregroundStyle(AppTheme.ink)
            .clipShape(Circle())
        }
        .disabled(isUpdating)
        .accessibilityLabel(isUpdating ? L10n.string("Updating from source") : L10n.string("More"))
    }

    /// The household's collections, ticked where this recipe is in them. A collection could
    /// only be filled from its own screen before, from an unsearchable list of every recipe.
    @ViewBuilder private func collectionMenu(_ meal: Meal) -> some View {
        let titles = store.householdTools.collections.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if !titles.isEmpty {
            Menu {
                ForEach(titles, id: \.self) { title in
                    Toggle(title, isOn: Binding(
                        get: { store.isInCollection(meal, title: title) },
                        set: { store.setCollectionMembership(meal, title: title, included: $0) }
                    ))
                }
            } label: {
                Label("Add to collection", systemImage: "folder.badge.plus")
            }
        }
    }

    private func revisionActions(_ meal: Meal) -> some View {
        let revisions = Array(RecipeLibraryStorage.revisions(for: meal.id).enumerated())
        return ForEach(revisions, id: \.offset) { revision in
            let previous = revision.element
            Button(L10n.string("Restore version from %@", previous.updatedAt.formatted())) {
                if store.saveMeal(previous) { sheet = .detail(previous) }
            }
        }
    }

    private func createVariant(of meal: Meal) {
        var draft = ImportedRecipeDraft(name: meal.name, subtitle: meal.subtitle, emoji: meal.emoji,
            prepMinutes: meal.prepMinutes, servings: meal.defaultServings,
            ingredientLines: meal.ingredients.map(\.editableLine), instructions: meal.instructions,
            tags: meal.tags, customTags: meal.customTags, parsedIngredients: meal.ingredients,
            needsReview: true, source: meal.source, servingsConfirmed: true)
        draft.sourceText = meal.sourceText
        draft.sourceImages = (meal.sourceImageNames ?? []).compactMap { RecipeLibraryStorage.image(named: $0) }
        draft.heroImageURL = meal.heroImageURL
        draft.activeMinutes = meal.activeMinutes
        draft.parentRecipeID = meal.id
        sheet = .editor(existing: nil, draft: draft)
    }

    private func updateFromSource(_ meal: Meal, url: URL) async {
        guard updatingSourceID == nil else { return }
        updatingSourceID = meal.id
        defer { updatingSourceID = nil }
        do {
            var draft = try await RecipeCapture.urlExtractor.extract(from: url)
            draft.updatingMealID = meal.id
            draft.customTags = meal.customTags
            store.confirmation = L10n.string("Read again from the website. Check it, then save.")
            sheet = .editor(existing: nil, draft: draft)
        } catch { detailError = error.localizedDescription }
    }

    private var scanner: some View {
        DocumentScannerView(
            scanned: { pages in
                isScanning = false
                guard !pages.isEmpty else { return }
                Task { @MainActor in await importScan(pages) }
            },
            cancelled: { isScanning = false }
        )
        .ignoresSafeArea()
    }

    /// What the share extension left behind, waiting to be turned into meals.
    private var sharedCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.m) {
            Label(
                store.pendingCaptures.count == 1
                    ? L10n.string("1 recipe shared to Meal Shuffler")
                    : L10n.string("%ld recipes shared to Meal Shuffler", store.pendingCaptures.count),
                systemImage: "tray.and.arrow.down"
            )
            .font(.headline).foregroundStyle(AppTheme.ink)

            ForEach(store.pendingCaptures) { capture in
                HStack(spacing: AppTheme.Space.s) {
                    Text(capture.summary)
                        .font(.subheadline).foregroundStyle(AppTheme.muted).lineLimit(1)
                    Spacer(minLength: AppTheme.Space.s)
                    Button("Add") { sheet = .capture(capture) }
                        .buttonStyle(.secondary)
                    Button { store.discardCapture(capture) } label: {
                        Image(systemName: "xmark").iconButtonFrame()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.muted)
                    .accessibilityLabel(L10n.string("Discard"))
                }
            }
        }
        .padding(AppTheme.Space.l)
        .mealCard()
    }

    private var emptyState: some View {
        VStack(spacing: AppTheme.Space.s) {
            Image(systemName: searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.largeTitle).foregroundStyle(AppTheme.accent)
            Text(emptyTitle)
                .font(.headline).foregroundStyle(AppTheme.ink).multilineTextAlignment(.center)
            Text(emptyDetail)
                .font(.subheadline).foregroundStyle(AppTheme.muted).multilineTextAlignment(.center)
            if searchText.isEmpty && hasNarrowingFilters {
                Button("Reset filters", action: resetFilters)
                    .buttonStyle(.secondary)
                    .padding(.top, AppTheme.Space.xs)
            } else {
                Button("Add recipe") { sheet = .addSource }
                    .buttonStyle(.secondary)
                    .padding(.top, AppTheme.Space.xs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(AppTheme.Space.xl)
        .mealCard()
    }

    /// Anything beyond All / Favourites / Mine. With one of these on, "No meals yet" and advice
    /// to add one from Safari described a library that was not empty at all.
    private var hasNarrowingFilters: Bool {
        category != nil || quickOnly || collection != nil || customLabel != nil || reviewOnly
    }

    private func resetFilters() {
        withAnimation(.snappy) {
            filter = .all
            category = nil
            quickOnly = false
            collection = nil
            customLabel = nil
            reviewOnly = false
        }
    }

    /// A collection deleted, or a label no recipe uses any more, would otherwise go on
    /// filtering out everything.
    private func clearStaleFilters() {
        if let collection, store.householdTools.collections[collection] == nil { self.collection = nil }
        if let customLabel, !store.customTagsInUse.contains(customLabel) { self.customLabel = nil }
    }

    private var emptyTitle: String {
        if !searchText.isEmpty { return L10n.string("No meals match “%@”", searchText) }
        if hasNarrowingFilters { return L10n.string("No meals match these filters") }
        return switch filter {
        case .favourites: L10n.string("No favorites yet")
        case .mine: L10n.string("No meals of your own yet")
        case .all: L10n.string("No meals yet")
        }
    }

    private var emptyDetail: String {
        if !searchText.isEmpty { return L10n.string("Try another word, or add it as a new meal.") }
        if hasNarrowingFilters { return L10n.string("Remove a filter to see more.") }
        return switch filter {
        case .favourites: L10n.string("Tap the heart on a meal to keep it close.")
        case .mine: L10n.string("Add one, or share a recipe into the app from Safari.")
        case .all: L10n.string("Add one, or share a recipe into the app from Safari.")
        }
    }

    /// A scan can be several pages of one recipe, which is why it is not the photo path.
    /// More than five pages keeps the first five and says so; it used to throw every page away.
    private func importScan(_ pages: [Data]) async {
        if pages.count > 5 { store.confirmation = L10n.string("Only the first five pages were kept.") }
        sheet = .photos(ImportedRecipeDraft(source: .photo, sourceImages: Array(pages.prefix(5))))
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        isImportingPhoto = true
        defer { isImportingPhoto = false; photoItems = [] }
        do {
            var images: [Data] = []
            for item in items {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw RecipeImportError.unreadableImage }
                // Redrawing a large photo is too slow for the main thread.
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try RecipeImagePreparation.prepare(data)
                }.value
                images.append(prepared)
            }
            sheet = .photos(ImportedRecipeDraft(source: .photo, sourceImages: images))
        } catch {
            importError = error.localizedDescription
        }
    }
}

/// Where a recipe can come from, as five short, parallel choices.
///
/// The menu this replaces had uneven verb phrases, and its longest label -- "Lim inn
/// oppskriftstekst", one Norwegian compound -- hyphenated mid-word in a narrow menu.
struct AddRecipeSheet: View {
    enum Source { case link, paste, scan, photos, write }

    @Environment(\.dismiss) private var dismiss
    let canScan: Bool
    let choose: (Source) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Space.m) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: AppTheme.Space.s), GridItem(.flexible(), spacing: AppTheme.Space.s)],
                              spacing: AppTheme.Space.s) {
                        tile(.link, title: L10n.string("From a link"), detail: L10n.string("Recipe sites and blogs"), symbol: "link")
                        tile(.paste, title: L10n.string("Paste text"), detail: L10n.string("From a message or a note"), symbol: "doc.on.clipboard")
                        if canScan {
                            tile(.scan, title: L10n.string("Scan pages"), detail: L10n.string("A cookbook, up to five pages"), symbol: "doc.viewfinder")
                        }
                        tile(.photos, title: L10n.string("From photos"), detail: L10n.string("Screenshots and pictures"), symbol: "photo")
                    }
                    Button { choose(.write) } label: {
                        Label("Write it yourself", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.secondaryFullWidth)
                    Text("Tip: in Safari, tap Share and choose Meal Shuffler.")
                        .font(.caption).foregroundStyle(AppTheme.muted)
                        .frame(maxWidth: .infinity)
                }
                .padding(AppTheme.Space.l)
            }
            .navigationTitle("Add recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("addRecipe.cancel") }
            }
        }
    }

    private func tile(_ source: Source, title: String, detail: String, symbol: String) -> some View {
        Button { choose(source) } label: {
            VStack(alignment: .leading, spacing: AppTheme.Space.xs) {
                Image(systemName: symbol).font(.title3).foregroundStyle(AppTheme.accent)
                Text(title).font(.headline).foregroundStyle(AppTheme.ink)
                Text(detail).font(.caption).foregroundStyle(AppTheme.muted)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppTheme.Space.m)
            .background(AppTheme.background)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct PhotoRecipeImportView: View {
    /// One page, decoded once. The pages used to be decoded from their data on every render,
    /// so every keystroke in the note decoded up to five full photos.
    private struct Page: Identifiable {
        let id = UUID()
        let data: Data
        var preview: UIImage?
    }

    /// What restarts the autosave: the note and the page order, not five photos compared byte
    /// for byte on every render.
    private struct AutosaveKey: Equatable {
        var note: String
        var order: [UUID]
    }

    @Environment(\.dismiss) private var dismiss
    @State private var pages: [Page]
    private let sourceDraft: ImportedRecipeDraft
    @State private var handedOff = false
    @State private var discarded = false
    let imported: (ImportedRecipeDraft) -> Void
    @State private var note = ""
    @State private var isReading = false
    @State private var errorMessage: String?
    @State private var readingTask: Task<Void, Never>?

    init(draft: ImportedRecipeDraft, imported: @escaping (ImportedRecipeDraft) -> Void) {
        sourceDraft = draft
        _pages = State(initialValue: draft.sourceImages.map { Page(data: $0) })
        _note = State(initialValue: draft.sourceText ?? "")
        self.imported = imported
    }

    private var images: [Data] { pages.map(\.data) }

    private var pendingDraft: ImportedRecipeDraft {
        var draft = sourceDraft
        draft.sourceImages = images
        draft.sourceText = note
        return draft
    }

    /// Opened from a draft card in the library: this screen always saves its note with it.
    private var isResumedDraft: Bool { sourceDraft.sourceText != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("Recipe pages") {
                    ForEach(pages) { page in
                        if let preview = page.preview { Image(uiImage: preview).resizable().scaledToFit() }
                    }
                    .onMove { pages.move(fromOffsets: $0, toOffset: $1) }
                    Text("Drag pages into reading order.").font(.caption)
                }
                .environment(\.editMode, .constant(.active))
                Section("Additional context") {
                    TextField("For example: these pages make one recipe for six", text: $note, axis: .vertical)
                    Text("Photograph the written recipe. A finished dish does not reveal exact ingredients or quantities.").font(.caption)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(AppTheme.warning) }
                Button("Read recipe") {
                    isReading = true
                    readingTask = Task {
                        defer { isReading = false }
                        do {
                            try RecipeLibraryStorage.saveDraft(pendingDraft)
                            var draft = try await RecipeCapture.extract(fromImages: images, note: note)
                            try Task.checkCancellation()
                            draft.id = sourceDraft.id
                            try RecipeLibraryStorage.saveDraft(draft)
                            handedOff = true
                            imported(draft)
                        } catch is CancellationError { }
                        catch { errorMessage = error.localizedDescription }
                    }
                }.disabled(isReading)
                if isReading { ProgressView() }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("Read recipe photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
        .onAppear(perform: decodePreviews)
        .task(id: AutosaveKey(note: note, order: pages.map(\.id))) {
            do {
                try await Task.sleep(for: .milliseconds(500))
                if !handedOff && !discarded { try RecipeLibraryStorage.saveDraft(pendingDraft) }
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
        .onDisappear {
            readingTask?.cancel()
            if !handedOff && !discarded { do { try RecipeLibraryStorage.saveDraft(pendingDraft) } catch { errorMessage = error.localizedDescription } }
        }
    }

    private func decodePreviews() {
        for index in pages.indices where pages[index].preview == nil {
            pages[index].preview = UIImage(data: pages[index].data)
        }
    }

    /// Cancel leaves no draft behind: the autosave and the save on closing used to keep one
    /// anyway. A draft resumed from the library stays as it was saved.
    private func cancel() {
        discarded = true
        readingTask?.cancel()
        if !isResumedDraft { RecipeLibraryStorage.removeDraft(sourceDraft.id) }
        dismiss()
    }
}

private struct RecipeLinkImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var isLoading = false
    @State private var importTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @FocusState private var fieldFocused: Bool
    let imported: (ImportedRecipeDraft) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Recipe link") {
                    HStack(spacing: AppTheme.Space.s) {
                        TextField("https://…", text: $urlText)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($fieldFocused)
                            .onSubmit(startImport)
                        // Paste and fetch in one tap. It took eight or nine taps to bring a
                        // recipe in from a link; the system paste button also asks no
                        // "Allow Paste" question.
                        PasteButton(payloadType: String.self) { strings in
                            guard let first = strings.first else { return }
                            Task { @MainActor in
                                urlText = first.trimmingCharacters(in: .whitespacesAndNewlines)
                                startImport()
                            }
                        }
                        .labelStyle(.iconOnly)
                        .tint(AppTheme.accent)
                    }
                    Text("We read the standard format used by most recipe sites. You can always review the content before saving.")
                        .font(.caption).foregroundStyle(AppTheme.muted)
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(AppTheme.warning) }
                }
                Section {
                    Button(action: startImport) {
                        HStack {
                            Text("Fetch recipe")
                            if isLoading { ProgressView().padding(.leading, AppTheme.Space.xs) }
                        }
                    }
                    .buttonStyle(.primary)
                    .disabled(isLoading || urlText.isEmpty)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .onDisappear { importTask?.cancel() }
            .navigationTitle("Import from link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task {
            // Focusing at once does not take while the sheet is still sliding up.
            try? await Task.sleep(for: .milliseconds(400))
            fieldFocused = true
        }
    }

    private func startImport() {
        guard !isLoading, !urlText.isEmpty else { return }
        importTask = Task { await importURL() }
    }

    private func importURL() async {
        // "matprat.no/oppskrifter/…" as people type and paste it: the importer only takes https.
        var text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("http://") {
            text = "https://" + text.dropFirst("http://".count)
        } else if !text.contains("://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), url.host != nil else {
            errorMessage = RecipeImportError.invalidURL.localizedDescription
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let draft = try await RecipeCapture.urlExtractor.extract(from: url)
            try Task.checkCancellation()
            imported(draft)
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }
}

/// "Send to a friend" for one recipe. A view of its own so the link -- the recipe encoded and
/// compressed -- is built when the menu draws it, not by every visible card on every render.
/// A recipe travels to a friend inside the link: no account, nothing uploaded.
private struct RecipeShareMenuItem: View {
    let meal: Meal
    let household: String

    var body: some View {
        if let link = RecipeShare.link(meals: [meal], household: household) {
            ShareLink(item: link, subject: Text(meal.name), message: Text(RecipeShare.message(meals: [meal], household: household))) {
                // The share symbol, as collections and rules use; this was a paper plane.
                Label("Send to a friend", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// "Reset to original" for a built-in dish the household has changed. Its own view for the
/// same reason: finding out means searching every built-in dish.
private struct ResetToOriginalMenuItem: View {
    let meal: Meal
    let reset: () -> Void

    var body: some View {
        if !meal.isBuiltIn, SampleMeals.all.contains(where: { $0.id == meal.id }) {
            Button("Reset to original", action: reset)
        }
    }
}

/// How the library draws its meals. Remembered per device.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case grid, list, compact
    var id: String { rawValue }

    var name: String {
        switch self {
        case .grid: L10n.string("Pictures")
        case .list: L10n.string("List")
        case .compact: L10n.string("Names only")
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "list.bullet"
        case .compact: "text.justify.left"
        }
    }
}
