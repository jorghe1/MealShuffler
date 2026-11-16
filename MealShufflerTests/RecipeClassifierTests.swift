import XCTest
@testable import MealShuffler

/// Tags guessed from a recipe's own words, matched as words rather than as substrings.
final class RecipeClassifierTests: XCTestCase {
    private func tags(_ name: String, _ ingredients: [String] = []) -> Set<MealTag> {
        RecipeClassifier.tags(name: name, ingredients: ingredients)
    }

    func testAWordInsideAnotherWordIsNotThatFood() {
        XCTAssertFalse(tags("Pasta", ["Minced garlic"]).contains(.meat), "Minced garlic is not mince")
        XCTAssertFalse(tags("Soppsuppe", ["Champignon"]).contains(.meat), "A champignon is not ham")
        XCTAssertFalse(tags("Cheesecake", ["Graham crackers"]).contains(.meat))
        XCTAssertFalse(tags("Risotto", ["Champagne"]).contains(.meat))
        XCTAssertFalse(tags("Gresk salat", ["Kalamata-oliven"]).contains(.meat), "Kalamata is not lamb")
        XCTAssertFalse(tags("Pasta vongole", ["Clams"]).contains(.meat), "Clams are not lamb")
        XCTAssertFalse(tags("Seitan wok", ["Seitan"]).contains(.fish), "Seitan is not saithe")
    }

    func testStocksAndSaucesGiveNoProtein() {
        XCTAssertFalse(tags("Grønnsakscurry", ["Fiskesaus"]).contains(.fish))
        XCTAssertFalse(tags("Pad thai", ["Fish sauce", "Tofu"]).contains(.fish))
        XCTAssertFalse(tags("Risotto", ["Chicken stock"]).contains(.chicken))
        XCTAssertFalse(tags("Risotto", ["Chicken broth"]).contains(.chicken))
        XCTAssertFalse(tags("Grønnsaksuppe", ["Kyllingbuljong"]).contains(.chicken))
        XCTAssertFalse(tags("Risotto", ["Vegetable broth"]).contains(.soup), "Broth is not a soup")
    }

    /// A wrong animal tag used to keep the vegetarian label away.
    func testAVegetarianDishWithStockStaysVegetarian() {
        let curry = tags("Vegetarisk curry", ["Kikerter", "Fiskesaus", "Minced garlic"])
        XCTAssertTrue(curry.contains(.vegetarian))
        XCTAssertTrue(curry.isDisjoint(with: [.fish, .chicken, .meat]))
    }

    func testNorwegianCompoundsAndPluralsAreStillFound() {
        XCTAssertTrue(tags("Middag", ["Kyllingfilet"]).contains(.chicken))
        XCTAssertTrue(tags("Middag", ["Laksefilet"]).contains(.fish))
        XCTAssertTrue(tags("Middag", ["Røykelaks"]).contains(.fish))
        XCTAssertTrue(tags("Middag", ["Grillpølser"]).contains(.meat))
        XCTAssertTrue(tags("Middag", ["Seifilet"]).contains(.fish))
        XCTAssertTrue(tags("Middag", ["Prawns"]).contains(.fish))
        XCTAssertTrue(tags("Middag", ["Minced beef"]).contains(.meat))
        XCTAssertTrue(tags("Fiskesuppe").isSuperset(of: [.fish, .soup]))
        XCTAssertTrue(tags("Spaghetti bolognese", ["Kjøttdeig", "Spaghetti"]).isSuperset(of: [.pasta, .meat]))
    }

    func testTheTimeIsStillReadWhenGiven() {
        XCTAssertTrue(RecipeClassifier.tags(name: "Suppe", ingredients: [], prepMinutes: 20).contains(.quick))
    }
}
