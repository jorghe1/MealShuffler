import Foundation
import os

enum L10n {
    static func portions(_ value: Double) -> String {
        value == 1 ? string("1 serving") : string("%@ servings", value.formatted(.number.precision(.fractionLength(0...2))))
    }
    private static let singularForms: [String: (Int, String)] = [
        "%ld servings": (0, "%ld serving"),
        "%ld minutes": (0, "%ld minute"),
        "%ld people": (0, "%ld person"),
        "%ld people eating": (0, "%ld person eating"),
        "%ld people at dinner": (0, "%ld person at dinner"),
        "About %ld minutes": (0, "About %ld minute"),
        "Maximum %ld minutes": (0, "Maximum %ld minute"),
        "Every %ld weeks": (0, "Every %ld week"),
        "%ld meals": (0, "%ld meal"),
        "%ld dinners ready to take over": (0, "%ld dinner ready to take over"),
        "Cooked %ld times": (0, "Cooked %ld time"),
        "Shuffle %ld remaining dinners": (0, "Shuffle %ld remaining dinner"),
        "%ld shared recipes": (0, "%ld shared recipe"),
        "We cook %@ at least %ld times per week.": (1, "We cook %@ at least %ld time per week."),
        "We cook %@ at most %ld times per week.": (1, "We cook %@ at most %ld time per week."),
        "Dinner takes at most %ld minutes %@.": (0, "Dinner takes at most %ld minute %@."),
        "We cook %@ at least once every %ld weeks.": (1, "We cook %@ at least once every %ld week."),
        "Ingredients for %ld planned dinners": (0, "Ingredients for %ld planned dinner"),
        "%@ at least every %ld weeks": (1, "%@ at least every %ld week"),
        "Add %ld rules": (0, "Add %ld rule"),
        "Add %ld recipes": (0, "Add %ld recipe"),
        "Added %ld rules.": (0, "Added %ld rule."),
        "Added %ld recipes to your meals.": (0, "Added %ld recipe to your meals."),
        "%ld ingredients": (0, "%ld ingredient"),
        "%ld rules were about people or recipes you do not have, so they were left out.": (0, "%ld rule was about people or recipes you do not have, so it was left out."),
        "%ld would contradict your own rules and were left out.": (0, "%ld would contradict your own rules and was left out."),
        "%ld rules kept": (0, "%ld rule kept"),
        "%ld active rules": (0, "%ld active rule"),
        "Keeps %ld dinners off the plan": (0, "Keeps %ld dinner off the plan"),
        "Likes %ld dishes": (0, "Likes %ld dish"),
        "Time not specified · %ld servings": (0, "Time not specified · %ld serving"),
        "%@: only %ld dinners fit the rules, so shuffling repeats them.": (1, "%@: only %ld dinner fits the rules, so shuffling repeats it.")
    ]
    private static let soloHousehold = OSAllocatedUnfairLock(initialState: false)

    /// Whether the household is one person, so copy that says "dere" and "våre" to a family
    /// says "du" and "mine" instead. Set by the store whenever the household changes.
    static var speaksToOne: Bool {
        get { soloHousehold.withLock { $0 } }
        set { soloHousehold.withLock { $0 = newValue } }
    }

    /// Copy addressed to the household. A one-person household reads the wording in
    /// Solo.strings under the same key; everyone else, and any key not there, reads the usual.
    static func household(_ key: String) -> String {
        if speaksToOne {
            let solo = Bundle.main.localizedString(forKey: key, value: nil, table: "Solo")
            if solo != key { return solo }
        }
        return string(key)
    }

    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        var selectedKey = key
        if let (index, singular) = singularForms[key], arguments.indices.contains(index), arguments[index] as? Int == 1 { selectedKey = singular }
        if ["%ld min · %ld servings", "%ld minutes · %ld servings"].contains(key), arguments.count == 2,
           let minutes = arguments[0] as? Int, let portions = arguments[1] as? Int {
            return string("%ld min", minutes) + " · " + Self.portions(Double(portions))
        }
        let format = Bundle.main.localizedString(forKey: selectedKey, value: selectedKey, table: nil)
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: .current, arguments: arguments)
    }
}
