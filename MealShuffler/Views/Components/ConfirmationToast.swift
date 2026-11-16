import SwiftUI

/// The store's `confirmation`, shown briefly at the bottom and then gone.
///
/// For things that went as asked. A problem still gets an alert through `actionNotice`; a
/// confirmation that has to be dismissed is a confirmation too many.
struct ConfirmationToast: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let text = store.confirmation {
                Label(text, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.ink)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, AppTheme.Space.l)
                    .padding(.vertical, AppTheme.Space.m)
                    // A rounded rectangle rather than a capsule: a long Norwegian message wraps
                    // to two lines, and a two-line capsule is a fat pill.
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AppTheme.controlRadius, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
                    .padding(.horizontal, AppTheme.Space.screen)
                    .padding(.bottom, Self.bottomClearance)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .onTapGesture { store.confirmation = nil }
                    .accessibilityIdentifier("confirmation.toast")
                    .task(id: text) {
                        AccessibilityNotification.Announcement(text).post()
                        try? await Task.sleep(for: .seconds(2.5))
                        guard !Task.isCancelled, store.confirmation == text else { return }
                        store.confirmation = nil
                    }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: store.confirmation)
    }

    /// Above the tab bar (49) and the week's floating shuffle button (50, sitting 12 above
    /// the tab bar), with a little air, measured from the bottom of the safe area.
    private static let bottomClearance: CGFloat = 116
}
