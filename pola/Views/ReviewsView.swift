import SwiftUI

/// A review left on the App Store, quoted as written. Its translations are in Localizable.strings.
struct AppStoreReview: Identifiable {
    /// The reviewer's App Store nickname.
    let id: String
    let regionCode: String
    let languageCode: String
    let title: String
    let text: String

    static let all: [AppStoreReview] = [
        AppStoreReview(id: "steelad6", regionCode: "US", languageCode: "en",
                       title: "Great replacement",
                       text: "Usually shoot film but when I don’t have my camera with my I love using this app! Simple but with everything I need 🎞️"),
        AppStoreReview(id: "Hadn31", regionCode: "IT", languageCode: "it",
                       title: "Amazing app",
                       text: "Stupendaaa! Mi piace tantissimo specialmente per il fatto che funziona letteralmente come una instax (persino il tempo per sviluppare la foto) + le aggiunte delle captions! U did a great job ✨🤌🏻"),
        AppStoreReview(id: "Nene.cs", regionCode: "IT", languageCode: "it",
                       title: "BELLISSIMA",
                       text: "grafica e funzionalità top"),
    ]

    func translation(of field: String) -> String? {
        let key = "review.\(id).\(field)"
        let value = NSLocalizedString(key, comment: "Translation of an App Store review")
        return value == key ? nil : value
    }
}

/// Shown once after What's New: what people wrote on the App Store, and a way to add to it.
struct ReviewsView: View {
    var onDismiss: () -> Void

    @Environment(LanguageManager.self) private var languageManager
    @Environment(\.openURL) private var openURL

    private let accent = Color(red: 1.0, green: 0.8, blue: 0.3)
    private let background = Color(red: 0.06, green: 0.06, blue: 0.1)

    private var languageCode: String { String(languageManager.activeCode.prefix(2)) }

    /// Reviews in the reader's own language come first.
    private var reviews: [AppStoreReview] {
        AppStoreReview.all.filter { $0.languageCode == languageCode }
            + AppStoreReview.all.filter { $0.languageCode != languageCode }
    }

    var body: some View {
        ZStack {
            background.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What people say")
                            .scaledFont(30, weight: .bold, width: .expanded, relativeTo: .largeTitle)
                            .foregroundStyle(.white)
                        Text("Reviews from the App Store. What do you think of Poly?")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 40)
                    .padding(.bottom, 8)

                    ForEach(reviews) { card($0) }
                }
                .frame(maxWidth: 520, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 4) {
                    Button {
                        ReviewPrompter.openedReviewPage()
                        if let url = ReviewPrompter.writeReviewURL { openURL(url) }
                        onDismiss()
                    } label: {
                        Text("Write a Review")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: 520, minHeight: 54)
                            .background(accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    Button(action: onDismiss) {
                        Text("Not Now")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(maxWidth: 520, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 28)
                .bottomFade(background)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func card(_ review: AppStoreReview) -> some View {
        let isTranslated = review.languageCode != languageCode && review.translation(of: "text") != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { _ in Image(systemName: "star.fill") }
            }
            .font(.caption)
            .foregroundStyle(accent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("5 out of 5 stars"))

            Text(verbatim: isTranslated ? review.translation(of: "title") ?? review.title : review.title)
                .font(.headline)
                .foregroundStyle(.white)
            Text(verbatim: isTranslated ? review.translation(of: "text") ?? review.text : review.text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: source(of: review, isTranslated: isTranslated))
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func source(of review: AppStoreReview, isTranslated: Bool) -> String {
        let locale = Locale(identifier: languageManager.activeCode)
        var parts = [review.id]
        if let region = locale.localizedString(forRegionCode: review.regionCode) { parts.append(region) }
        if isTranslated { parts.append(NSLocalizedString("Translated", comment: "Marks a translated review")) }
        return parts.joined(separator: " · ")
    }
}

#Preview {
    ReviewsView(onDismiss: {})
        .environment(LanguageManager.shared)
}
