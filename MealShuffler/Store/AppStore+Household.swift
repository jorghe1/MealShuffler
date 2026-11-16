import Foundation

/// Small conveniences for screens that act on one item at a time, where the store's API takes
/// list offsets. A confirmation dialog holds the item, not its row, so the row is found again
/// when the household confirms.
extension AppStore {
    /// Removes one member with everything `removeHouseholdMembers(at:)` removes with them.
    /// The owner is never removed; that guard lives in the store.
    func removeHouseholdMember(_ member: HouseholdMember) {
        guard let index = household.members.firstIndex(where: { $0.id == member.id }) else { return }
        removeHouseholdMembers(at: IndexSet(integer: index))
    }

    /// Deletes one rule and re-plans the days it decided, as `deleteRules(at:)` does.
    func deleteRule(_ rule: PlanningRule) {
        guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        deleteRules(at: IndexSet(integer: index))
    }
}
