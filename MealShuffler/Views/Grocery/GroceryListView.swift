import SwiftUI

/// The shopping list, built to be used one-handed in a shop.
///
/// It opened with a slogan ("Ready to shop"), two identical circle buttons, a date range in
/// blue, a visibility picker and two captions in four different styles before the first item.
/// Now the list starts at the top: progress, a field to add something, the aisles. Ticked
/// items and things already at home fold away at the bottom, so the list gets shorter as you
/// go, and everything that is about the list rather than on it sits behind one menu.
struct GroceryListView: View {
    @Environment(AppStore.self) private var store
    @State private var isExporting = false
    @State private var exportMessage: String?
    @State private var showingAddItem = false
    @State private var showingAisleOrder = false
    @State private var showingStaples = false
    @State private var showingPeriod = false
    @State private var editingItem: ManualGroceryItem?
    /// The quick-add field's text when "Details" opened the full form. The field keeps its own
    /// text, so typing in it does not rebuild this whole screen.
    @State private var detailsName = ""
    /// Bumped when the full form saves, so the quick-add field clears.
    @State private var quickAddCleared = 0
    @State private var showingBought = false
    @State private var showingStocked = false

    @Environment(\.openURL) private var openURL
    @State private var pendingBringList: URL?
    @State private var pdfFile: SharedFile?
    @State private var sharedText: SharedText?
    @State private var priceEstimate: BasketPriceEstimate?
    @State private var isEstimatingPrices = false

    /// The list and what is left of it. Read when an action runs; the body reads the list once
    /// and passes it down, because building it (and the Bring! link and the text exports from
    /// it) several times per render was most of the work on this screen.
    private var allItems: [GroceryItem] { store.groceryItems }
    private var remainingItems: [GroceryItem] { allItems.filter { !store.checkedGroceryIDs.contains($0.id) } }

    /// Whether a Bring! link can be made at all. The link itself is built when it is used.
    private var bringAvailable: Bool { RemoteRecipeExtractor.Configuration.fromBundle() != nil }

    private var plannedDinnerCount: Int {
        store.shoppingPlan.meals.filter { $0.kind == .meal && $0.mealID != nil }.count
    }

    var body: some View {
        let items = allItems
        let remaining = items.filter { !store.checkedGroceryIDs.contains($0.id) }
        // Where the swipe is explained until it has been used once: under the first aisle.
        let hintAisle: GroceryAisle? = store.stockedItems.isEmpty
            ? store.aisleOrder.first(where: { aisle in remaining.contains(where: { $0.aisle == aisle }) })
            : nil
        List {
            Section {
                progress(total: items.count, remaining: remaining.count)
                QuickAddField(cleared: quickAddCleared) { name in
                    detailsName = name
                    showingAddItem = true
                }
                // On the list rather than three levels into a menu: for most Norwegian
                // households Bring! is where the shopping actually happens.
                if !remaining.isEmpty, bringAvailable {
                    Button { sendListToBring() } label: {
                        Label("Send the list to Bring!", systemImage: "cart.fill.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .frame(maxWidth: .infinity, minHeight: AppTheme.tapTarget, alignment: .leading)
                    }
                    .accessibilityIdentifier("grocery.bring")
                }
                if FeatureFlags.storePricesEnabled, !remaining.isEmpty, bringAvailable {
                    storePriceRow(for: remaining)
                }
            } footer: {
                if hasDinnersWithoutIngredients {
                    Label(L10n.household("Some dinners have no ingredients saved. Check their recipes before shopping."), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AppTheme.warning)
                }
            }

            if items.isEmpty {
                Section {
                    emptyState
                }
            } else if remaining.isEmpty {
                Section {
                    Label("Shopping complete", systemImage: "checkmark.seal.fill")
                        .font(.headline).foregroundStyle(AppTheme.accent)
                }
            }

            ForEach(store.aisleOrder) { aisle in
                let aisleItems = remaining.filter { $0.aisle == aisle }
                if !aisleItems.isEmpty {
                    Section {
                        ForEach(aisleItems) { item in groceryRow(item) }
                    } header: {
                        Text(aisle.name)
                    } footer: {
                        // The footer of "Already at home" said this, but that section only
                        // exists once something has been swiped there.
                        if aisle == hintAisle {
                            Text(L10n.household("Swipe an item to set it aside as already at home. Things you always have go in pantry staples, in the menu above."))
                        }
                    }
                }
            }

            let bought = items.filter { store.checkedGroceryIDs.contains($0.id) }
            if !bought.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showingBought) {
                        ForEach(bought) { item in groceryRow(item) }
                    } label: {
                        Text(L10n.string("Bought (%ld)", bought.count)).foregroundStyle(AppTheme.muted)
                    }
                }
            }

            if !store.stockedItems.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $showingStocked) {
                        ForEach(store.stockedItems) { item in
                            Button { store.setStocked(item, stocked: false) } label: {
                                HStack {
                                    Text(item.name).foregroundStyle(AppTheme.muted)
                                    Spacer()
                                    Text("Put back").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.accent)
                                }
                            }
                            .accessibilityLabel(L10n.string("%@, already at home", item.name))
                            .accessibilityHint(L10n.string("Puts it back on the list"))
                        }
                    } label: {
                        Text(L10n.string("Already at home (%ld)", store.stockedItems.count)).foregroundStyle(AppTheme.muted)
                    }
                } footer: {
                    Text(L10n.household("Swipe an item to set it aside as already at home. Things you always have go in pantry staples, in the menu above."))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground()
        .navigationTitle("Shopping list")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                exportMenu(hasItems: !items.isEmpty, hasRemaining: !remaining.isEmpty)
                optionsMenu
            }
        }
        .sheet(isPresented: $showingPeriod) { ShoppingPeriodView().environment(store) }
        .sheet(item: $pdfFile) { file in
            ActivityView(items: [file.url]).presentationDetents([.medium, .large])
        }
        .sheet(item: $editingItem) { item in
            AddGroceryItemView(existing: item) { name, quantity, unit, aisle in
                store.updateGroceryItem(ManualGroceryItem(id: item.id, name: name, quantity: quantity, unit: unit, aisle: aisle))
            }
        }
        .sheet(isPresented: $showingAisleOrder) {
            AisleOrderView().environment(store)
        }
        .sheet(isPresented: $showingStaples) {
            NavigationStack {
                PantryStaplesView().environment(store)
                    // Swiping down was the only way out.
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingStaples = false } } }
            }
        }
        .sheet(isPresented: $showingAddItem) {
            AddGroceryItemView(prefilledName: detailsName) { name, quantity, unit, aisle in
                store.addGroceryItem(name: name, quantity: quantity, unit: unit, aisle: aisle)
                quickAddCleared += 1
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $sharedText) { shared in
            ActivityView(items: [shared.text]).presentationDetents([.medium, .large])
        }
        // Only for something that went wrong; success is the usual confirmation. The title
        // "Export" said nothing the message did not.
        .alert(Text(exportMessage ?? ""), isPresented: Binding(get: { exportMessage != nil }, set: { if !$0 { exportMessage = nil } })) {
            Button("OK", role: .cancel) {}
        }
        // Said once, plainly, before anything leaves the phone: this is the one export that
        // passes the list through a server.
        .confirmationDialog("Send the list to Bring!?", isPresented: Binding(
            get: { pendingBringList != nil }, set: { if !$0 { pendingBringList = nil } }
        ), titleVisibility: .visible) {
            Button("Send") {
                if let link = pendingBringList { openURL(link) }
                pendingBringList = nil
            }
            Button("Cancel", role: .cancel) { pendingBringList = nil }
        } message: {
            Text("Bring! reads the list from our recipe service, which passes it on without keeping it.")
        }
    }

    // MARK: - Header

    /// The one number that matters in the shop, and which dinners it is for.
    private func progress(total: Int, remaining: Int) -> some View {
        let done = total - remaining
        return VStack(alignment: .leading, spacing: AppTheme.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(total == 0 ? L10n.string("Nothing to buy yet") : L10n.string("%ld of %ld bought", done, total))
                    .font(.headline).foregroundStyle(AppTheme.ink)
                Spacer()
                Button { showingPeriod = true } label: {
                    Text(periodLabel).font(.caption.weight(.semibold))
                        .frame(minHeight: AppTheme.tapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityHint(L10n.string("Changes which days the list covers"))
            }
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .tint(AppTheme.accent)
            Text(plannedDinnerCount == 1
                 ? L10n.string("For 1 planned dinner")
                 : L10n.string("For %ld planned dinners", plannedDinnerCount))
                .font(.caption).foregroundStyle(AppTheme.muted)
        }
        .padding(.vertical, AppTheme.Space.xs)
    }

    private var periodLabel: String {
        let start = store.shoppingStart.formatted(.dateTime.day().month(.abbreviated))
        let end = store.shoppingEnd.formatted(.dateTime.day().month(.abbreviated))
        return "\(start) – \(end)"
    }

    private var hasDinnersWithoutIngredients: Bool {
        store.shoppingPlan.meals.contains { item in
            item.kind == .meal && (item.mealID.flatMap { store.meal(id: $0) }?.ingredients.isEmpty ?? true)
        }
    }

    // MARK: - An item

    /// Tap to tick; swipe to set it aside as already at home. The meals an item is for are a
    /// long-press away, not under every line in the shop.
    private func groceryRow(_ item: GroceryItem) -> some View {
        let isChecked = store.checkedGroceryIDs.contains(item.id)
        return Button {
            Haptics.check()
            withAnimation(.snappy) { store.toggleGroceryItem(item) }
        } label: {
            HStack(spacing: AppTheme.Space.m) {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isChecked ? AppTheme.accent : AppTheme.muted.opacity(0.5))
                Text(item.name)
                    .foregroundStyle(isChecked ? AppTheme.muted : AppTheme.ink)
                    .strikethrough(isChecked)
                Spacer(minLength: AppTheme.Space.s)
                Text(item.quantityText).font(.subheadline).foregroundStyle(AppTheme.muted)
            }
            .frame(minHeight: AppTheme.tapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name), \(item.quantityText)")
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : [.isButton])
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                Haptics.check()
                store.setStocked(item, stocked: true)
            } label: {
                Label("Already have it", systemImage: "house")
            }
            // Fixed dark green: iOS draws swipe labels in white, which loses contrast against
            // the light-green dark-mode `accent`.
            .tint(AppTheme.swipeAction)
            if let manual = store.manualItem(matching: item) {
                Button(role: .destructive) { store.removeManualGroceryItems([manual.id]) } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if !item.mealNames.isEmpty {
                Text(L10n.string("For %@", item.mealNames.sorted().joined(separator: ", ")))
            }
            Button { store.setStocked(item, stocked: true) } label: {
                Label("Already have it", systemImage: "house")
            }
            // "We have this right now" against "we always have this". The second one is why
            // salt and oil kept reappearing on a list nobody needed them on.
            Button { store.setStaple(item, isStaple: true) } label: {
                Label("Always have this", systemImage: "cabinet")
            }
            if let manual = store.manualItem(matching: item) {
                Button { editingItem = manual } label: { Label("Edit item", systemImage: "pencil") }
                Button(role: .destructive) {
                    store.removeManualGroceryItems([manual.id])
                } label: { Label("Remove", systemImage: "trash") }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: AppTheme.Space.s) {
            Image(systemName: "cart").font(.largeTitle).foregroundStyle(AppTheme.accent)
            Text(store.stockedItems.isEmpty ? L10n.string("Nothing to buy yet") : L10n.household("Everything is already at home"))
                .font(.headline).foregroundStyle(AppTheme.ink)
            Text("Plan some dinners and the ingredients show up here, sorted by aisle.")
                .font(.subheadline).foregroundStyle(AppTheme.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppTheme.Space.xl)
    }

    // MARK: - The list's own menu

    /// Bring! reads a recipe off its own page, so only dinners that came from a link can
    /// go across. Hidden entirely rather than shown empty: a menu item that never works is
    /// worse than one that is not there.
    /// Read from the shopping period, like the list itself, rather than the calendar week.
    private var bringDinners: [BringExport.Dinner] {
        BringExport.exportableDinners(plan: store.shoppingPlan, meals: store.meals)
    }

    /// Builds the Bring! link when the household asks for it: it encodes and compresses the
    /// whole list, which was done twice on every render, keystrokes included.
    private func sendListToBring() {
        if let link = BringExport.listLink(items: remainingItems, title: WeekAnchor.label(forWeekStarting: store.shoppingStart)) {
            pendingBringList = link
        } else {
            exportMessage = L10n.string("This list is too large for Bring! Use “Share remaining items” instead.")
        }
    }

    /// Where the list goes: its own button, apart from the settings that shape it. The texts
    /// to share are made when an item is chosen, not each time the menu's label is drawn.
    private func exportMenu(hasItems: Bool, hasRemaining: Bool) -> some View {
        Menu {
            Section {
                if hasRemaining, bringAvailable {
                    Button { sendListToBring() } label: {
                        Label("Send the list to Bring!", systemImage: "cart.fill.badge.plus")
                    }
                }
                let dinners = bringDinners
                if !dinners.isEmpty {
                    Menu {
                        ForEach(dinners) { dinner in
                            Link(dinner.meal.name, destination: dinner.link)
                        }
                    } label: {
                        Label("Send a dinner to Bring!", systemImage: "cart.badge.plus")
                    }
                }
                Button {
                    Task { await exportToReminders() }
                } label: { Label("Apple Reminders", systemImage: "checklist") }
                .disabled(isExporting)
                Button {
                    sharedText = SharedText(text: PlanTextExporter.groceryList(remainingItems, aisleOrder: store.aisleOrder))
                } label: { Label("Share remaining items", systemImage: "square.and.arrow.up") }
                .disabled(!hasRemaining)
                Button {
                    sharedText = SharedText(text: PlanTextExporter.groceryList(allItems, aisleOrder: store.aisleOrder))
                } label: { Label("Share all items", systemImage: "list.bullet") }
                .disabled(!hasItems)
            }
            // Paper for the shop, aisle by aisle with tick boxes.
            Section {
                Button {
                    PrintDocuments.print(listPDF(), jobName: L10n.string("Shopping list"))
                } label: { Label("Print the list", systemImage: "printer") }
                .disabled(!hasRemaining)
                Button {
                    pdfFile = PrintDocuments.file(listPDF(), named: L10n.string("Shopping list")).map(SharedFile.init)
                } label: { Label("Save or send as PDF", systemImage: "doc.richtext") }
                .disabled(!hasRemaining)
            }
        } label: {
            if isExporting {
                ProgressView()
            } else {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .accessibilityLabel(L10n.string("Send or share the list"))
        .accessibilityIdentifier("grocery.export")
    }

    private var optionsMenu: some View {
        Menu {
            Section {
                Button { showingPeriod = true } label: { Label("Shopping period", systemImage: "calendar") }
                Button { showingStaples = true } label: { Label("Pantry staples", systemImage: "cabinet") }
                Button { showingAisleOrder = true } label: { Label("Shop order", systemImage: "arrow.up.arrow.down") }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.string("Shopping list options"))
    }

    private func listPDF() -> Data {
        PrintDocuments.pdf(PrintDocuments.pages(week: nil, shopping: PrintDocuments.shoppingList(store: store)))
    }

    private func exportToReminders() async {
        isExporting = true
        defer { isExporting = false }
        do {
            let count = try await RemindersExportService().export(remainingItems, periodID: store.shoppingPeriodID)
            store.confirmation = L10n.string("Updated %ld items in the “Meal Shuffler” list in Reminders.", count)
        } catch { exportMessage = error.localizedDescription }
    }

    @ViewBuilder
    private func storePriceRow(for remaining: [GroceryItem]) -> some View {
        if let estimate = priceEstimate {
            HStack(spacing: AppTheme.Space.s) {
                Label(
                    L10n.string("Estimated about %ld kr (%ld of %ld items)", Int(estimate.totalNOK.rounded()), estimate.pricedCount, estimate.pricedCount + estimate.unpricedCount),
                    systemImage: "banknote"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                Spacer(minLength: AppTheme.Space.s)
                Button {
                    Task { await refreshPrices(for: remaining) }
                } label: {
                    if isEstimatingPrices { ProgressView() } else { Image(systemName: "arrow.clockwise") }
                }
                .buttonStyle(.borderless)
                .disabled(isEstimatingPrices)
                .accessibilityLabel("Refresh store prices")
            }
            .frame(minHeight: AppTheme.tapTarget)
        } else {
            Button {
                Task { await refreshPrices(for: remaining) }
            } label: {
                HStack {
                    Label("Estimate store prices", systemImage: "banknote")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.accent)
                    Spacer()
                    if isEstimatingPrices { ProgressView() }
                }
                .frame(maxWidth: .infinity, minHeight: AppTheme.tapTarget, alignment: .leading)
            }
            .disabled(isEstimatingPrices)
        }
    }

    private func refreshPrices(for items: [GroceryItem]) async {
        guard let config = RemoteRecipeExtractor.Configuration.fromBundle() else { return }
        isEstimatingPrices = true
        defer { isEstimatingPrices = false }
        do {
            priceEstimate = try await GroceryPriceClient(configuration: config).estimate(for: items)
        } catch {
            exportMessage = L10n.string("Store prices are not available right now.")
        }
    }
}

/// Text for the share sheet, made when "Share" is chosen.
private struct SharedText: Identifiable {
    let id = UUID()
    let text: String
}

/// The add-an-item field at the top of the list.
///
/// Its text is its own state. When the text lived on the list, every keystroke rebuilt the
/// whole list -- aisles, the Bring! link and both text exports with it.
private struct QuickAddField: View {
    @Environment(AppStore.self) private var store
    /// Changes when the full form has saved what was typed here, so the field empties.
    let cleared: Int
    let openDetails: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: AppTheme.Space.s) {
            Image(systemName: "plus.circle.fill").foregroundStyle(AppTheme.accent).font(.title3)
            TextField("Add an item…", text: $text)
                .submitLabel(.done)
                .focused($focused)
                .onSubmit(addItem)
            if !text.isEmpty {
                Button { openDetails(text) } label: {
                    Text("Details")
                        .font(.footnote.weight(.semibold))
                        .frame(minWidth: AppTheme.tapTarget, minHeight: AppTheme.tapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(minHeight: AppTheme.tapTarget)
        .onChange(of: cleared) { _, _ in text = "" }
    }

    private func addItem() {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        store.addGroceryItem(name: name, quantity: nil, unit: "", aisle: IngredientParser.inferAisle(from: name))
        Haptics.check()
        text = ""
        focused = true
    }
}

/// Adds a line the plan did not ask for.
private struct AddGroceryItemView: View {
    @Environment(\.dismiss) private var dismiss
    let add: (String, Double?, String, GroceryAisle) -> Void
    let existing: ManualGroceryItem?

    init(existing: ManualGroceryItem? = nil, prefilledName: String = "", add: @escaping (String, Double?, String, GroceryAisle) -> Void) {
        self.existing = existing; self.add = add
        let name = existing?.name ?? prefilledName
        _name = State(initialValue: name)
        // "2", not "2.0", and with the locale's decimal mark.
        _amount = State(initialValue: existing?.quantity.map {
            $0.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
        } ?? "")
        _unit = State(initialValue: existing?.unit ?? "")
        _aisle = State(initialValue: existing?.aisle ?? (name.isEmpty ? .pantry : IngredientParser.inferAisle(from: name)))
    }

    @State private var name = ""
    @State private var amount = ""
    @State private var unit = ""
    @State private var aisle: GroceryAisle = .pantry

    var body: some View {
        NavigationStack {
            Form {
                Section("Item") {
                    TextField("What do you need?", text: $name)
                    HStack {
                        TextField("Amount", text: $amount)
                            .keyboardType(.decimalPad)
                            .frame(maxWidth: 110)
                        TextField("Unit", text: $unit)
                            .textInputAutocapitalization(.never)
                    }
                    Text("Amount and unit are optional. Leave them out for things you just need some of.")
                        .font(.caption).foregroundStyle(AppTheme.muted)
                }
                Section("Aisle") {
                    Picker("Aisle", selection: $aisle) {
                        ForEach(GroceryAisle.allCases) { Text($0.name).tag($0) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle(existing == nil ? L10n.string("Add an item") : L10n.string("Edit item"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        add(name, Double(amount.replacingOccurrences(of: ",", with: ".")), unit, aisle)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (!amount.isEmpty && !(Double(amount.replacingOccurrences(of: ",", with: ".")).map { $0.isFinite && $0 > 0 } ?? false)))
                }
            }
        }
    }
}

private struct ShoppingPeriodView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var start = Date.now
    @State private var end = Date.now
    var body: some View {
        NavigationStack {
            Form {
                DatePicker("From", selection: $start, in: store.plan.startDate...lastDate, displayedComponents: .date)
                DatePicker("Through", selection: $end, in: start...max(start, lastDate), displayedComponents: .date)
                Text("Choose any dates across this week and next week. Each shopping period keeps its own progress.")
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .navigationTitle("Shopping period")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { store.setShoppingPeriod(from: start, through: max(start, end)); dismiss() } }
            }
            .onAppear { start = min(max(store.shoppingStart, store.plan.startDate), lastDate); end = min(max(store.shoppingEnd, start), lastDate) }
            .onChange(of: start) { _, value in end = max(value, end) }
        }
    }
    private var lastDate: Date { Calendar.current.date(byAdding: .day, value: 13, to: store.plan.startDate) ?? store.plan.startDate }
}
