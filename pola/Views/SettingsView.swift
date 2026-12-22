import CloudKit
import StoreKit
import SwiftUI

struct SettingsView: View {
    @Environment(PremiumManager.self) private var premium
    @Environment(LanguageManager.self) private var languageManager
    @Environment(\.openURL) private var openURL
    @State private var paywallContext: PaywallContext? = nil
    @State private var showManageSubscription = false
    @State private var showCancelSubscriptionAlert = false
    @State private var showOnboarding = false
    @State private var pendingLanguage: String? = nil
    @State private var showLanguageAlert = false
    @State private var appIcon = AppIconOption.current

    @State private var showWhatsNew = false
    @State private var iCloudStatus: CKAccountStatus? = nil

    @AppStorage("defaultFilter") private var defaultFilter = DefaultFilmView.noFilm
    @AppStorage("captionPromptEnabled") private var captionPromptEnabled: Bool = true
    @AppStorage("polaroidFont") private var polaroidFontRaw: String = PolaroidFont.handwriting.rawValue
    @AppStorage("libraryColumnCount") private var libraryColumnCount: Int = 3
    @AppStorage("videoAudioEnabled") private var videoAudioEnabled: Bool = true
    @AppStorage("frontCameraMirrored") private var frontCameraMirrored: Bool = true
    @AppStorage("printAnimationEnabled") private var printAnimationEnabled: Bool = true
    @AppStorage("timelapseInterval") private var timelapseInterval: Double = 5
    @AppStorage("timelapseDuration") private var timelapseDuration: Double = 60
    @AppStorage("dateStampEnabled") private var dateStampEnabled = false

    var body: some View {
        NavigationStack {
            List {
                premiumSection
                cameraSection
                printsSection
                librarySection
                appSection
                helpSection
            }
            .task { iCloudStatus = try? await CKContainer.default().accountStatus() }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Settings")
                        .font(.largeTitle.width(.expanded).weight(.bold))
                }
            }
        }
        .sheet(item: $paywallContext) { context in
            PaywallView(context: context, onClose: { paywallContext = nil })
                .environment(PremiumManager.shared)
        }
        .alert("Lifetime unlocked", isPresented: $showCancelSubscriptionAlert) {
            Button("Manage Subscription") { showManageSubscription = true }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Your subscription still renews. Cancel it so you aren't charged again.")
        }
        .manageSubscriptionsSheet(isPresented: $showManageSubscription)
        .onChange(of: showManageSubscription) { _, isShowing in
            if !isShowing {
                Task { await premium.refreshPurchaseStatus() }
            }
        }
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewView { showWhatsNew = false }
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView(hasSeenOnboarding: .constant(true))
                .environment(PremiumManager.shared)
        }
        .alert(Text("Apply Language?"), isPresented: $showLanguageAlert, presenting: pendingLanguage) { lang in
            Button(role: .cancel) {} label: { Text("Cancel") }
            Button {
                languageManager.setLanguage(lang)
            } label: {
                Text("Apply")
            }
        } message: { _ in
            Text("Close and reopen the app to fully apply the language changes.")
        }
    }
}

// MARK: - Sections

extension SettingsView {
    private var premiumSection: some View {
        Section {
            if premium.isPremium {
                HStack(spacing: 14) {
                    crown
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Premium Active")
                            .font(.headline)
                        Text(verbatim: planDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.title3)
                }
                .accessibilityElement(children: .combine)

                if premium.isSubscriber {
                    Button { showManageSubscription = true } label: {
                        SettingsLabel("Manage Subscription", systemImage: "creditcard.fill", color: .blue)
                    }
                    if let lifetime = premium.lifetimeProduct {
                        Button {
                            // Buying Lifetime doesn't stop the subscription; without this, people get charged twice.
                            let hadRenewingSubscription = premium.willAutoRenew
                            Task {
                                if await premium.purchase(lifetime), hadRenewingSubscription {
                                    showCancelSubscriptionAlert = true
                                }
                            }
                        } label: {
                            HStack {
                                SettingsLabel("Upgrade to Lifetime", systemImage: "infinity", color: .indigo)
                                Spacer()
                                if premium.isPurchasing {
                                    ProgressView()
                                } else {
                                    Text(lifetime.displayPrice)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(premium.isPurchasing)
                    }
                }
            } else {
                Button { presentPaywall(.general) } label: {
                    HStack(spacing: 14) {
                        crown
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Unlock Poly Premium")
                                .font(.headline)
                                .foregroundStyle(Color(.label))
                            Text("Film stocks, formats, widget & more")
                                .font(.caption)
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .foregroundStyle(Color(.tertiaryLabel))
                            .font(.footnote.weight(.semibold))
                    }
                }
            }
        } footer: {
            if premium.isSubscriber && premium.lifetimeProduct != nil {
                Text("After upgrading to Lifetime, cancel your subscription in Manage Subscription so you aren't charged again.")
            }
        }
    }

    private var cameraSection: some View {
        Section("Camera") {
            NavigationLink {
                DefaultFilmView(onLocked: { presentPaywall(.filter($0)) })
            } label: {
                LabeledContent {
                    Text(verbatim: DefaultFilmView.displayName(DefaultFilmView.activeFilm(defaultFilter, premium: premium)))
                } label: {
                    SettingsLabel("Default film", detail: "Loaded when you open the app",
                                  systemImage: "film.fill", color: .orange)
                }
            }
            Toggle(isOn: $frontCameraMirrored) {
                SettingsLabel("Mirror front camera", detail: "Selfies look the way you see yourself in a mirror",
                              systemImage: "person.crop.square.fill", color: .blue)
            }
            Toggle(isOn: $videoAudioEnabled) {
                SettingsLabel("Record audio", detail: "Sound in videos",
                              systemImage: videoAudioEnabled ? "mic.fill" : "mic.slash.fill", color: .red)
            }
            NavigationLink {
                TimeLapseSettingsForm()
            } label: {
                LabeledContent {
                    Text(verbatim: TimeLapseSettingsForm.durationText(timelapseInterval) + " · "
                         + TimeLapseSettingsForm.durationText(timelapseDuration))
                } label: {
                    SettingsLabel("Time Lapse", systemImage: "timer", color: .gray)
                }
            }
        }
    }

    private var printsSection: some View {
        Section("Prints") {
            Toggle(isOn: $printAnimationEnabled) {
                SettingsLabel("Print animation", detail: "Watch each photo slide out of the camera",
                              systemImage: "sparkles", color: .purple)
            }
            Toggle(isOn: $captionPromptEnabled) {
                SettingsLabel("Ask for a caption", detail: "Right after each photo",
                              systemImage: "text.bubble.fill", color: .green)
            }
            if premium.isPremium {
                NavigationLink {
                    CaptionSettingsView()
                } label: {
                    LabeledContent {
                        Text(verbatim: (PolaroidFont(rawValue: polaroidFontRaw) ?? .handwriting).displayName)
                    } label: {
                        SettingsLabel("Caption Style", systemImage: "textformat", color: .indigo)
                    }
                }
                Toggle(isOn: $dateStampEnabled) {
                    SettingsLabel("Date stamp", detail: "Printed in the corner of the photo",
                                  systemImage: "calendar", color: .orange)
                }
                Toggle(isOn: Binding(
                    get: { premium.showLogoOnExports },
                    set: { premium.showLogoOnExports = $0 }
                )) {
                    SettingsLabel("Poly logo", detail: "On prints you save or share",
                                  systemImage: "seal.fill", color: .teal)
                }
            } else {
                lockedRow("Caption Style", systemImage: "textformat", color: .indigo, feature: .captionStyle)
                lockedRow("Date stamp", detail: "Printed in the corner of the photo",
                          systemImage: "calendar", color: .orange, feature: .dateStamp)
                lockedRow("Remove the Poly logo", detail: "On prints you save or share",
                          systemImage: "seal.fill", color: .teal, feature: .cleanExports)
            }
        }
    }

    private var librarySection: some View {
        Section {
            menuRow("Grid Columns", selection: $libraryColumnCount) {
                Text("1 Column").tag(1)
                Text("2 Columns").tag(2)
                Text("3 Columns").tag(3)
            } label: {
                SettingsLabel("Grid Columns", detail: "You can also pinch in the library",
                              systemImage: "square.grid.3x2.fill", color: .blue)
            }
            if premium.isPremium {
                SettingsLabel("Memories widget",
                              detail: "Touch and hold your Home Screen, tap Edit, then Add Widget and search for Poly.",
                              systemImage: "apps.iphone", color: .pink)
            } else {
                lockedRow("Memories widget", detail: "Your prints on the Home Screen",
                          systemImage: "apps.iphone", color: .pink, feature: .widget)
            }
            LabeledContent {
                if let iCloudStatus {
                    Text(iCloudStatus == .available ? "On" : "Off")
                }
            } label: {
                SettingsLabel("iCloud", systemImage: "icloud.fill", color: .cyan)
            }
        } header: {
            Text("Library")
        } footer: {
            if iCloudStatus == nil || iCloudStatus == .available {
                Text("Your prints sync automatically via iCloud. You can manage iCloud access in Settings > Apple Account > iCloud.")
            } else {
                Text("Your prints are only on this device. Sign in to iCloud in the Settings app to sync them.")
            }
        }
    }

    private var appSection: some View {
        Section("App") {
            NavigationLink {
                AppIconPicker(selected: $appIcon, onLocked: { presentPaywall(.feature(.appIcons)) })
            } label: {
                LabeledContent {
                    Text(verbatim: appIcon.displayName)
                } label: {
                    Label {
                        Text("App Icon")
                    } icon: {
                        Image(appIcon.previewImageName)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 30, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
            }
            Picker(selection: Binding(
                get: { languageManager.selectedCode },
                set: {
                    pendingLanguage = $0
                    showLanguageAlert = true
                }
            )) {
                ForEach(languageManager.supportedLanguages, id: \.code) { lang in
                    Text(lang.localName).tag(lang.code)
                }
            } label: {
                SettingsLabel("Language", systemImage: "globe", color: .blue)
            }
        }
    }

    private var helpSection: some View {
        Section {
            if let writeReviewURL = ReviewPrompter.writeReviewURL {
                Button {
                    ReviewPrompter.openedReviewPage()
                    openURL(writeReviewURL)
                } label: {
                    SettingsLabel("Write a Review", systemImage: "star.fill", color: .yellow)
                }
            }
            linkRow("Send Feedback", systemImage: "envelope.fill", color: .green, address: "mailto:hello@giusscos.com")
            Button { showWhatsNew = true } label: {
                SettingsLabel("What's New", systemImage: "gift.fill", color: .orange)
            }
            Button { showOnboarding = true } label: {
                SettingsLabel("Show Onboarding", systemImage: "hand.wave.fill", color: .purple)
            }
            linkRow("Privacy Policy", systemImage: "hand.raised.fill", color: .blue,
                    address: "https://poly-vintage.com/privacy")
            linkRow("Terms of Use", systemImage: "doc.text.fill", color: .gray,
                    address: "https://poly-vintage.com/terms")
        } header: {
            Text("Help & About")
        } footer: {
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
                Text(verbatim: String(format: NSLocalizedString("Poly %@", comment: "Version label in What's New"), version))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
        }
    }

    private var crown: some View {
        Image(systemName: "crown.fill")
            .foregroundStyle(Color(red: 1.0, green: 0.8, blue: 0.3))
            .frame(width: 40, height: 40)
            .background(Color(red: 1.0, green: 0.8, blue: 0.3).opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityHidden(true)
    }

    /// A picker whose value stays at the end of the row: on its own, it drops to a second line
    /// when a language's label is too long, instead of wrapping the label.
    private func menuRow<Value: Hashable, Options: View, RowLabel: View>(
        _ title: LocalizedStringKey, selection: Binding<Value>,
        @ViewBuilder options: () -> Options, @ViewBuilder label: () -> RowLabel
    ) -> some View {
        HStack {
            label()
                .accessibilityHidden(true)
            Spacer(minLength: 8)
            Picker(title, selection: selection, content: options)
                .labelsHidden()
                .fixedSize()
                .tint(Color(.secondaryLabel))
        }
    }

    private func linkRow(_ title: LocalizedStringKey, systemImage: String, color: Color, address: String) -> some View {
        Button {
            if let url = URL(string: address) { openURL(url) }
        } label: {
            SettingsLabel(title, systemImage: systemImage, color: color)
        }
    }

    private var planDescription: String {
        guard let plan = premium.activePlanName else {
            return NSLocalizedString("All features unlocked", comment: "")
        }
        if premium.activeProductID == PremiumManager.lifetimeID {
            return NSLocalizedString("Lifetime — yours forever", comment: "")
        }
        guard let date = premium.expirationDate else { return plan }
        let dateText = date.formatted(date: .abbreviated, time: .omitted)
        if premium.isInFreeTrial {
            if premium.willAutoRenew, let price = premium.activeProduct?.pricePerPeriodText {
                return String(format: NSLocalizedString("Free trial · ends %@, then %@", comment: ""), dateText, price)
            }
            return String(format: NSLocalizedString("Free trial · ends %@", comment: ""), dateText)
        }
        let format = premium.willAutoRenew
            ? NSLocalizedString("%@ · renews %@", comment: "")
            : NSLocalizedString("%@ · ends %@", comment: "")
        return String(format: format, plan, dateText)
    }

    private func presentPaywall(_ context: PaywallContext) {
        paywallContext = context
    }

    private func lockedRow(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil,
                           systemImage: String, color: Color, feature: PremiumFeature) -> some View {
        Button { presentPaywall(.feature(feature)) } label: {
            HStack {
                SettingsLabel(title, detail: detail, systemImage: systemImage, color: color)
                Spacer()
                Image(systemName: "lock.fill")
                    .foregroundStyle(Color(red: 0.85, green: 0.62, blue: 0.1))
                    .font(.footnote)
                    .accessibilityLabel(Text("Locked"))
            }
        }
    }
}

/// A row's title with a colored icon and, where the title alone could leave doubts, one line on what it does.
private struct SettingsLabel: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?
    let systemImage: String
    let color: Color

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil, systemImage: String, color: Color) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(Color(.label))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color(.secondaryLabel))
                }
            }
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}

#Preview {
    SettingsView()
        .environment(PremiumManager.shared)
        .environment(LanguageManager.shared)
}
