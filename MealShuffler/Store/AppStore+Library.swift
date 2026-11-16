import Foundation

/// The recipe library's small conveniences over state the store already owns.
extension AppStore {
    // MARK: - Collections

    /// Whether a recipe is in one of the household's collections.
    func isInCollection(_ meal: Meal, title: String) -> Bool {
        householdTools.collections[title]?.contains(meal.id) == true
    }

    /// Puts a recipe in a collection or takes it out, from the recipe itself. Collections used
    /// to be fillable only from their own screen, by scrolling an unsearchable list.
    func setCollectionMembership(_ meal: Meal, title: String, included: Bool) {
        guard householdTools.collections[title] != nil else { return }
        if included {
            householdTools.collections[title, default: []].insert(meal.id)
        } else {
            householdTools.collections[title]?.remove(meal.id)
        }
    }
}
