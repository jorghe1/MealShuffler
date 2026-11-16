import CoreImage.CIFilterBuiltins
import SwiftUI

/// The week as a picture, and the ways to send it on.
///
/// The picture is what travels: it reads without the app, in a family chat or a story, and it
/// carries the household's own rules next to the days they decided. The links under it send
/// the things another household can actually use -- this week's recipes and the rules that
/// made the week -- packed inside the link itself, so nothing is uploaded anywhere.
struct WeekShareView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Next week shares the way this week does: it used to get a plain-text link only.
    var nextWeek = false
    @State private var picture: Image?
    @State private var includeShopping = false
    @State private var pdfFile: SharedFile?

    private var poster: WeekPosterContent { store.weekPoster(nextWeek: nextWeek) }
    private var plan: WeeklyPlan { (nextWeek ? store.nextWeekPlan : nil) ?? store.plan }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    preview
                    if let picture {
                        ShareLink(
                            item: picture,
                            preview: SharePreview(poster.heading, image: picture)
                        ) {
                            Label("Share the picture", systemImage: "photo.on.rectangle.angled")
                        }
                        // The app's own primary style: the system prominent style drew white
                        // text on the light dark-mode green.
                        .buttonStyle(.primary)
                    }
                    printing
                    links
                    Text("Recipes and rules travel inside the link itself. Nothing is uploaded.")
                        .font(.caption).foregroundStyle(AppTheme.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
            }
            .appBackground()
            .navigationTitle(nextWeek ? L10n.string("Share next week") : L10n.string("Share this week"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { render() }
            .sheet(item: $pdfFile) { file in
                ActivityView(items: [file.url]).presentationDetents([.medium, .large])
            }
        }
    }

    /// Paper: the week on an A4 sheet for the fridge, with the shopping list on the next page
    /// if wanted. Printed directly, or as a PDF for Files, Mail or a printer elsewhere.
    private var printing: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $includeShopping) {
                Label("Include the shopping list", systemImage: "cart")
                    .font(.body.weight(.semibold)).foregroundStyle(AppTheme.ink)
            }
            .tint(AppTheme.accent)
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            Divider().padding(.leading, 52)
            Button {
                PrintDocuments.print(makePDF(), jobName: documentName)
            } label: {
                Label("Print", systemImage: "printer").shareRow()
            }
            .accessibilityIdentifier("share.print")
            Divider().padding(.leading, 52)
            Button {
                pdfFile = PrintDocuments.file(makePDF(), named: documentName).map(SharedFile.init)
            } label: {
                Label("Save or send as PDF", systemImage: "doc.richtext").shareRow()
            }
            .accessibilityIdentifier("share.pdf")
        }
        .mealCard()
    }

    private var documentName: String {
        // ISO, as the week screen and the even/odd-week home patterns count it.
        L10n.string("Week %ld", HomePattern.isoWeekNumber(of: plan.startDate))
    }

    private func makePDF() -> Data {
        let pages = PrintDocuments.pages(
            week: PrintDocuments.week(store: store, nextWeek: nextWeek),
            shopping: includeShopping ? PrintDocuments.shoppingList(store: store) : nil
        )
        return PrintDocuments.pdf(pages)
    }

    @ViewBuilder private var preview: some View {
        if let picture {
            picture.resizable().scaledToFit()
                .frame(maxHeight: 440)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.cardRadius, style: .continuous))
                .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
                .accessibilityLabel(PlanTextExporter.weeklyPlan(plan, meals: store.meals))
        } else {
            ProgressView().frame(height: 440)
        }
    }

    private var links: some View {
        VStack(spacing: 0) {
            ShareLink(item: poster.emojiSummary(link: AppLinks.appStoreURL)) {
                Label("Share as emoji", systemImage: "face.smiling").shareRow()
            }
            Divider().padding(.leading, 52)
            ShareLink(item: PlanTextExporter.weeklyPlan(plan, meals: store.meals)) {
                Label("Share as text", systemImage: "text.alignleft").shareRow()
            }
            let dinners = store.plannedMeals(nextWeek: nextWeek)
            if !dinners.isEmpty, let link = RecipeShare.link(meals: dinners, household: store.household.name) {
                Divider().padding(.leading, 52)
                ShareLink(
                    item: link,
                    subject: Text("This week's recipes"),
                    message: Text(RecipeShare.message(meals: dinners, household: store.household.name))
                ) {
                    Label("Send this week's recipes", systemImage: "book.pages").shareRow()
                }
            }
            if !HouseRulesShare.shareableRules(store.rules, meals: store.meals).isEmpty {
                Divider().padding(.leading, 52)
                ShareLink(
                    item: HouseRulesShare.link(rules: store.rules, household: store.household.name, meals: store.meals),
                    subject: Text(L10n.household("Our house rules")),
                    message: Text(HouseRulesShare.message(rules: store.rules, household: store.household.name, meals: store.meals, context: store.matchContext))
                ) {
                    Label(L10n.household("Send our house rules"), systemImage: "list.bullet.clipboard").shareRow()
                }
            }
        }
        .mealCard()
    }

    /// Drawn at three times the point size: 1080 × 1920, a full-screen story.
    private func render() {
        let poster = WeekPoster(content: self.poster, appLink: AppLinks.appStoreURL)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 3
        if let image = renderer.uiImage { picture = Image(uiImage: image) }
    }
}

private extension View {
    func shareRow() -> some View {
        self
            .font(.body.weight(.semibold))
            .foregroundStyle(AppTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
    }
}

/// The picture itself: a 9:16 card with the week, the rules that shaped it and the odds.
///
/// Fixed colours rather than theme tokens: it is an image that leaves the app, so it looks the
/// same whichever appearance the phone that made it was in.
struct WeekPoster: View {
    let content: WeekPosterContent
    /// Where the QR code in the corner leads. Without one the corner keeps the wordmark only.
    var appLink: URL? = nil

    private static let paper = Color(red: 0.97, green: 0.95, blue: 0.90)
    private static let ink = Color(red: 0.12, green: 0.16, blue: 0.12)
    private static let green = Color(red: 0.12, green: 0.42, blue: 0.28)
    private static let soft = Color(red: 0.82, green: 0.90, blue: 0.80)
    private static let muted = Color(red: 0.39, green: 0.42, blue: 0.36)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "shuffle")
                    .font(.system(size: 12, weight: .black))
                    .foregroundStyle(Self.paper)
                    .frame(width: 24, height: 24)
                    .background(Self.green)
                    .clipShape(Circle())
                Text(content.weekLabel.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(Self.green)
            }
            Text(content.heading)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .foregroundStyle(Self.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .padding(.top, 8)

            Spacer(minLength: 12)

            VStack(spacing: 6) {
                ForEach(content.days) { day in row(day) }
            }

            Spacer(minLength: 12)
            footer
        }
        .padding(24)
        .frame(width: 360, height: 640)
        .background(background)
    }

    private var background: some View {
        ZStack {
            Self.paper
            Circle().fill(Self.soft.opacity(0.7)).frame(width: 260).offset(x: 150, y: -290)
            Circle().fill(Self.soft.opacity(0.45)).frame(width: 180).offset(x: -170, y: 300)
        }
    }

    private func row(_ day: WeekPosterContent.Day) -> some View {
        HStack(spacing: 10) {
            Text(day.day.shortName.uppercased())
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundStyle(Self.green)
                .frame(width: 34, alignment: .leading)
            // The dish's name as well as its tags, so a fish gratin is drawn as the baking dish
            // it is in the app rather than as a fish fillet.
            MealArtwork(emoji: day.emoji, name: day.dishName, tags: day.tags)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(day.title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(Self.ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                if let badge = day.badge {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .black))
                        Text(badge).font(.system(size: 10, weight: .bold, design: .rounded)).lineLimit(1)
                    }
                    .foregroundStyle(Self.green)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Self.soft)
                    .clipShape(Capsule())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .background(Color.white.opacity(0.8))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var footer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            footerText
            Spacer(minLength: 0)
            if let appLink, let code = QRCode.image(for: appLink) {
                VStack(spacing: 3) {
                    Image(uiImage: code)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 58, height: 58)
                        .padding(4)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text("Shuffle your own week")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(Self.green)
                        .multilineTextAlignment(.center)
                        .frame(width: 76)
                }
            }
        }
    }

    private var footerText: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                if content.activeRuleCount > 0 {
                    Label(L10n.string("%ld active rules", content.activeRuleCount), systemImage: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Self.green)
                }
                Text(content.mix.joined(separator: "  "))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Self.ink)
            }
            if let kept = content.rulesKept, content.activeRuleCount > 0 {
                Text(L10n.string("%ld of %ld house rules kept ✓", kept, content.activeRuleCount))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.ink)
            }
            Text("Shuffled with Meal Shuffler")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Self.muted)
        }
    }
}

/// A QR code for a link, drawn crisp at any size by scaling with `.interpolation(.none)`.
enum QRCode {
    static func image(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
