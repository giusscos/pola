import StoreKit
import SwiftUI

// MARK: - Premium catalogue

enum PremiumFeature: CaseIterable {
    case filmStocks
    case lenses
    case frameColors
    case frameFormats
    case doubleExposure
    case captionStyle
    case dateStamp
    case widget
    case printSheets
    case cleanExports
    case appIcons

    var icon: String {
        switch self {
        case .filmStocks:   "camera.filters"
        case .lenses:       "camera.aperture"
        case .frameColors:  "paintpalette.fill"
        case .frameFormats: "aspectratio.fill"
        case .doubleExposure: "square.on.square"
        case .captionStyle: "textformat"
        case .dateStamp:    "calendar.badge.clock"
        case .widget:       "apps.iphone"
        case .printSheets:  "printer.fill"
        case .cleanExports: "checkmark.shield.fill"
        case .appIcons:     "app.badge"
        }
    }

    var color: Color {
        switch self {
        case .filmStocks:   Color(red: 1.0, green: 0.78, blue: 0.2)
        case .lenses:       Color(red: 0.55, green: 0.80, blue: 0.95)
        case .frameColors:  Color(red: 1.0, green: 0.45, blue: 0.55)
        case .frameFormats: Color(red: 0.35, green: 0.85, blue: 0.9)
        case .doubleExposure: Color(red: 0.55, green: 0.6, blue: 1.0)
        case .captionStyle: Color(red: 0.7, green: 0.4, blue: 1.0)
        case .dateStamp:    Color(red: 1.0, green: 0.55, blue: 0.15)
        case .widget:       Color(red: 0.95, green: 0.6, blue: 0.85)
        case .printSheets:  Color(red: 0.3, green: 0.65, blue: 1.0)
        case .cleanExports: Color(red: 0.2, green: 0.85, blue: 0.6)
        case .appIcons:     Color(red: 1.0, green: 0.55, blue: 0.15)
        }
    }

    var title: String {
        switch self {
        case .filmStocks:   String(format: NSLocalizedString("%d Film Stocks", comment: ""), allFilters.count)
        case .lenses:       String(format: NSLocalizedString("%d Lenses", comment: ""), Lens.allCases.count)
        case .frameColors:  NSLocalizedString("Colored Frames", comment: "")
        case .frameFormats: NSLocalizedString("Frame Formats", comment: "")
        case .doubleExposure: NSLocalizedString("Double Exposure", comment: "")
        case .captionStyle: NSLocalizedString("Caption Style", comment: "")
        case .dateStamp:    NSLocalizedString("Date Stamp", comment: "")
        case .widget:       NSLocalizedString("Memories Widget", comment: "")
        case .printSheets:  NSLocalizedString("Print Sheets", comment: "")
        case .cleanExports: NSLocalizedString("Clean Exports", comment: "")
        case .appIcons:     NSLocalizedString("App Icons", comment: "")
        }
    }

    var subtitle: String {
        switch self {
        case .filmStocks:   "Classic, Instant and Weird Film packs"
        case .lenses:       "Grain, soft corners and light leaks"
        case .frameColors:  "Any border color, on any print"
        case .frameFormats: "Square, Wide and Mini sizes"
        case .doubleExposure: "Two shots blended on one print"
        case .captionStyle: "6 fonts, for all prints or just one"
        case .dateStamp:    "Retro date imprint on your shots"
        case .widget:       "A print a day on your Home Screen"
        case .printSheets:  "A4 layouts ready to print at home"
        case .cleanExports: "No logo on shares and saves"
        case .appIcons:     "7 film-stock colors for your Home Screen"
        }
    }

    /// Paywall subtitle when the paywall was opened by tapping this feature.
    var pitch: String {
        switch self {
        case .filmStocks:   "Every film stock, every look."
        case .lenses:       "Grain and vintage optics, stacked on top of any film."
        case .frameColors:  "Give every print its own color."
        case .frameFormats: "Shoot square, wide or mini."
        case .doubleExposure: "Layer two shots into one dreamy print."
        case .captionStyle: "Make every caption yours."
        case .dateStamp:    "Stamp the date like a real film camera."
        case .widget:       "Relive a print every day on your Home Screen."
        case .printSheets:  "Print your instant photos at home."
        case .cleanExports: "Share your prints without the logo."
        case .appIcons:     "Give your Home Screen a splash of film color."
        }
    }
}

enum PaywallContext: Equatable, Identifiable {
    case general
    case onboarding
    case milestone
    case filter(String)
    case feature(PremiumFeature)

    var highlighted: PremiumFeature? {
        switch self {
        case .filter: .filmStocks
        case .feature(let f): f
        default: nil
        }
    }

    var id: String { analyticsName }

    var analyticsName: String {
        switch self {
        case .general: "general"
        case .onboarding: "onboarding"
        case .milestone: "milestone"
        case .filter(let name): "filter:\(name)"
        case .feature(let f): "feature:\(f)"
        }
    }
}

// MARK: - Paywall

struct PaywallView: View {
    @Environment(PremiumManager.self) private var premium
    var context: PaywallContext = .general
    /// The user's own photo, used to preview a locked filter on something they shot.
    var previewImage: UIImage? = nil
    var onClose: (() -> Void)? = nil

    @State private var selectedProductID = PremiumManager.yearlyID
    @State private var didUnlock = false
    @State private var filterPreview: UIImage? = nil
    @State private var sampleImages: [UIImage?] = [nil, nil, nil]
    @State private var showsSamples = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trialEligibleIDs: Set<String> = []

    private let accent = Color(red: 1.0, green: 0.8, blue: 0.3)
    @Environment(\.colorSchemeContrast) private var contrast

    /// Secondary text opacity on the dark background: at least 4.5:1, higher with Increase Contrast.
    private func dimmed(_ opacity: Double) -> Double {
        contrast == .increased ? max(opacity, 0.85) : opacity
    }

    private var orderedFeatures: [PremiumFeature] {
        guard let first = context.highlighted else { return PremiumFeature.allCases }
        return [first] + PremiumFeature.allCases.filter { $0 != first }
    }

    private var contextFilter: FilmFilter? {
        if case .filter(let name) = context { return filmFilter(named: name) }
        return nil
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.1).ignoresSafeArea()

            if didUnlock {
                PremiumWelcomeView {
                    onClose?()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                paywallContent
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if premium.isPremium {
                onClose?()
                return
            }
            Analytics.track(.paywallShown, ["context": context.analyticsName])
            ReviewPrompter.paywallShown()
        }
        .onDisappear {
            if !didUnlock && !premium.isPremium {
                Analytics.track(.paywallDismissed, ["context": context.analyticsName])
            }
        }
        .onChange(of: premium.isPremium) { _, newValue in
            guard newValue else { return }
            withAnimation(.spring(duration: 0.5, bounce: 0.2)) { didUnlock = true }
        }
        .task { renderFilterPreview() }
        .task { await renderSamples() }
        .task {
            // Retry while the paywall is open, so it recovers once the connection is back.
            while premium.products.isEmpty, !Task.isCancelled {
                await premium.loadProductsIfNeeded()
                if premium.products.isEmpty { try? await Task.sleep(for: .seconds(5)) }
            }
        }
        .task(id: premium.products.map(\.id)) { await loadTrialEligibility() }
    }

    private var selectedProduct: Product? {
        premium.products.first(where: { $0.id == selectedProductID }) ?? premium.products.first
    }

    private func hasEligibleTrial(_ product: Product) -> Bool {
        product.freeTrialPeriod != nil && trialEligibleIDs.contains(product.id)
    }

    private func loadTrialEligibility() async {
        var eligible: Set<String> = []
        for product in premium.products where product.freeTrialPeriod != nil {
            if await product.subscription?.isEligibleForIntroOffer == true {
                eligible.insert(product.id)
            }
        }
        trialEligibleIDs = eligible
    }

    private var paywallContent: some View {
        ZStack {
            if context != .onboarding {
                Circle()
                    .fill((contextFilter?.color ?? accent).opacity(0.14))
                    .frame(width: 320, height: 320)
                    .blur(radius: 80)
                    .offset(y: -200)
                    .accessibilityHidden(true)
            }

            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    if contextFilter != nil {
                        filterHeader
                    } else {
                        header
                    }
                    // Plans first, so the prices are on screen without scrolling.
                    pricingSection
                        .padding(.bottom, 20)
                    leadingFeature
                    featureList
                    footerButtons
                }
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .topTrailing) {
                if let onClose {
                    closeButton(onClose)
                        .accessibilitySortPriority(1)
                }
            }
            // Pinned so the purchase button is always visible without scrolling.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ctaButton
                    .padding(.top, 20)
                    .padding(.bottom, 8)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.06, green: 0.06, blue: 0.1).opacity(0), Color(red: 0.06, green: 0.06, blue: 0.1)],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
            }
        }
    }

    /// Always-visible way out, in every context; "Continue for Free" stays at the bottom too.
    private func closeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.12), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .accessibilityLabel(Text("Close"))
    }

    // MARK: - Header

    private var headerTitle: String {
        context == .milestone ? "You're on a roll" : "Poly Premium"
    }

    private var headerSubtitle: String {
        switch context {
        case .milestone: "Take your prints further with every film stock, frame and font."
        case .feature(let f): f.pitch
        default: "Unlock the full experience"
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            if samples.isEmpty {
                featureIcon
            } else {
                sampleFan
            }

            Text(LocalizedStringKey(headerTitle))
                .scaledFont(30, weight: .bold, width: .expanded, relativeTo: .largeTitle)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 32)

            Text(LocalizedStringKey(headerSubtitle))
                .scaledFont(16, relativeTo: .subheadline)
                .foregroundStyle(.white.opacity(dimmed(0.7)))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .padding(.bottom, 22)
    }

    private var featureIcon: some View {
        let color = context.highlighted?.color ?? accent
        return Image(systemName: context.highlighted?.icon ?? "crown.fill")
            .font(.system(size: 34))
            .foregroundStyle(color)
            .frame(width: 80, height: 80)
            .background(color.opacity(0.15), in: Circle())
            .padding(.top, 36)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
    }

    // MARK: - Sample prints

    private struct Sample {
        var film: String? = nil
        var lens: Lens? = nil
        var caption: String
        var format: FrameFormat = .classic
        var paper: Color = .white
        var ink: Color = .black.opacity(0.65)
        var font: PolaroidFont = .handwriting
        var isStamped = false
    }

    /// Three prints that show what is being sold: left, middle, right. Empty for features that
    /// don't change how a print looks.
    private var samples: [Sample] {
        switch context.highlighted {
        case .lenses:
            return Lens.allCases.map { Sample(lens: $0, caption: $0.name) }
        case .frameColors:
            return [("SOLVA", Color.black.opacity(0.65)), ("FLÄRN", .black.opacity(0.65)), ("VYLUR", .white.opacity(0.9))]
                .map { name, ink in Sample(film: name, caption: name, paper: filmFilter(named: name)?.color ?? .white, ink: ink) }
        case .frameFormats:
            return [Sample(film: "SOLVA", caption: "", format: .square), Sample(film: "FLÄRN", caption: "", format: .wide),
                    Sample(film: "LILJA", caption: "", format: .mini)]
        case .captionStyle:
            return [Sample(film: "SOLVA", caption: "Big Sur", font: .serif), Sample(film: "FLÄRN", caption: "Big Sur"),
                    Sample(film: "LILJA", caption: "Big Sur", font: .sansExpanded)]
        case .dateStamp:
            return ["GRÅLT", "FLÄRN", "LILJA"].map { Sample(film: $0, caption: $0, isStamped: true) }
        case nil, .filmStocks:
            return ["FROSINN", "FLÄRN", "SKIFT"].map { Sample(film: $0, caption: $0) }
        default:
            return []
        }
    }

    private var sampleFan: some View {
        let samples = samples
        return ZStack {
            ForEach([0, 2, 1], id: \.self) { index in
                let side = CGFloat(index - 1)
                let sample = samples[index]
                SamplePrint(image: sampleImages[index], caption: sample.caption, width: side == 0 ? 124 : 104,
                            aspect: sample.format.imageAspect, paper: sample.paper, ink: sample.ink, font: sample.font,
                            dateStamp: sample.isStamped ? polaroidDateStampText(.now) : nil)
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 5)
                    .rotationEffect(.degrees(showsSamples ? side * 9 : 0))
                    .offset(x: showsSamples ? side * 104 : 0, y: abs(side) * 10)
            }
        }
        .frame(height: 176)
        .padding(.top, 40)
        .padding(.bottom, 14)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.7, bounce: 0.3).delay(0.15)) { showsSamples = true }
        }
    }

    private func renderSamples() async {
        let samples = samples
        guard contextFilter == nil, !samples.isEmpty,
              let reference = UIImage(named: "filter_reference")?.preparingThumbnail(of: CGSize(width: 400, height: 400))
        else { return }
        for (index, sample) in samples.enumerated() {
            sampleImages[index] = await FilmStockPreviews.renderPrint(filmFilter(named: sample.film)?.effect,
                                                                      lens: sample.lens, from: reference)
        }
    }

    private var filterHeader: some View {
        VStack(spacing: 14) {
            if let filter = contextFilter {
                SamplePrint(image: filterPreview, caption: filter.name, width: 184)
                .shadow(color: filter.color.opacity(0.45), radius: 24, y: 8)
                .rotationEffect(.degrees(-3))
                .padding(.top, 44)
                .padding(.bottom, 10)
                .animation(.easeOut(duration: 0.3), value: filterPreview != nil)

                Text(String(format: NSLocalizedString("Shoot with %@", comment: ""), filter.name))
                    .scaledFont(28, weight: .bold, width: .expanded, relativeTo: .largeTitle)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 32)

                Text(verbatim: previewImage == nil
                     ? String(format: NSLocalizedString("Unlock all %d film stocks and keep every look.", comment: ""), allFilters.count)
                     : String(format: NSLocalizedString("This is your last photo on %1$@. Unlock all %2$d film stocks and keep every look.", comment: ""), filter.name, allFilters.count))
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(dimmed(0.7)))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
        }
        .padding(.bottom, 24)
    }

    private func renderFilterPreview() {
        guard let effect = contextFilter?.effect,
              let base = previewImage ?? UIImage(named: "filter_reference") else { return }
        let small = base.preparingThumbnail(of: CGSize(width: 600, height: 800)) ?? base
        filterPreview = effect.apply(to: small)
    }

    // MARK: - Features

    // Two-column grid keeps all features and the plans above the fold on most phones.
    private var featureList: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(orderedFeatures.dropFirst(), id: \.self) { f in
                VStack(alignment: .leading, spacing: 8) {
                    featureBadge(f)
                    featureText(f, reservesTwoLines: true)
                }
                .modifier(FeatureCard(outline: nil))
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    /// The feature someone tapped, or the films, across both columns.
    @ViewBuilder
    private var leadingFeature: some View {
        if let f = orderedFeatures.first {
            HStack(spacing: 12) {
                featureBadge(f)
                featureText(f)
            }
            .modifier(FeatureCard(outline: context.highlighted == nil ? nil : f.color))
            .padding(.horizontal, 24)
            .padding(.bottom, 10)
        }
    }

    private func featureBadge(_ f: PremiumFeature) -> some View {
        Image(systemName: f.icon)
            .font(.system(size: 15))
            .foregroundStyle(f.color)
            .frame(width: 34, height: 34)
            .background(f.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
    }

    private func featureText(_ f: PremiumFeature, reservesTwoLines: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: f.title)
                .scaledFont(14, weight: .semibold, relativeTo: .footnote)
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(LocalizedStringKey(f.subtitle))
                .scaledFont(12, relativeTo: .caption)
                .foregroundStyle(.white.opacity(dimmed(0.65)))
                .lineLimit(2, reservesSpace: reservesTwoLines)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct FeatureCard: ViewModifier {
        /// Set for the feature that opened the paywall.
        let outline: Color?

        func body(content: Content) -> some View {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .accessibilityElement(children: .combine)
                .background(.white.opacity(outline == nil ? 0.05 : 0.09), in: RoundedRectangle(cornerRadius: 14))
                .overlay {
                    if let outline {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(outline.opacity(0.6), lineWidth: 1)
                    }
                }
        }
    }

    // MARK: - Pricing

    @ViewBuilder
    private var pricingSection: some View {
        if premium.products.isEmpty {
            placeholderPricing
        } else {
            VStack(spacing: 10) {
                ForEach(premium.products) { product in
                    productCard(product)
                }
            }
            .padding(.horizontal, 24)
        }
    }

    private func productCard(_ product: Product) -> some View {
        let isSelected = selectedProductID == product.id
        let isYearly   = product.id == PremiumManager.yearlyID

        return Button {
            withAnimation(.spring(duration: 0.2, bounce: 0.1)) {
                selectedProductID = product.id
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(verbatim: PremiumManager.planName(for: product.id) ?? product.displayName)
                            .scaledFont(15, weight: .semibold, relativeTo: .subheadline)
                            .foregroundStyle(.white)
                        if hasEligibleTrial(product), let trial = product.freeTrialText {
                            badge(String(format: NSLocalizedString("%@ FREE", comment: ""), trial).uppercased(),
                                  color: Color(red: 0.2, green: 0.85, blue: 0.6))
                        } else if isYearly {
                            badge(NSLocalizedString("BEST VALUE", comment: ""), color: accent)
                        }
                    }
                    Text(verbatim: planSubtitle(for: product))
                        .font(.system(size: 12))
                        .foregroundStyle(isYearly && savingsPercent(for: product) != nil ? accent.opacity(0.85) : .white.opacity(dimmed(0.65)))
                }

                Spacer()

                Text(product.displayPrice)
                    .scaledFont(16, weight: .bold, relativeTo: .subheadline)
                    .foregroundStyle(.white)

                ZStack {
                    Circle()
                        .strokeBorder(isSelected ? accent : .white.opacity(0.25), lineWidth: 1.5)
                        .frame(width: 22, height: 22)
                    if isSelected {
                        Circle()
                            .fill(accent)
                            .frame(width: 12, height: 12)
                    }
                }
            }
            .padding(14)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(isSelected ? .white.opacity(0.1) : .white.opacity(0.04))
                    .overlay {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(accent.opacity(0.45), lineWidth: 1)
                        }
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: planAccessibilityLabel(for: product)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selectedProductID)
    }

    /// "Yearly, 7 days free, then $19.99 a year" — the whole plan read as one element.
    private func planAccessibilityLabel(for product: Product) -> String {
        let name = PremiumManager.planName(for: product.id) ?? product.displayName
        if hasEligibleTrial(product), let trial = product.freeTrialText {
            return [name, String(format: NSLocalizedString("%@ free, then %@.", comment: "Plan read by VoiceOver"),
                                 trial, product.pricePerPeriodText)].joined(separator: ", ")
        }
        if product.subscription == nil {
            return [name, product.displayPrice, planSubtitle(for: product)].joined(separator: ", ")
        }
        return [name, product.pricePerPeriodText, planSubtitle(for: product)].joined(separator: ", ")
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 9, weight: .bold).width(.expanded))
            .foregroundStyle(.black)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color, in: Capsule())
    }

    /// Yearly vs. twelve monthly payments, rounded down so we never overstate the saving.
    private func savingsPercent(for yearly: Product) -> Int? {
        guard yearly.id == PremiumManager.yearlyID,
              let monthly = premium.products.first(where: { $0.id == PremiumManager.monthlyID }) else { return nil }
        let fullYear = NSDecimalNumber(decimal: monthly.price * 12).doubleValue
        let yearlyPrice = NSDecimalNumber(decimal: yearly.price).doubleValue
        guard fullYear > 0, yearlyPrice < fullYear else { return nil }
        let percent = Int(((fullYear - yearlyPrice) / fullYear * 100).rounded(.down))
        return percent > 0 ? percent : nil
    }

    private func planSubtitle(for product: Product) -> String {
        switch product.id {
        case PremiumManager.yearlyID:
            if let percent = savingsPercent(for: product) {
                return String(format: NSLocalizedString("%@/mo · save %d%%", comment: ""), product.monthlyEquivalentText, percent)
            }
            return NSLocalizedString("Billed yearly", comment: "")
        case PremiumManager.monthlyID:
            return NSLocalizedString("Billed monthly", comment: "")
        default:
            return NSLocalizedString("One-time purchase", comment: "")
        }
    }

    private var placeholderPricing: some View {
        VStack(spacing: 10) {
            ForEach(["Monthly", "Yearly", "Lifetime"], id: \.self) { name in
                HStack {
                    Text(LocalizedStringKey(name))
                        .scaledFont(15, weight: .semibold, relativeTo: .subheadline)
                    Spacer()
                    Text("–")
                }
                .padding(14)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .redacted(reason: .placeholder)
    }

    // MARK: - CTA

    private var ctaTitle: String {
        if let product = selectedProduct, hasEligibleTrial(product), let trial = product.freeTrialText {
            return String(format: NSLocalizedString("Try %@ free", comment: ""), trial)
        }
        return NSLocalizedString("Unlock Premium", comment: "")
    }

    /// What the user will be charged, shown right under the button (required for free trials).
    private var ctaDisclosure: String? {
        guard let product = selectedProduct else { return nil }
        if product.subscription == nil {
            return NSLocalizedString("One-time purchase. Yours forever.", comment: "")
        }
        if hasEligibleTrial(product), let trial = product.freeTrialText {
            let terms = String(format: NSLocalizedString("%@ free, then %@. Cancel anytime.", comment: ""), trial, product.pricePerPeriodText)
            guard let days = product.freeTrialDays, TrialReminder.canRemind(trialDays: days) else { return terms }
            return terms + "\n" + NSLocalizedString("We'll remind you 2 days before it ends.", comment: "Paywall, under the free trial terms")
        }
        return String(format: NSLocalizedString("%@. Cancel anytime.", comment: ""), product.pricePerPeriodText)
    }

    private var ctaButton: some View {
        VStack(spacing: 8) {
            purchaseButton
            if let ctaDisclosure {
                Text(verbatim: ctaDisclosure)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(dimmed(0.7)))
                    .multilineTextAlignment(.center)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: ctaDisclosure)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: 560)
    }

    private var purchaseButton: some View {
        Button {
            guard let product = selectedProduct else { return }
            Task { await premium.purchase(product) }
        } label: {
            ZStack {
                if premium.isPurchasing {
                    ProgressView().tint(.black)
                } else {
                    Text(verbatim: ctaTitle)
                        .scaledFont(17, weight: .bold, relativeTo: .body)
                        .foregroundStyle(.black)
                        .contentTransition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(
                LinearGradient(
                    colors: [Color(red: 1.0, green: 0.88, blue: 0.35), Color(red: 1.0, green: 0.58, blue: 0.18)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .disabled(premium.isPurchasing || premium.products.isEmpty)
    }

    // MARK: - Footer

    private var footerButtons: some View {
        VStack(spacing: 12) {
            if let notice = premium.purchaseNotice {
                Text(verbatim: notice)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            if let error = premium.purchaseError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Button {
                Task { await premium.restorePurchases() }
            } label: {
                Text("Restore Purchases")
                    .scaledFont(14, weight: .medium, relativeTo: .footnote)
                    .foregroundStyle(.white.opacity(dimmed(0.65)))
            }

            if let onClose {
                Button(action: onClose) {
                    Text("Continue for Free")
                        .scaledFont(13, relativeTo: .footnote)
                        .foregroundStyle(.white.opacity(dimmed(0.6)))
                        .underline()
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                        .padding(.vertical, -12)
                }
            }

            Text("Subscriptions auto-renew unless cancelled. Manage in Settings.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(dimmed(0.55)))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            HStack(spacing: 16) {
                if let privacy = URL(string: "https://poly-vintage.com/privacy") {
                    Link("Privacy Policy", destination: privacy)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                        .padding(.vertical, -14)
                }
                Text("·")
                    .accessibilityHidden(true)
                if let terms = URL(string: "https://poly-vintage.com/terms") {
                    Link("Terms of Use", destination: terms)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                        .padding(.vertical, -14)
                }
            }
            .scaledFont(11, relativeTo: .caption2)
            .foregroundStyle(.white.opacity(dimmed(0.55)))
        }
        .padding(.top, 20)
        .padding(.bottom, 16)
    }
}

// MARK: - Welcome to Premium

private struct PremiumWelcomeView: View {
    let onContinue: () -> Void

    @State private var appeared = false
    @State private var burst = false

    private let gold = Color(red: 1.0, green: 0.8, blue: 0.3)
    private let confettiColors: [Color] = [
        Color(red: 1.0, green: 0.8, blue: 0.3),
        Color(red: 0.96, green: 0.72, blue: 0.54),
        Color(red: 0.68, green: 0.27, blue: 0.82),
        Color(red: 0.2, green: 0.85, blue: 0.6),
        Color(red: 1.0, green: 0.45, blue: 0.55),
        .white,
    ]

    var body: some View {
        ZStack {
            Circle()
                .fill(gold.opacity(0.18))
                .frame(width: 360, height: 360)
                .blur(radius: 90)
                .offset(y: -120)

            confetti

            VStack(spacing: 0) {
                Spacer()

                // A golden polaroid "prints" in, echoing the camera's print animation
                VStack(spacing: 0) {
                    ZStack {
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.9, blue: 0.45), Color(red: 1.0, green: 0.6, blue: 0.2)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "crown.fill")
                            .font(.system(size: 54))
                            .foregroundStyle(.white.opacity(0.95))
                            .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
                    }
                    .frame(width: 150, height: 150)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)

                    Text("premium")
                        .font(.custom("Bradley Hand", size: 18))
                        .foregroundStyle(.black.opacity(0.6))
                        .frame(height: 40)
                }
                .background(.white)
                .shadow(color: gold.opacity(0.5), radius: 30, y: 10)
                .rotationEffect(.degrees(appeared ? -4 : 8))
                .offset(y: appeared ? 0 : -60)
                .scaleEffect(appeared ? 1 : 0.6)
                .opacity(appeared ? 1 : 0)
                .padding(.bottom, 40)

                Text("Welcome to Premium")
                    .scaledFont(30, weight: .bold, width: .expanded, relativeTo: .largeTitle)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 12)

                Text("Every film stock, frame and font is now yours. Thank you for supporting Poly.")
                    .scaledFont(16, relativeTo: .subheadline)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .padding(.top, 12)
                    .opacity(appeared ? 1 : 0)

                Spacer()

                Button(action: onContinue) {
                    Text("Start Shooting")
                        .scaledFont(17, weight: .bold, relativeTo: .body)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.88, blue: 0.35), Color(red: 1.0, green: 0.58, blue: 0.18)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 44)
                .opacity(appeared ? 1 : 0)
            }
        }
        .sensoryFeedback(.success, trigger: appeared)
        .onAppear {
            withAnimation(.spring(duration: 0.8, bounce: 0.35)) { appeared = true }
            withAnimation(.easeOut(duration: 1.6)) { burst = true }
        }
    }

    private var confetti: some View {
        ZStack {
            ForEach(0..<28, id: \.self) { i in
                let angle = Double(i) / 28.0 * 2 * .pi
                let distance: CGFloat = 150 + CGFloat((i * 37) % 90)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(confettiColors[i % confettiColors.count])
                    .frame(width: 6, height: 11)
                    .rotationEffect(.degrees(burst ? Double(i * 47) : 0))
                    .offset(
                        x: burst ? cos(angle) * distance : 0,
                        y: burst ? sin(angle) * distance + 80 : 0
                    )
                    .opacity(burst ? 0 : 1)
            }
        }
        .offset(y: -120)
        .allowsHitTesting(false)
    }
}
