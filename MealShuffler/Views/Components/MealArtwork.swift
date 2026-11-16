import SwiftUI
import UIKit

/// One artwork policy for recipe cards, thumbnails and import previews.
///
/// In the order `body` tries them: the household's own photo of the dish, the imported recipe
/// photo (while it loads, or if it fails, whatever comes next), a hand-made drawing in the
/// asset catalog as "Dish-<meal id>", the drawn dish form, and last the emoji. A meal always
/// has a dish form, so the emoji shows for days nobody cooks (no meal: away, takeaway,
/// leftovers) and, from the emoji initialiser, when neither the name nor the tags say what the
/// dish is.
struct MealArtwork: View {
    let emoji: String
    var imageURL: URL?
    var tags: Set<MealTag> = []
    /// The household's own photo, a file in the recipe image folder.
    private var photoName: String?
    private var photo: UIImage?
    private var assetOverride: UIImage?
    /// Nil keeps the emoji: a non-cooking day, or a recipe preview with no category yet.
    private var form: DishForm?
    private var palette: DishPalette?

    init(meal: Meal?, fallbackEmoji: String = "🍽️") {
        emoji = meal?.emoji ?? fallbackEmoji
        imageURL = meal?.heroImageURL
        tags = meal?.tags ?? []
        if let meal {
            photoName = meal.photoName
            photo = meal.photoName.flatMap { DishPhotoCache.shared.image(named: $0) }
            // Both cached: this runs on every render of every row that shows the meal -- about
            // ninety times during one shuffle -- and the catalog lookup and the text folds over
            // the name and every ingredient are real work.
            assetOverride = DishArtworkCache.shared.assetOverride(for: meal.id)
            let drawing = DishArtworkCache.shared.drawing(for: meal)
            form = drawing.form
            palette = drawing.palette
        }
    }

    /// For places that know the dish only by name and tags: the share poster, the recipe
    /// editor. The name decides the form as it does for a meal, so the poster draws the same
    /// dish as the week.
    init(emoji: String, imageURL: URL? = nil, name: String = "", tags: Set<MealTag> = []) {
        self.emoji = emoji
        self.imageURL = imageURL
        self.tags = tags
        // With nothing to go on, or only tags that say nothing about the dish (quick,
        // weekend), the drawing would be a bare plate; the chosen emoji says more.
        guard !name.isEmpty || !tags.isEmpty else { return }
        let inferred = DishForm.form(name: name, tags: tags)
        if inferred != .plate {
            form = inferred
            palette = DishPalette(form: inferred, name: name, tags: tags, ingredientNames: [])
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                AppTheme.accentSoft
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else if let imageURL {
                    AsyncImage(url: imageURL) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .clipped()
                        } else {
                            fallback(in: geometry.size)
                        }
                    }
                } else {
                    fallback(in: geometry.size)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func fallback(in size: CGSize) -> some View {
        if let assetOverride {
            // Fit the whole drawing inside landscape heroes as well as square thumbnails.
            Image(uiImage: assetOverride).resizable().scaledToFit()
                .frame(width: size.width, height: size.height)
                .background(AppTheme.artworkPaper)
        } else if let form {
            DishIllustration(form: form, palette: palette)
                .frame(width: size.width, height: size.height)
        } else {
            // Non-cooking day symbols keep their meaning.
            Text(emoji)
                .font(.system(size: min(min(size.width, size.height) * 0.55, 64)))
                .frame(width: size.width, height: size.height)
        }
    }
}

/// Decoded household photos, so a row does not read and decode its JPEG every time SwiftUI
/// rebuilds the view. NSCache is itself thread-safe and drops images under memory pressure.
private final class DishPhotoCache: @unchecked Sendable {
    static let shared = DishPhotoCache()
    private let images = NSCache<NSString, UIImage>()

    func image(named name: String) -> UIImage? {
        if let cached = images.object(forKey: name as NSString) { return cached }
        guard let data = RecipeLibraryStorage.image(named: name), let image = UIImage(data: data) else { return nil }
        images.setObject(image, forKey: name as NSString)
        return image
    }
}

/// The derived drawing and the asset-catalog lookup per dish, so `MealArtwork.init` does the
/// work once rather than on every render. NSCache is itself thread-safe.
private final class DishArtworkCache: @unchecked Sendable {
    static let shared = DishArtworkCache()

    final class Drawing {
        let form: DishForm
        let palette: DishPalette

        init(form: DishForm, palette: DishPalette) {
            self.form = form
            self.palette = palette
        }
    }

    /// Boxed so a miss is remembered as well: most dishes have no drawing of their own, and
    /// NSCache cannot hold a nil.
    final class Asset {
        let image: UIImage?

        init(image: UIImage?) {
            self.image = image
        }
    }

    private let drawings = NSCache<NSString, Drawing>()
    private let assets = NSCache<NSString, Asset>()

    /// Keyed by what decides the drawing, so renaming or retagging a dish draws it afresh.
    /// Ingredients count by number only: an ingredient renamed in place keeps the old colours
    /// until the app is next launched, which is cheaper than folding them all on every render.
    func drawing(for meal: Meal) -> Drawing {
        let tags = meal.tags.map(\.rawValue).sorted().joined(separator: ",")
        let key = NSString(string: meal.id.uuidString + "|" + meal.name + "|" + tags + "|" + String(meal.ingredients.count))
        if let cached = drawings.object(forKey: key) { return cached }
        let form = DishForm.form(for: meal)
        let drawing = Drawing(form: form, palette: DishPalette(meal: meal, form: form))
        drawings.setObject(drawing, forKey: key)
        return drawing
    }

    func assetOverride(for id: UUID) -> UIImage? {
        let key = NSString(string: id.uuidString)
        if let cached = assets.object(forKey: key) { return cached.image }
        let image = UIImage(named: "Dish-" + id.uuidString)
        assets.setObject(Asset(image: image), forKey: key)
        return image
    }
}
