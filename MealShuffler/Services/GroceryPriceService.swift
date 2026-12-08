import Foundation

/// A single ingredient's lowest-priced Norwegian grocery quote returned by `/v1/prices/estimate`.
struct StorePriceQuote: Codable, Hashable, Identifiable {
    var id: String { name.lowercased() }
    let name: String
    let priceNOK: Double?
    let store: String?
    let productName: String?
    let unitPriceNOK: Double?
    let unit: String?
}

/// Estimated shopping-basket total from Norwegian grocery chains (Kassalapp proxy).
struct BasketPriceEstimate: Codable, Hashable {
    let currency: String
    let totalNOK: Double
    let pricedCount: Int
    let unpricedCount: Int
    let cachedCount: Int
    let items: [StorePriceQuote]
}

enum GroceryPriceError: Error, Equatable {
    case notConfigured
    case rateLimited
    case unavailable
}

/// Optional client for real Norwegian grocery prices via the Cloudflare Worker's Kassalapp proxy.
///
/// Only called when `FeatureFlags.storePricesEnabled` is true and the Worker is configured
/// with `KASSALAPP_API_TOKEN`. Degrades silently to `.notConfigured` when unavailable.
struct GroceryPriceClient {
    let configuration: RemoteRecipeExtractor.Configuration
    private let session: URLSession

    init(configuration: RemoteRecipeExtractor.Configuration, session: URLSession = .shared) {
        self.configuration = configuration
        self.session = session
    }

    private struct RequestBody: Encodable {
        struct Item: Encodable {
            let name: String
            let quantity: Double?
            let unit: String?
        }
        let items: [Item]
    }

    private struct ErrorBody: Decodable {
        let code: String?
    }

    func estimate(for items: [GroceryItem]) async throws -> BasketPriceEstimate {
        let payload = RequestBody(items: items.prefix(60).map { item in
            RequestBody.Item(
                name: item.name,
                quantity: item.quantity > 0 ? item.quantity : nil,
                unit: item.unit.isEmpty ? nil : item.unit
            )
        })
        guard !payload.items.isEmpty else {
            return BasketPriceEstimate(currency: "NOK", totalNOK: 0, pricedCount: 0, unpricedCount: 0, cachedCount: 0, items: [])
        }

        var request = URLRequest(url: configuration.baseURL.appendingPathComponent("v1/prices/estimate"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(DeviceIdentity.serviceKey.uuidString, forHTTPHeaderField: "X-Install-Id")
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GroceryPriceError.unavailable }
        guard (200...299).contains(http.statusCode) else {
            if let error = try? JSONDecoder().decode(ErrorBody.self, from: data) {
                switch error.code {
                case "prices_unavailable": throw GroceryPriceError.notConfigured
                case "rate_limited": throw GroceryPriceError.rateLimited
                default: break
                }
            }
            if http.statusCode == 429 { throw GroceryPriceError.rateLimited }
            if http.statusCode == 503 { throw GroceryPriceError.notConfigured }
            throw GroceryPriceError.unavailable
        }

        return try JSONDecoder().decode(BasketPriceEstimate.self, from: data)
    }
}
