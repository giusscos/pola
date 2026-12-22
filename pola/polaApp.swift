//
//  polaApp.swift
//  pola
//
//  Created by Giuseppe Cosenza on 08/06/2026.
//

import SwiftData
import SwiftUI

@main
struct polaApp: App {
    @State private var languageManager: LanguageManager
    @State private var store = PhotoStore()
    @State private var library: PrintLibrary
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    @AppStorage(WhatsNew.seenKey) private var lastSeenWhatsNew = ""
    // Decided once at launch, so finishing onboarding never pops the sheet right after it.
    @State private var showWhatsNew: Bool
    @State private var showReviews = false

    let container: ModelContainer

    init() {
        let lm = LanguageManager.shared
        _languageManager = State(wrappedValue: lm)
        let defaults = UserDefaults.standard
        _showWhatsNew = State(wrappedValue: defaults.bool(forKey: "hasSeenOnboarding")
            && defaults.string(forKey: WhatsNew.seenKey) != WhatsNew.version)

        do {
            let config = ModelConfiguration(
                schema: Schema([PolaroidEntry.self]),
                cloudKitDatabase: .automatic
            )
            container = try ModelContainer(for: PolaroidEntry.self, configurations: config)
        } catch {
            // Fall back to local-only storage if CloudKit is unavailable
            container = try! ModelContainer(for: PolaroidEntry.self)
        }
        _library = State(wrappedValue: PrintLibrary(context: container.mainContext))
        #if DEBUG
        FilmStockSnapshots.runIfRequested()
        #endif
        #if targetEnvironment(simulator)
        SimulatorFeed.seedLibraryIfRequested(in: container.mainContext)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(PremiumManager.shared)
                .environment(languageManager)
                .environment(store)
                .environment(library)
                .id(languageManager.languageRefreshID)
                .fullScreenCover(isPresented: Binding(
                    get: { !hasSeenOnboarding },
                    set: { if !$0 { hasSeenOnboarding = true } }
                )) {
                    OnboardingView(hasSeenOnboarding: $hasSeenOnboarding)
                        .environment(PremiumManager.shared)
                        .environment(languageManager)
                }
                // Only for people updating: a fresh install goes through onboarding instead.
                .sheet(isPresented: $showWhatsNew, onDismiss: {
                    lastSeenWhatsNew = WhatsNew.version
                    showReviews = ReviewPrompter.shouldAskForReview
                }) {
                    WhatsNewView { showWhatsNew = false }
                }
                .sheet(isPresented: $showReviews) {
                    ReviewsView { showReviews = false }
                        .environment(languageManager)
                }
                .onChange(of: hasSeenOnboarding) { _, seen in
                    if seen { lastSeenWhatsNew = WhatsNew.version }
                }
        }
        .modelContainer(container)
    }
}
