import SwiftUI
import AVFoundation

struct OnboardingView: View {
    @Binding var hasSeenOnboarding: Bool
    @Environment(PremiumManager.self) private var premium
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0
    @GestureState(resetTransaction: Transaction(animation: Self.pageAnimation)) private var dragOffset: CGFloat = 0
    @State private var appeared = false
    @State private var isDeveloped = false
    /// The prints behind the first one on the welcome page.
    @State private var welcomeImages: [UIImage] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// VoiceOver moves to each page's title when the page changes.
    @AccessibilityFocusState private var focusedTitle: Int?

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.1).ignoresSafeArea()

            if page < Self.paywallPage {
                pager
                navOverlay
                    .transition(.opacity)
            } else {
                PaywallView(context: .onboarding, onClose: { dismiss() })
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if reduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(duration: 0.8, bounce: 0.25).delay(0.1)) { appeared = true }
            }
            withAnimation(.easeInOut(duration: reduceMotion ? 0 : 2.6).delay(reduceMotion ? 0 : 0.6)) { isDeveloped = true }
        }
        .task {
            guard welcomeImages.isEmpty,
                  let reference = UIImage(named: "filter_reference")?.preparingThumbnail(of: CGSize(width: 480, height: 480))
            else { return }
            welcomeImages = [await FilmStockPreviews.renderPrint(.noir, from: reference),
                             await FilmStockPreviews.renderPrint(.lilja, from: reference)]
        }
        .onChange(of: page) { _, newPage in
            if newPage == Self.paywallPage { Analytics.track(.onboardingCompleted) }
            if newPage < Self.paywallPage {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { focusedTitle = newPage }
            }
        }
    }

    // MARK: - Pages

    /// Neither a page-style `TabView` nor a paging `ScrollView`: beside iPhone Duo's rail both show the
    /// edge of the next page, and they lose their place when it unfolds.
    private var pager: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            HStack(spacing: 0) {
                ForEach(0..<Self.paywallPage, id: \.self) { index in
                    pageContent(index)
                        .frame(width: width, height: proxy.size.height)
                        .accessibilityHidden(index != page)
                }
            }
            .offset(x: dragOffset - CGFloat(page) * width)
            .frame(width: width, alignment: .leading)
            .clipped()
            .contentShape(Rectangle())
            .gesture(swipe(width: width))
        }
    }

    private func swipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 15)
            .updating($dragOffset) { value, offset, _ in
                let isPastTheEnds = (page == 0 && value.translation.width > 0)
                    || (page == Self.paywallPage - 1 && value.translation.width < 0)
                offset = value.translation.width * (isPastTheEnds ? 0.25 : 1)
            }
            .onEnded { value in
                let distance = value.predictedEndTranslation.width
                guard abs(distance) > width * 0.4 else { return }
                let target = min(max(page + (distance < 0 ? 1 : -1), 0), Self.paywallPage - 1)
                withAnimation(Self.pageAnimation) { page = target }
            }
    }

    private static let pageAnimation = Animation.spring(duration: 0.4, bounce: 0.1)

    @ViewBuilder
    private func pageContent(_ index: Int) -> some View {
        switch index {
        case 0:
            welcomePage
        case 1:
            featurePage(
                index: 1,
                badge: String(format: NSLocalizedString("%d FILM STOCKS", comment: ""), allFilters.count),
                title: "See the film before you shoot",
                description: "From warm golden tones to infrared and VHS horror. Pick a stock, press the shutter and watch your print develop."
            ) { height in
                FilmTryOut(height: height, isPlaying: page == 1)
            }
        default:
            featurePage(
                index: 2,
                title: "Camera\nAccess",
                description: "Poly needs your camera to shoot photos, videos and time lapses that develop like instant film."
            ) { height in
                cameraVisual(height: height)
            }
        }
    }

    // MARK: - Navigation Overlay

    private var navOverlay: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button {
                    withAnimation(reduceMotion ? nil : Self.pageAnimation) { page = Self.paywallPage }
                } label: {
                    Text("Skip")
                        .scaledFont(15, weight: .medium, relativeTo: .subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.top, 8)
                .padding(.trailing, 24)
            }

            Spacer()

            VStack(spacing: 20) {
                pageIndicator

                Button {
                    handleContinue()
                } label: {
                    HStack(spacing: 6) {
                        // Wrapped explicitly: a ternary of literals would pick Text(String) and skip localization.
                        Text(LocalizedStringKey(page == 0 ? "Get Started" : "Continue"))
                            .scaledFont(17, weight: .semibold, relativeTo: .body)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 44)
        }
    }

    private var pageIndicator: some View {
        HStack(spacing: 6) {
            ForEach(0..<Self.paywallPage, id: \.self) { i in
                Capsule()
                    .fill(i == page ? Color.white : Color.white.opacity(0.3))
                    .frame(width: i == page ? 22 : 6, height: 6)
                    .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.25), value: page)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: String(format: NSLocalizedString("Page %d of %d", comment: ""),
                                                  page + 1, Self.paywallPage)))
    }

    // MARK: - Welcome

    private var welcomePage: some View {
        OnboardingPage { height in
            ZStack {
                welcomePrint(welcomeImages.first, height: height * 0.84, side: -1)
                welcomePrint(welcomeImages.last, height: height * 0.84, side: 1)
                SamplePrint(image: UIImage(named: "filter_reference"), caption: "Poly",
                            width: SamplePrint.width(forHeight: height), development: isDeveloped ? 1 : 0)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    .rotationEffect(.degrees(appeared ? -2 : 0))
                    .offset(y: appeared ? 0 : -60)
                    .opacity(appeared ? 1 : 0)
            }
            .accessibilityHidden(true)
        } text: {
            Text(verbatim: "Poly")
                .font(.system(size: 60, weight: .bold).width(.expanded))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($focusedTitle, equals: 0)

            Text("Authentic instant photos,\ndirect from your camera.")
                .scaledFont(18, weight: .regular, relativeTo: .body)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineSpacing(5)
        }
    }

    /// The prints behind the first one, which spread out as it develops.
    private func welcomePrint(_ image: UIImage?, height: CGFloat, side: Double) -> some View {
        SamplePrint(image: image, caption: "", width: SamplePrint.width(forHeight: height))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            .rotationEffect(.degrees(isDeveloped ? side * 11 : 0))
            .offset(x: isDeveloped ? side * height * 0.36 : 0, y: height * 0.04)
            .opacity(isDeveloped ? 1 : 0)
    }

    private static let badgeColor = Color(red: 1.0, green: 0.78, blue: 0.2)

    private func featurePage(index: Int, badge: String? = nil, title: LocalizedStringKey,
                      description: LocalizedStringKey, @ViewBuilder visual: @escaping (CGFloat) -> some View) -> some View {
        OnboardingPage(visual: visual) {
            if let badge {
                Text(verbatim: badge)
                    .font(.system(size: 11, weight: .bold).width(.expanded))
                    .foregroundStyle(Self.badgeColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(Self.badgeColor.opacity(0.15), in: Capsule())
            }

            Text(title)
                .scaledFont(32, weight: .bold, relativeTo: .largeTitle)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($focusedTitle, equals: index)

            Text(description)
                .scaledFont(16, relativeTo: .subheadline)
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The viewfinder, waiting for the camera.
    private func cameraVisual(height: CGFloat) -> some View {
        Color.clear
            .overlay {
                Image("filter_reference")
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 18)
                    .opacity(0.55)
            }
            .overlay {
                Image(systemName: "camera.fill")
                    .font(.system(size: height * 0.17))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.3), radius: 8)
            }
            .frame(width: height * 3 / 4, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.2)) }
            .accessibilityHidden(true)
    }

    // MARK: - Paywall page

    // Onboarding is kept short (welcome, film, camera) so people reach the camera quickly;
    // microphone and location are requested later, when they are first needed.
    private static let paywallPage = 3

    // MARK: - Permission handling

    private func handleContinue() {
        // Nothing to ask someone who opened this again from Settings.
        if page == 1, AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined {
            withAnimation(Self.pageAnimation) { page = Self.paywallPage }
        } else if page == 2 {
            Task {
                await AVCaptureDevice.requestAccess(for: .video)
                await MainActor.run { withAnimation(Self.pageAnimation) { page = Self.paywallPage } }
            }
        } else {
            withAnimation(Self.pageAnimation) { page = min(page + 1, Self.paywallPage) }
        }
    }
}

#Preview {
    OnboardingView(hasSeenOnboarding: .constant(false))
        .environment(PremiumManager.shared)
}

/// A picture and its text: one above the other, or side by side when the screen is wider than tall.
private struct OnboardingPage<Visual: View, Label: View>: View {
    /// Receives the height it should take.
    @ViewBuilder let visual: (CGFloat) -> Visual
    @ViewBuilder let text: Label

    /// Room for the Skip button above and the Continue button below.
    private static var topInset: CGFloat { 52 }
    private static var bottomInset: CGFloat { 142 }

    var body: some View {
        GeometryReader { proxy in
            let isWide = proxy.size.width > proxy.size.height
            let available = max(0, proxy.size.height - Self.bottomInset - Self.topInset)
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 36))
            layout {
                // The text below needs about 270 points.
                visual(min(isWide ? min(available * 0.9, proxy.size.width * 0.35)
                                  : max(150, min(available * 0.5, available - 270)), 340))
                    .frame(maxWidth: isWide ? .infinity : nil)
                VStack(spacing: 14) { text }
                    .frame(maxWidth: 420)
                    .frame(maxWidth: isWide ? .infinity : nil)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, Self.topInset)
            .padding(.bottom, Self.bottomInset)
        }
    }
}

/// A small viewfinder that loads one film after another until someone taps a film themselves.
private struct FilmTryOut: View {
    let height: CGFloat
    let isPlaying: Bool

    @State private var current = 0
    @State private var isPickedByHand = false
    @State private var images: [String: UIImage] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let films = allFilters
    private var film: FilmFilter { Self.films[current] }

    var body: some View {
        VStack(spacing: 14) {
            viewfinder
            strip
        }
        .accessibilityHidden(true)
        .task {
            guard images.isEmpty,
                  let reference = UIImage(named: "filter_reference")?.preparingThumbnail(of: CGSize(width: 560, height: 560))
            else { return }
            for film in Self.films {
                images[film.name] = await FilmStockPreviews.renderPrint(film.effect, from: reference)
            }
        }
        .task(id: isPlaying && !isPickedByHand) {
            guard isPlaying, !isPickedByHand, !reduceMotion else { return }
            while true {
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled else { return }
                let next = (current + 1) % Self.films.count
                // Waits for a film that isn't rendered yet.
                if images[Self.films[next].name] != nil { current = next }
            }
        }
    }

    private var viewfinder: some View {
        let height = max(0, height - 62)
        return ZStack {
            Color.white.opacity(0.08)
            Image(uiImage: images[film.name] ?? UIImage(named: "filter_reference") ?? UIImage())
                .resizable()
                .scaledToFill()
                .frame(width: height * 0.9, height: height)
                .id(film.name)
                .transition(.opacity)
        }
        .frame(width: height * 0.9, height: height)
        .overlay(alignment: .bottom) {
            HStack(spacing: 7) {
                Circle().fill(film.color).frame(width: 8, height: 8)
                Text(verbatim: film.name)
                    .font(.system(size: 13, weight: .bold).width(.expanded))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(.bottom, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.easeInOut(duration: 0.45), value: current)
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(Self.films.enumerated()), id: \.element.name) { index, film in
                        thumbnail(film, isSelected: index == current)
                            .id(index)
                            .onTapGesture {
                                isPickedByHand = true
                                current = index
                            }
                    }
                }
                .padding(.horizontal, 28)
            }
            .onChange(of: current) { _, index in
                withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(index, anchor: .center) }
            }
        }
        .frame(maxWidth: 420)
        .frame(height: 48)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                                   .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .sensoryFeedback(.selection, trigger: current) { _, _ in isPickedByHand }
    }

    private func thumbnail(_ film: FilmFilter, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return film.color.opacity(0.3)
            .overlay {
                if let image = images[film.name] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white, lineWidth: isSelected ? 2 : 0) }
            .contentShape(shape)
    }
}
