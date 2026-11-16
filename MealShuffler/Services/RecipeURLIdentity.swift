import Foundation

enum RecipeURLIdentity {
    static func normalized(_ url: URL) -> String {
        guard var value = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        value.fragment = nil; value.host = value.host?.lowercased()
        value.queryItems = value.queryItems?.filter { !isTracking($0.name) }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        if value.queryItems?.isEmpty == true { value.queryItems = nil }
        if value.path.count > 1, value.path.hasSuffix("/") { value.path.removeLast() }
        return value.string ?? url.absoluteString
    }

    /// The same link without the parameters that only say where it was clicked.
    ///
    /// A recipe shared from Facebook or a newsletter arrives carrying `fbclid` or `mc_eid`,
    /// which then travelled on in every saved recipe, share link and Bring! export. Only
    /// those parameters go; the path, every other query item and the fragment stay exactly
    /// as written, since some sites need them to find the recipe.
    static func cleaned(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let items = components.percentEncodedQueryItems, !items.isEmpty else { return url }
        let kept = items.filter { !isTracking($0.name) }
        guard kept.count != items.count else { return url }
        components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return components.url ?? url
    }

    private static let trackingNames: Set<String> = ["fbclid", "gclid", "mc_cid", "mc_eid"]

    private static func isTracking(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasPrefix("utm_") || trackingNames.contains(lowered)
    }
}
