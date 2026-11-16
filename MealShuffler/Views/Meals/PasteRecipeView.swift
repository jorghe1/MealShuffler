import SwiftUI
import UIKit

/// Paste a recipe in as text.
///
/// The third way people actually have a recipe -- copied out of a message, an email, a note
/// or a social post that no link can be made of. There was no way to do it in the app at all:
/// the only route was sharing text in from elsewhere, and that then reported that the import
/// service was not set up.
struct PasteRecipeView: View {
    @Environment(\.dismiss) private var dismiss
    private let sourceDraft: ImportedRecipeDraft
    @State private var handedOff = false
    let imported: (ImportedRecipeDraft) -> Void

    @State private var text = ""
    @State private var isReading = false
    @State private var readingTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var discarded = false

    init(draft: ImportedRecipeDraft = ImportedRecipeDraft(), imported: @escaping (ImportedRecipeDraft) -> Void) {
        sourceDraft = draft
        _text = State(initialValue: draft.sourceText ?? "")
        self.imported = imported
    }

    private var pendingDraft: ImportedRecipeDraft {
        var draft = sourceDraft
        draft.sourceText = text
        return draft
    }

    /// Opened from a draft card in the library rather than started here: a draft saved by
    /// this screen always carries its text.
    private var isResumedDraft: Bool { sourceDraft.sourceText != nil }

    private var canRead: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 && !isReading
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                TextEditor(text: $text)
                    .font(.body)
                    .padding(.horizontal, AppTheme.Space.m)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("Paste the recipe here — the name, the ingredients, and the steps.")
                                .font(.body).foregroundStyle(AppTheme.muted)
                                .padding(.horizontal, 17).padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                    }

                VStack(alignment: .leading, spacing: AppTheme.Space.m) {
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(AppTheme.warning)
                    }
                    Text("A heading like “Ingredients” helps, but is not required. You can correct everything before it is saved.")
                        .font(.caption).foregroundStyle(AppTheme.muted)

                    HStack(spacing: 10) {
                        // The system paste button needs no "Allow Paste" prompt, and it adds to
                        // what is typed instead of replacing it: a recipe often comes in two
                        // copies, the ingredients from one place and the steps from another.
                        PasteButton(payloadType: String.self) { strings in
                            let pasted = strings.joined(separator: "\n")
                            Task { @MainActor in append(pasted) }
                        }
                        .tint(AppTheme.accent)

                        Button {
                            readingTask = Task { await read() }
                        } label: {
                            HStack {
                                Text("Read recipe")
                                if isReading { ProgressView().padding(.leading, AppTheme.Space.xs) }
                            }
                        }
                        .buttonStyle(.primary)
                        .disabled(!canRead)
                    }
                }
                .padding(20)
            }
            .appBackground()
            .task(id: text) {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    if !handedOff && !discarded && !text.isEmpty { try RecipeLibraryStorage.saveDraft(pendingDraft) }
                } catch is CancellationError { }
                catch { errorMessage = error.localizedDescription }
            }
            .onDisappear {
                readingTask?.cancel()
                if !handedOff && !discarded && !text.isEmpty { do { try RecipeLibraryStorage.saveDraft(pendingDraft) } catch { errorMessage = error.localizedDescription } }
            }
            .navigationTitle("Paste a recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
    }

    private func append(_ pasted: String) {
        guard !pasted.isEmpty else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = pasted
        } else {
            text += (text.hasSuffix("\n") ? "" : "\n") + pasted
        }
    }

    /// Cancel means cancel: the autosave and the save on closing used to leave a draft anyway.
    /// A draft resumed from the library stays as it was saved; only one begun here goes.
    private func cancel() {
        discarded = true
        readingTask?.cancel()
        if !isResumedDraft { RecipeLibraryStorage.removeDraft(sourceDraft.id) }
        dismiss()
    }

    private func read() async {
        isReading = true
        errorMessage = nil
        defer { isReading = false }
        do {
            try RecipeLibraryStorage.saveDraft(pendingDraft)
            var draft = try await RecipeCapture.extractText(text)
            try Task.checkCancellation()
            draft.id = sourceDraft.id
            try RecipeLibraryStorage.saveDraft(draft)
            handedOff = true
            imported(draft)
        } catch is CancellationError { }
        catch {
            errorMessage = error.localizedDescription
        }
    }
}
