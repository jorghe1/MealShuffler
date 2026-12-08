import SwiftUI

/// The household's rules: what the week already settles, a line to write a new one, and the
/// rules themselves in the household's own words.
///
/// The screen was titled with how it worked ("Rules written as plain sentences") rather than
/// what it held, explained "hard" and "soft" rules while the controls said "Must"/"Should", and
/// gave every rule four controls -- a sentence, an Edit link below 44 points, a strength menu
/// and a switch. A rule now reads as what was typed, with what the app understood under it;
/// tap to edit, swipe to delete.
struct RulesView: View {
    @Environment(AppStore.self) private var store
    @State private var showingBuilder = false
    @State private var showingUseUp = false
    @State private var editingRule: PlanningRule?
    @State private var ruleToDelete: PlanningRule?

    /// Days the required rules leave almost no dinners for. Without this, every shuffle
    /// landing on the same dish looks like the app is broken when it is the rules.
    @ViewBuilder private var tightDaysWarning: some View {
        let tight = store.tightDays()
        if !tight.isEmpty {
            Section {
                ForEach(tight, id: \.day) { entry in
                    Label {
                        Text(entry.count == 0
                             ? L10n.string("%@: no dinner in your library fits the rules.", entry.day.name)
                             : L10n.string("%@: only %ld dinners fit the rules, so shuffling repeats them.", entry.day.name, entry.count))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppTheme.warning)
                    }
                    .font(.subheadline)
                }
            } footer: {
                Text("Make a rule “Preferred”, or add dinners that fit.")
            }
        }
    }

    var body: some View {
        List {
            Section {
                RuleWeekStrip()
            } footer: {
                Text("Days your rules already decide.")
            }

            tightDaysWarning

            Section {
                RuleComposer()
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            ForEach(RuleGroup.allCases) { group in
                let rules = store.rules.filter { group.contains($0.constraint) }
                if !rules.isEmpty {
                    Section(group.title) {
                        ForEach(rules) { rule in
                            RuleRow(rule: rule) { editingRule = rule }
                        }
                        .onDelete { offsets in
                            // Deleting a rule that is on re-plans the days it decided, with
                            // no undo, so it asks first. One that is off changes nothing.
                            guard let index = offsets.first, rules.indices.contains(index) else { return }
                            let rule = rules[index]
                            if rule.isEnabled {
                                ruleToDelete = rule
                            } else {
                                store.deleteRule(rule)
                            }
                        }
                    }
                }
            }

            Section {
                Button { showingUseUp = true } label: {
                    Label("Use up what's in the fridge", systemImage: "refrigerator")
                }
                Button { showingBuilder = true } label: {
                    Label("Build a rule step by step", systemImage: "slider.horizontal.3")
                }
            } footer: {
                Text("Rules cover the day plan too: eating out, nobody home, or living off leftovers can be stated once here instead of set on the day every week.")
            }
        }
        .scrollContentBackground(.hidden)
        .appBackground()
        .navigationTitle("House rules")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(
                    item: HouseRulesShare.link(rules: store.rules, household: store.household.name, meals: store.meals),
                    subject: Text(L10n.household("Our house rules")),
                    message: Text(HouseRulesShare.message(rules: store.rules, household: store.household.name, meals: store.meals, context: store.matchContext))
                ) {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(HouseRulesShare.shareableRules(store.rules, meals: store.meals).isEmpty)
                .accessibilityLabel(L10n.household("Share our house rules"))
            }
        }
        .sheet(isPresented: $showingBuilder) { AddRuleView().environment(store) }
        .sheet(isPresented: $showingUseUp) {
            UseUpSheet(nextWeek: false) {
                Task { await store.generateInBackground() }
            }
            .environment(store)
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $editingRule) { AddRuleView(editing: $0).environment(store) }
        .confirmationDialog(
            "Delete this rule?",
            isPresented: Binding(get: { ruleToDelete != nil }, set: { if !$0 { ruleToDelete = nil } }),
            titleVisibility: .visible,
            presenting: ruleToDelete
        ) { rule in
            Button("Delete", role: .destructive) { store.deleteRule(rule) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Days it decided are planned again.")
        }
    }
}

/// How the rules are grouped on screen.
private enum RuleGroup: CaseIterable, Identifiable {
    case days, limits, variety

    var id: Self { self }

    var title: String {
        switch self {
        case .days: L10n.string("Set days")
        case .limits: L10n.string("Limits")
        case .variety: L10n.string("Variety")
        }
    }

    func contains(_ constraint: RuleConstraint) -> Bool {
        switch constraint {
        case .requiredOn, .excludedOn, .dinnerMode: self == .days
        case .maximumPerWeek, .minimumPerWeek, .maximumPrepTime: self == .limits
        case .noRepeatWithin, .requiredEvery, .notOnConsecutiveDays: self == .variety
        }
    }
}

/// One rule: the words, what they mean, and the switch.
private struct RuleRow: View {
    @Environment(AppStore.self) private var store
    let rule: PlanningRule
    let edit: () -> Void

    var body: some View {
        HStack(spacing: AppTheme.Space.m) {
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: AppTheme.Space.xs) {
                        Text(rule.title).font(.body.weight(.semibold)).foregroundStyle(AppTheme.ink)
                        StrengthTag(strength: rule.strength)
                    }
                    Text(rule.summary(meals: store.meals, context: store.matchContext))
                        .font(.caption).foregroundStyle(AppTheme.muted)
                    if let interval = rule.repeatEveryWeeks, interval > 1,
                       let start = rule.nextActiveWeek(from: store.plan.startDate) {
                        Text(L10n.string("Every %ld weeks", interval) + " · "
                             + L10n.string("Next active week: %@", WeekAnchor.label(forWeekStarting: start)))
                            .font(.caption).foregroundStyle(AppTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.string("Edits the rule"))

            Toggle("", isOn: Binding(
                get: { store.rules.first(where: { $0.id == rule.id })?.isEnabled ?? false },
                set: { store.setRule(rule, enabled: $0) }
            ))
            .labelsHidden()
            .tint(AppTheme.accent)
            .accessibilityLabel(rule.title)
        }
        .opacity(rule.isEnabled ? 1 : 0.6)
    }
}

/// The week as the rules see it: which days are already decided, and by what.
private struct RuleWeekStrip: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        HStack(spacing: AppTheme.Space.xs) {
            ForEach(Weekday.ordered()) { day in
                let marks = self.marks(for: day)
                VStack(spacing: AppTheme.Space.xs) {
                    // "MAN", not "MAN.": seven columns have no room for the locale's full stop.
                    Text(DayLabel.short(day).uppercased())
                        .font(.caption2.weight(.bold)).foregroundStyle(AppTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(marks.isEmpty ? "·" : marks.joined())
                        .font(.body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(AppTheme.muted)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(marks.isEmpty ? Color.clear : AppTheme.accentSoft.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.chipRadius, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.name + ", " + (marks.isEmpty ? L10n.string("open") : L10n.string("decided by a rule")))
            }
        }
        .padding(.vertical, AppTheme.Space.xs)
    }

    /// Up to two symbols for what the rules settle on this day.
    private func marks(for day: Weekday) -> [String] {
        var result: [String] = []
        for rule in store.rules where rule.isActive(inWeek: store.plan.startDate) {
            switch rule.constraint {
            case .requiredOn(let scope, let matcher) where scope.covers(day) && scope != .everyDay:
                result.append(Self.symbol(for: matcher))
            case .dinnerMode(let scope, let mode) where scope.covers(day):
                result.append(mode == .takeaway ? "🥡" : mode == .leftovers ? "♻️" : mode == .away ? "🏃" : "🍳")
            case .maximumPrepTime(let scope, _) where scope.covers(day) && scope != .everyDay:
                result.append("⏱")
            case .excludedOn(let scope, _) where scope.covers(day) && scope != .everyDay:
                result.append("⊘")
            default:
                continue
            }
        }
        return Array(result.prefix(2))
    }

    static func symbol(for matcher: MealMatcher) -> String {
        guard case .tag(let tag) = matcher else { return "🍽️" }
        return switch tag {
        case .fish: "🐟"
        case .chicken: "🍗"
        case .meat: "🥩"
        case .vegetarian: "🥦"
        case .pizza: "🍕"
        case .pasta: "🍝"
        case .soup: "🥣"
        case .taco: "🌮"
        case .quick: "⚡️"
        case .weekend: "🎉"
        case .healthy: "🥗"
        }
    }
}

struct AddRuleView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var mode: RuleMode = .requiredDay
    @State private var scope: DayScope = .day(.monday)
    @State private var targetKind: TargetKind = .category
    @State private var tag: MealTag = .fish
    @State private var mealID: UUID = SampleMeals.all[0].id
    @State private var ingredientText = ""
    @State private var customTagText = ""
    @State private var memberID: UUID?
    @State private var dinnerMode: DayDinnerMode = .takeaway
    @State private var count = 1
    @State private var minutes = 30
    @State private var weeks = 3
    @State private var strength: RuleStrength = .required
    @State private var interval = 1
    @State private var firstWeek = WeekAnchor.startOfCurrentWeek()
    @State private var rejection: String?
    let editing: PlanningRule?
    @State private var showingAdvanced = false
    @State private var showingMoreTemplates = false
    @State private var showingMealSearch = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(editing: PlanningRule? = nil) {
        self.editing = editing
        guard let rule = editing else { return }
        _strength = State(initialValue: rule.strength)
        _interval = State(initialValue: rule.repeatEveryWeeks ?? 1)
        _firstWeek = State(initialValue: rule.firstWeek ?? WeekAnchor.startOfCurrentWeek())
        switch rule.constraint {
        case .requiredOn(let day, _): _mode = State(initialValue: .requiredDay); _scope = State(initialValue: day)
        case .excludedOn(let day, _): _mode = State(initialValue: .excludedDay); _scope = State(initialValue: day)
        case .maximumPerWeek(_, let value): _mode = State(initialValue: .maximumPerWeek); _count = State(initialValue: value)
        case .minimumPerWeek(_, let value): _mode = State(initialValue: .minimumPerWeek); _count = State(initialValue: value)
        case .maximumPrepTime(let day, let value): _mode = State(initialValue: .maximumPrepTime); _scope = State(initialValue: day); _minutes = State(initialValue: value)
        case .dinnerMode(let day, let value): _mode = State(initialValue: .dinnerPlan); _scope = State(initialValue: day); _dinnerMode = State(initialValue: value)
        case .noRepeatWithin(let value): _mode = State(initialValue: .noRepeat); _weeks = State(initialValue: value)
        case .requiredEvery(let value, _): _mode = State(initialValue: .bringBack); _weeks = State(initialValue: value)
        case .notOnConsecutiveDays: _mode = State(initialValue: .notConsecutive)
        }
        if let matcher = rule.constraint.matcher {
            switch matcher {
            case .tag(let value): _targetKind = State(initialValue: .category); _tag = State(initialValue: value)
            case .exactMeal(let value): _targetKind = State(initialValue: .exactMeal); _mealID = State(initialValue: value)
            case .ingredient(let value): _targetKind = State(initialValue: .ingredient); _ingredientText = State(initialValue: value)
            case .customTag(let value): _targetKind = State(initialValue: .customTag); _customTagText = State(initialValue: value)
            case .dislikedBy(let value): _targetKind = State(initialValue: .person); _memberID = State(initialValue: value)
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("What should the rule do?")
                            .font(AppTheme.Typography.title)
                    Text("Choose a template, then adjust its details. The sentence previews your rule.")
                            .foregroundStyle(AppTheme.muted)
                    }

                    modeChips
                    sentenceCard
                    // Only what the sentence card cannot hold: a word to type or a person.
                    if mode.usesMatcher && targetKind.needsDetailCard { targetPicker }
                    if mode != .dinnerPlan { strengthCard }
                    else { Text("Day plans are fixed commitments. Make an exception in the week when plans change.").font(.caption) }
                    DisclosureGroup("Schedule", isExpanded: $showingAdvanced) {
                        Stepper(L10n.string("Every %ld weeks", interval), value: $interval, in: 1...8)
                        DatePicker("Starting week", selection: $firstWeek, displayedComponents: .date)
                    }.padding().mealCard()

                    if mode.usesMatcher {
                        Label(
                            L10n.string("%ld of %ld meals work with this choice", matchingMealCount, store.meals.count),
                            systemImage: "checkmark.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(matchingMealCount == 0 ? AppTheme.warning : AppTheme.accent)
                    }

                    if let rejection {
                        Label(rejection, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.warning)
                    }

                    Button {
                        switch store.addRule(previewRule, replacingID: editing?.id) {
                        case .added:
                            dismiss()
                        case .duplicate(let existing):
                            rejection = L10n.string("You already have this rule: %@", existing)
                        case .contradiction(let existing):
                            rejection = L10n.string("This cannot hold alongside “%@”.", existing)
                        case .impossible(let reason):
                            rejection = reason
                        }
                    } label: {
                        Text(editing == nil ? L10n.string("Add rule") : L10n.string("Save"))
                    }
                    .buttonStyle(.primary)
                    // A requirement nothing satisfies would leave the day empty.
                    .disabled(!isComplete || (previewRule.constraint.needsAMatch && matchingMealCount == 0))
                }
                .padding(20)
            }
            .appBackground()
            .navigationTitle(editing == nil ? L10n.string("New rule") : L10n.string("Edit rule"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: mode) { _, _ in rejection = nil }
            .sheet(isPresented: $showingMealSearch) {
                MealChoiceSheet(meals: sortedMeals, selection: $mealID)
            }
        }
    }

    /// Up to this many dishes, the dish is chosen from a menu; past it, from a searchable list.
    private static let mealMenuLimit = 15

    /// The library by name. It was listed in storage order, so a dish was hard to find.
    private var sortedMeals: [Meal] {
        store.meals.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private let commonModes: [RuleMode] = [.requiredDay, .excludedDay, .maximumPrepTime, .dinnerPlan]
    private func templateButtons(_ options: [RuleMode]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), alignment: .leading)], alignment: .leading, spacing: AppTheme.Space.s) {
            ForEach(options) { option in
                Button { withAnimation(reduceMotion ? nil : .snappy) { mode = option } } label: {
                    Label(option.shortName, systemImage: option.symbol)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: AppTheme.tapTarget, alignment: .leading)
                        .chipStyle(selected: mode == option)
                }.buttonStyle(.plain)
                .accessibilityAddTraits(mode == option ? [.isButton, .isSelected] : [.isButton])
            }
        }
    }
    private var modeChips: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.m) {
            templateButtons(commonModes)
            DisclosureGroup("More rule templates", isExpanded: $showingMoreTemplates) {
                templateButtons(RuleMode.allCases.filter { !commonModes.contains($0) })
            }
        }.onAppear { if !commonModes.contains(mode) { showingMoreTemplates = true } }
    }

    private var sentenceCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Space.l) {
            Text(previewRule.summary(meals: store.meals, context: store.matchContext))
                .font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if [.requiredDay, .excludedDay, .maximumPrepTime, .dinnerPlan].contains(mode) {
                LabeledContent("Choose days") { scopeMenu }
            }
            // The kind of target and the target itself are one control: "Mål" used to name
            // both this token and a picker in the card below it.
            if mode.usesMatcher {
                LabeledContent("Target") {
                    VStack(alignment: .trailing, spacing: AppTheme.Space.xs) {
                        targetKindPicker
                        if !targetKind.needsDetailCard { targetToken }
                    }
                }
            }
            if mode == .dinnerPlan { LabeledContent("Plan") { dinnerModeMenu } }
            if mode == .maximumPerWeek || mode == .minimumPerWeek { LabeledContent("per week") { countMenu } }
            if mode == .maximumPrepTime { minuteMenu }
            if mode == .noRepeat || mode == .bringBack { weekMenu }
            // Only the weekly counts count anything; under "Time" or "Day plan" it was noise.
            if mode == .maximumPerWeek || mode == .minimumPerWeek {
                Text("Weekly counts measure dinners cooked. Leftovers are counted only by ingredient exclusions.")
                    .font(.caption).foregroundStyle(AppTheme.muted)
            }
        }.padding(20).mealCard()
    }

    private var targetKindPicker: some View {
        Picker("Target", selection: $targetKind) {
            ForEach(TargetKind.available(hasMembers: !selectableMembers.isEmpty)) {
                Text($0.name).tag($0)
            }
        }
        .pickerStyle(.menu)
        .tint(AppTheme.accent)
    }

    /// The dish or category. A long library opens a searchable list instead of a menu.
    @ViewBuilder private var targetToken: some View {
        if targetKind == .exactMeal && store.meals.count > Self.mealMenuLimit {
            Button { showingMealSearch = true } label: {
                SentenceToken(text: matcher.label(meals: store.meals, context: store.matchContext))
            }
            .buttonStyle(.plain)
        } else {
            targetMenu
        }
    }

    /// A text field on a card, drawn like the panels on the rule cards rather than with the
    /// system's border.
    private func cardField(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.never)
            .padding(AppTheme.Space.m)
            .background(AppTheme.background)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
    }

    private var targetPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What is the rule about?").font(.headline)

            switch targetKind {
            case .ingredient:
                cardField("Ingredient, for example almonds", text: $ingredientText)
                Text("Matches ingredient names. This does not verify allergens or hidden ingredients.")
                    .font(.caption).foregroundStyle(AppTheme.muted)
            case .customTag:
                cardField("Label, for example kid-friendly", text: $customTagText)
                if !store.customTagsInUse.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppTheme.Space.s) {
                            ForEach(store.customTagsInUse, id: \.self) { label in
                                Button { customTagText = label } label: {
                                    Text(label).chipStyle(selected: customTagText == label)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Text("Add labels to a meal when you edit it.")
                    .font(.caption).foregroundStyle(AppTheme.muted)
            case .person:
                Picker("Person", selection: $memberID) {
                    Text("Choose someone").tag(nil as UUID?)
                    ForEach(selectableMembers) { Text($0.displayName).tag($0.id as UUID?) }
                }
            Text("Uses this person's saved dislikes.")
                    .font(.caption).foregroundStyle(AppTheme.muted)
            case .category, .exactMeal:
                EmptyView()
            }
        }
        .padding(18).mealCard()
    }

    private var strengthCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How strict?").font(.headline)
            Picker("Strength", selection: $strength) {
                ForEach(RuleStrength.allCases) { item in Text(item.name).tag(item) }
            }
            .pickerStyle(.segmented)
            Text(strength == .required
                 ? "The plan shows a conflict if the rule cannot be followed."
                 : "The rule gets higher priority, but can yield to required rules.")
                .font(.caption).foregroundStyle(AppTheme.muted)
        }
        .padding(18).mealCard()
    }

    // MARK: - Tokens

    private var scopeMenu: some View {
        Menu {
            ForEach(DayScope.selectableCases) { option in
                Button(option.name) { scope = option }
            }
            Menu("Choose days") {
                ForEach(Weekday.ordered()) { day in
                    Button {
                        var days = scope.days()
                        if days.contains(day), days.count > 1 { days.remove(day) } else { days.insert(day) }
                        scope = .selected(days)
                    } label: { Label(day.name, systemImage: scope.covers(day) ? "checkmark" : "circle") }
                }
            }
        } label: { SentenceToken(text: scope.name) }
    }

    private var targetMenu: some View {
        Menu {
            switch targetKind {
            case .category:
                ForEach(MealTag.allCases) { item in Button(item.name) { tag = item } }
            case .exactMeal:
                ForEach(sortedMeals) { meal in Button("\(meal.emoji) \(meal.name)") { mealID = meal.id } }
            case .ingredient, .customTag, .person:
                // Set in the card under this one; the token is not shown for these.
                EmptyView()
            }
        } label: {
            SentenceToken(text: matcher.label(meals: store.meals, context: store.matchContext))
        }
    }

    private var dinnerModeMenu: some View {
        Menu {
            ForEach(DayDinnerMode.allCases) { option in
                Button(option.name) { dinnerMode = option }
            }
        } label: { SentenceToken(text: dinnerMode.name.lowercased()) }
    }

    private var countMenu: some View {
        Menu {
            // Zero is "never", which needed seven separate day rules before.
            ForEach(0...7, id: \.self) { value in Button("\(value)") { count = value } }
        } label: { SentenceToken(text: "\(count)") }
    }

    private var minuteMenu: some View {
        Menu {
            ForEach(Array(stride(from: 15, through: 120, by: 5)), id: \.self) { value in
                Button("\(value) min") { minutes = value }
            }
        } label: { SentenceToken(text: L10n.string("%ld minutes", minutes)) }
    }

    private var weekMenu: some View {
        Menu {
            ForEach(1...8, id: \.self) { value in
                Button(value == 1 ? L10n.string("1 week") : L10n.string("%ld weeks", value)) { weeks = value }
            }
        } label: {
            SentenceToken(text: weeks == 1 ? L10n.string("1 week") : L10n.string("%ld weeks", weeks))
        }
    }

    // MARK: - Assembly

    private var selectableMembers: [HouseholdMember] {
        store.household.members.filter { store.matchContext.dislikes[$0.id]?.isEmpty == false }
    }

    private var matcher: MealMatcher {
        switch targetKind {
        case .category: .tag(tag)
        case .exactMeal: .exactMeal(mealID)
        case .ingredient: .ingredient(ingredientText.trimmingCharacters(in: .whitespacesAndNewlines))
        case .customTag: .customTag(customTagText.trimmingCharacters(in: .whitespacesAndNewlines))
        case .person: .dislikedBy(memberID: memberID ?? UUID())
        }
    }

    private var previewRule: PlanningRule {
        let constraint: RuleConstraint
        switch mode {
        case .requiredDay: constraint = .requiredOn(day: scope, matcher: matcher)
        case .excludedDay: constraint = .excludedOn(day: scope, matcher: matcher)
        case .maximumPerWeek: constraint = .maximumPerWeek(matcher: matcher, count: count)
        case .minimumPerWeek: constraint = .minimumPerWeek(matcher: matcher, count: count)
        case .maximumPrepTime: constraint = .maximumPrepTime(day: scope, minutes: minutes)
        case .dinnerPlan: constraint = .dinnerMode(day: scope, mode: dinnerMode)
        case .noRepeat: constraint = .noRepeatWithin(weeks: weeks)
        case .bringBack: constraint = .requiredEvery(weeks: weeks, matcher: matcher)
        case .notConsecutive: constraint = .notOnConsecutiveDays(matcher: matcher)
        }
        // A rule the household named ("Fredagstaco") keeps its name when only its strength or
        // schedule changes. A new rule, or one that now says something else, gets a title
        // that describes it.
        let title: String
        if let editing, editing.constraint == constraint {
            title = editing.title
        } else {
            title = mode.generatedTitle(matcher: matcher, meals: store.meals, context: store.matchContext)
        }
        var rule = PlanningRule(
            id: editing?.id ?? UUID(),
            title: title,
            strength: strength,
            constraint: constraint
        )
        rule.repeatEveryWeeks = interval
        rule.firstWeek = WeekAnchor.startOfWeek(containing: firstWeek)
        rule.isEnabled = editing?.isEnabled ?? true
        // A rule for this week only ("use up the cream") stays one when it is edited.
        rule.expiresAfter = editing?.expiresAfter
        return rule
    }

    private var matchingMealCount: Int {
        // Built once, not once per meal.
        let context = store.matchContext
        switch previewRule.constraint {
        case .maximumPrepTime(_, let minutes): return store.meals.filter { $0.prepMinutes <= minutes }.count
        case .excludedOn(_, let matcher): return store.meals.filter { !matcher.matches($0, context: context) }.count
        default:
            return previewRule.constraint.matcher.map { candidate in
                store.meals.filter { candidate.matches($0, context: context) }.count
            } ?? store.meals.count
        }
    }

    /// A rule the household has not finished writing should not be addable.
    private var isComplete: Bool {
        guard mode.usesMatcher else { return true }
        switch targetKind {
        case .ingredient: return !ingredientText.trimmingCharacters(in: .whitespaces).isEmpty
        case .customTag: return !customTagText.trimmingCharacters(in: .whitespaces).isEmpty
        case .person: return memberID != nil
        case .category: return true
        case .exactMeal: return store.meals.contains { $0.id == mealID }
        }
    }
}

private struct SentenceToken: View {
    let text: String
    var body: some View {
        HStack(spacing: AppTheme.Space.xs) {
            Text(text)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(AppTheme.accentSoft)
        .foregroundStyle(AppTheme.accent)
        .clipShape(RoundedRectangle(cornerRadius: AppTheme.chipRadius, style: .continuous))
        // The token draws at about 36 points; the hit area is the full 44.
        .frame(minHeight: AppTheme.tapTarget)
        .contentShape(Rectangle())
    }
}

/// Picks one dish from a long library: searchable, sorted by name.
private struct MealChoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let meals: [Meal]
    @Binding var selection: UUID
    @State private var search = ""

    private var shown: [Meal] {
        meals.filter { $0.matches(searchText: search) }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(shown) { meal in
                    Button {
                        selection = meal.id
                        dismiss()
                    } label: {
                        HStack(spacing: AppTheme.Space.m) {
                            Text(meal.emoji)
                            Text(meal.name).foregroundStyle(AppTheme.ink)
                            Spacer(minLength: AppTheme.Space.s)
                            if meal.id == selection {
                                Image(systemName: "checkmark").foregroundStyle(AppTheme.accent)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(meal.id == selection ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .scrollContentBackground(.hidden)
            .appBackground()
            .searchable(text: $search, prompt: "Search meals")
            .navigationTitle("Meal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

private enum RuleMode: String, CaseIterable, Identifiable {
    case requiredDay, excludedDay, maximumPerWeek, minimumPerWeek, maximumPrepTime
    case dinnerPlan, noRepeat, bringBack, notConsecutive

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .requiredDay: L10n.string("Set day")
        case .excludedDay: L10n.string("Avoid")
        case .maximumPerWeek: L10n.string("Maximum")
        case .minimumPerWeek: L10n.string("Minimum")
        case .maximumPrepTime: L10n.string("Time")
        case .dinnerPlan: L10n.string("Day plan")
        case .noRepeat: L10n.string("No repeats")
        case .bringBack: L10n.string("Bring back")
        case .notConsecutive: L10n.string("Not in a row")
        }
    }

    var symbol: String {
        switch self {
        case .requiredDay: "calendar.badge.checkmark"
        case .excludedDay: "calendar.badge.minus"
        case .maximumPerWeek: "lessthan.circle"
        case .minimumPerWeek: "greaterthan.circle"
        case .maximumPrepTime: "clock"
        case .dinnerPlan: "house"
        case .noRepeat: "arrow.triangle.2.circlepath"
        case .bringBack: "arrow.clockwise.circle"
        case .notConsecutive: "arrow.left.arrow.right"
        }
    }

    var usesMatcher: Bool {
        switch self {
        case .maximumPrepTime, .dinnerPlan, .noRepeat: false
        default: true
        }
    }

    func generatedTitle(matcher: MealMatcher, meals: [Meal], context: MealMatcher.MatchContext) -> String {
        let target = matcher.sentenceLabel(meals: meals, context: context)
        return switch self {
        case .requiredDay: L10n.string("Set %@", target)
        case .excludedDay: L10n.string("Without %@", target)
        case .maximumPerWeek: L10n.string("Limit %@", target)
        case .minimumPerWeek: L10n.string("Enough %@", target)
        case .maximumPrepTime: L10n.string("Quick dinner")
        case .dinnerPlan: L10n.string("Day plan")
        case .noRepeat: L10n.string("Keep it varied")
        case .bringBack: L10n.string("Bring back %@", target)
        case .notConsecutive: L10n.string("Spread out %@", target)
        }
    }
}

private enum TargetKind: String, CaseIterable, Identifiable {
    case category, exactMeal, ingredient, customTag, person

    var id: String { rawValue }

    var name: String {
        switch self {
        case .category: L10n.string("Category")
        case .exactMeal: L10n.string("Meal")
        case .ingredient: L10n.string("Ingredient")
        case .customTag: L10n.string("Label")
        case .person: L10n.string("Person")
        }
    }

    /// Kinds whose target is typed or chosen in a card of its own, under the sentence.
    var needsDetailCard: Bool {
        switch self {
        case .ingredient, .customTag, .person: true
        case .category, .exactMeal: false
        }
    }

    /// The person option only appears once somebody has opinions to reference.
    static func available(hasMembers: Bool) -> [TargetKind] {
        hasMembers ? allCases : allCases.filter { $0 != .person }
    }
}
