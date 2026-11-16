import Foundation

/// One place that decides how recipes get extracted.
///
/// The local parsers stay first in the chain even once the service is deployed: structured
/// markup is instant and costs nothing, and an outage should degrade import rather than
/// break it. The remote extractor is what handles everything the local one cannot -- the
/// pages without schema.org markup, and photographs.
enum RecipeCapture {
    static var remoteConfiguration: RemoteRecipeExtractor.Configuration? {
        guard UserDefaults.standard.bool(forKey: "online-extraction-enabled") else { return nil }
        return RemoteRecipeExtractor.Configuration.fromBundle()
    }

    /// Links: try the on-device schema.org parser, then the service.
    static var urlExtractor: any RecipeExtractor {
        guard let configuration = remoteConfiguration else { return RecipeImportService() }
        return ChainedRecipeExtractor(extractors: [
            RecipeImportService(),
            RemoteRecipeExtractor(configuration: configuration)
        ])
    }

    /// Text pasted in or shared from another app.
    ///
    /// The service reads prose far better than heuristics, so it goes first -- but it is no
    /// longer required. This was the one path with no local equivalent, which meant that with
    /// no service deployed, pasting a recipe answered with an error.
    static func extractText(_ text: String) async throws -> ImportedRecipeDraft {
        var serviceError: Error?
        if let configuration = remoteConfiguration {
            do { return try await RemoteRecipeExtractor(configuration: configuration).extract(fromText: text) }
            catch is CancellationError { throw CancellationError() }
            catch { serviceError = error /* Preserve an offline path. */ }
        }
        try Task.checkCancellation()
        do {
            var draft = try RecipeTextStructurer.draft(fromPastedText: text)
            draft.extractionNote = L10n.string("Read on this device. Check the extracted amounts and steps against the original source.")
            return draft
        } catch {
            throw preferred(serviceError, over: error)
        }
    }

    /// A scan of one or more pages.
    ///
    /// The service receives all pages together; local OCR remains available offline.
    static func extract(fromImages images: [Data], note: String = "") async throws -> ImportedRecipeDraft {
        guard !images.isEmpty, images.count <= 5 else { throw RecipeImportError.unreadableImage }
        let prepared = try images.map(RecipeImagePreparation.prepare)
        var serviceError: Error?
        if let configuration = remoteConfiguration {
            do { return try await RemoteRecipeExtractor(configuration: configuration).extract(fromImages: prepared, note: note) }
            catch is CancellationError { throw CancellationError() }
            catch { serviceError = error /* Keep the source available when the service cannot answer. */ }
        }
        try Task.checkCancellation()
        do {
            var draft = try await RecipeOCRService().recognizeRecipe(fromPages: prepared)
            draft.sourceImages = prepared
            if !note.isEmpty { draft.sourceText = (draft.sourceText ?? "") + "\n\n" + note }
            draft.extractionNote = L10n.string("Read on this device. Check the extracted amounts and steps against the original source.")
            return draft
        } catch {
            throw preferred(serviceError, over: error)
        }
    }

    /// Which failure to show when the service and the device both failed.
    ///
    /// The service's own explanation ("busy, try later", "too large") says what to do about
    /// it; the device's fallback can only say it found nothing. A fallback that succeeds is
    /// still used silently, so this only decides the wording of a failure.
    static func preferred(_ serviceError: Error?, over fallbackError: Error) -> Error {
        if fallbackError is CancellationError { return fallbackError }
        if let service = serviceError as? RecipeImportError, case .service = service { return service }
        return fallbackError
    }

    static func extract(_ capture: CapturedRecipe) async throws -> ImportedRecipeDraft {
        var draft: ImportedRecipeDraft
        if let url = capture.url { draft = try await urlExtractor.extract(from: url) }
        else if let data = capture.imageData { draft = try await extract(fromImages: [data]) }
        else if let text = capture.text { draft = try await extractText(text) }
        else { throw RecipeImportError.recipeNotFound }
        draft.captureID = capture.id
        return draft
    }
}
