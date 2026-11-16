import Foundation

/// Guesses a recipe's categories from its own words.
///
/// Imported recipes used to arrive with no tags at all, which made them invisible to every
/// rule the household had written: a salmon dish brought in from a link could never satisfy
/// "fish on Tuesday", and no amount of shuffling would put it there. The service tags what it
/// extracts; this does the same for the on-device path so the two agree.
///
/// Deliberately conservative. A wrong tag silently changes which day a meal can land on, so
/// each keyword here is one a cook would accept without argument, and the editor shows the
/// result before anything is saved.
///
/// Keywords are matched as words, not as substrings: "ham" was found in "champignon" and
/// "graham", "lam" in "kalamata", "sei" in "seitan", and "minced garlic" made a dish meat --
/// and a wrong animal tag also kept the vegetarian tag away.
enum RecipeClassifier {
    /// Folded, as `TextFolding` folds: "kjøttdeig" is "kjottdeig". Each matches the whole
    /// word or its English plural ("prawns"); those in `compoundKeywords` also the start or
    /// the end of a word.
    private static let keywords: [(tag: MealTag, words: [String])] = [
        (.fish, ["laks", "torsk", "sei", "seifilet", "seibiff", "fisk", "reke", "reker", "makrell", "scampi",
                 "salmon", "cod", "haddock", "fish", "prawn", "shrimp", "tuna", "mackerel"]),
        (.chicken, ["kylling", "kalkun", "chicken", "turkey"]),
        (.meat, ["kjottdeig", "biff", "svin", "lam", "bacon", "polse", "skinke", "kjott",
                 "beef", "pork", "lamb", "mince", "sausage", "ham", "steak", "meatball"]),
        (.pizza, ["pizza"]),
        (.pasta, ["pasta", "spaghetti", "lasagne", "tagliatelle", "penne", "makaroni",
                  "fettuccine", "linguine", "noodle"]),
        (.soup, ["suppe", "soup", "gryte", "stew"]),
        (.taco, ["taco", "tortilla", "fajita", "burrito", "quesadilla", "enchilada"])
    ]

    /// Norwegian builds food words by compounding, so these also match inside a longer word:
    /// "kyllingfilet", "røykelaks", "grillpølser". English and short words ("sei", "ham",
    /// "cod") match only whole: "seitan", "champignon", "graham".
    private static let compoundKeywords: Set<String> = [
        "laks", "torsk", "seifilet", "seibiff", "fisk", "reke", "makrell", "kylling", "kalkun",
        "kjottdeig", "biff", "svin", "lam", "bacon", "polse", "skinke", "kjott", "pizza", "pasta",
        "spaghetti", "lasagne", "tagliatelle", "makaroni", "fettuccine", "linguine", "suppe", "gryte",
        "taco", "tortilla"
    ]

    /// Ingredients that make a dish not vegetarian, checked before the tag is offered.
    private static let animalWords: Set<MealTag> = [.fish, .chicken, .meat]

    /// Words that contain a keyword without being that food.
    private static let falseFriends: [String: [String]] = [
        "pasta": ["karripasta", "currypasta", "tomatpasta", "chilipasta", "misopasta", "rekepasta"],
        "lam": ["lampe", "clam"],
        "svin": ["svinge"],
        "kjott": ["kjottfri", "kjottfritt", "kjottfrie"]
    ]

    /// A stock, broth or sauce tastes of an animal without making the dish one: fish sauce
    /// in a vegetable curry, chicken stock in a soup.
    private static let stockWords: Set<String> = ["stock", "stocks", "broth", "broths", "bouillon", "sauce", "sauces",
                                                  "buljong", "kraft", "fond", "saus"]

    private static func isStock(_ word: String) -> Bool {
        word.contains("buljong") || word.contains("bouillon")
            || ["kraft", "saus", "sauce", "fond", "stock", "broth"].contains { word.hasSuffix($0) }
    }

    private static let compoundEndings = ["", "e", "a", "s", "r", "en", "er", "et", "ene"]

    private static func fits(_ word: String, keyword: String) -> Bool {
        if let friends = falseFriends[keyword], friends.contains(where: { word.hasPrefix($0) }) { return false }
        if word == keyword || word == keyword + "s" || word == keyword + "es" { return true }
        guard compoundKeywords.contains(keyword) else { return false }
        if word.hasPrefix(keyword) { return true }
        return compoundEndings.contains { word.hasSuffix(keyword + $0) }
    }

    static func tags(name: String, ingredients: [String], prepMinutes: Int? = nil) -> Set<MealTag> {
        let texts = ([name] + ingredients).map { TextFolding.fold($0) }

        var found: Set<MealTag> = []
        for text in texts {
            let words = TextFolding.words(text)
            for (index, word) in words.enumerated() {
                let animalBlocked = isStock(word) || (index + 1 < words.count && stockWords.contains(words[index + 1]))
                for entry in keywords where !found.contains(entry.tag) {
                    if animalBlocked && animalWords.contains(entry.tag) { continue }
                    if entry.words.contains(where: { fits(word, keyword: $0) }) {
                        found.insert(entry.tag)
                    }
                }
            }
        }

        // Require an explicit label. Missing animal keywords alone cannot establish that
        // an incomplete recipe is vegetarian.
        let haystack = texts.joined(separator: " ")
        if found.isDisjoint(with: animalWords), ["vegetarian", "vegetar", "vegan"].contains(where: haystack.contains) {
            found.insert(.vegetarian)
        }

        if let prepMinutes, prepMinutes <= 25 { found.insert(.quick) }
        if found.contains(.pizza) { found.insert(.weekend) }
        return found
    }

    /// A face for the meal. Emoji-only cards are the app's clearest prototype tell, and an
    /// imported recipe that arrives as 🍽️ looks like the app failed at it.
    static func emoji(for tags: Set<MealTag>) -> String {
        if tags.contains(.pizza) { return "🍕" }
        if tags.contains(.taco) { return "🌮" }
        if tags.contains(.soup) { return "🥣" }
        if tags.contains(.fish) { return "🐟" }
        if tags.contains(.pasta) { return "🍝" }
        if tags.contains(.chicken) { return "🍗" }
        if tags.contains(.meat) { return "🍖" }
        if tags.contains(.vegetarian) { return "🥗" }
        return "🍽️"
    }
}
