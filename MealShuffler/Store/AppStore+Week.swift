import Foundation

/// Small helpers for the week screens that need nothing private from the store.
extension AppStore {
    /// Whether to offer "Take a picture of it?" now that this dish has been cooked, claiming
    /// the offer if so.
    ///
    /// Once per dish: a household that cooks the same taco every Friday was asked every
    /// Friday. Never for a dish that already has a picture of its own, taken here or imported
    /// with the recipe. Remembered on this phone only; asking again on another is harmless.
    func claimPhotoOffer(for meal: Meal) -> Bool {
        let current = self.meal(id: meal.id) ?? meal
        guard current.photoName == nil, current.heroImageURL == nil else { return false }
        let key = "photo-offered-" + meal.id.uuidString
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }
}
