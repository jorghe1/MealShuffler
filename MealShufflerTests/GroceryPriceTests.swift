import XCTest
@testable import MealShuffler

final class GroceryPriceTests: XCTestCase {

    func testBasketPriceEstimateDecodesWorkerPayload() throws {
        let json = """
        {
          "currency": "NOK",
          "totalNOK": 149.4,
          "pricedCount": 2,
          "unpricedCount": 1,
          "cachedCount": 1,
          "items": [
            { "name": "Laks", "priceNOK": 119.5, "store": "Rema 1000", "productName": "Laksefilet", "unitPriceNOK": 239.0, "unit": "kg" },
            { "name": "Poteter", "priceNOK": 29.9, "store": "Kiwi", "productName": "Poteter 1kg", "unitPriceNOK": 29.9, "unit": "kg" },
            { "name": "Ukjent", "priceNOK": null, "store": null, "productName": null, "unitPriceNOK": null, "unit": null }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(BasketPriceEstimate.self, from: json)
        XCTAssertEqual(decoded.currency, "NOK")
        XCTAssertEqual(decoded.totalNOK, 149.4, accuracy: 0.01)
        XCTAssertEqual(decoded.pricedCount, 2)
        XCTAssertEqual(decoded.unpricedCount, 1)
        XCTAssertEqual(decoded.items.first?.store, "Rema 1000")
    }

    func testEmptyBasketReturnsZeroWithoutNetworkCall() async throws {
        let config = RemoteRecipeExtractor.Configuration(baseURL: URL(string: "https://example.invalid")!)
        let client = GroceryPriceClient(configuration: config)
        let estimate = try await client.estimate(for: [])
        XCTAssertEqual(estimate.totalNOK, 0)
        XCTAssertEqual(estimate.pricedCount, 0)
        XCTAssertTrue(estimate.items.isEmpty)
    }
}
