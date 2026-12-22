import AVFoundation
import AVKit
import CoreLocation
import StoreKit
import SwiftData
import SwiftUI

enum CameraMode: String, CaseIterable {
    case video = "VIDEO"
    case photo = "PHOTO"
    case timeLapse = "TIME LAPSE"
    case doubleExposure = "DOUBLE EXPOSURE"
}

/// The options opened above the shutter in the compact layout.
enum ActiveStrip: Equatable {
    case films
    case lenses
    case frames
    case none
}

struct ContentView: View {
    @State private var cameraManager = CameraManager()
    @AppStorage("captionPromptEnabled") private var captionPromptEnabled: Bool = true
    @AppStorage("hasSeenOnboarding") private var hasSeenOnboarding = false
    @Environment(PhotoStore.self) private var store
    @Environment(\.modelContext) private var modelContext
    @Environment(PrintLibrary.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var controlPanes: ControlPanes? = nil
    @State private var filmStockPreviews: [String: UIImage] = [:]
    /// Keyed by lens name, with "" for no lens; each shows the selected film through that lens.
    @State private var lensPreviews: [String: UIImage] = [:]
    /// Only the newest prints: the library button shows two, one more covers the print in progress.
    @Query(Self.recentEntriesDescriptor) private var recentEntries: [PolaroidEntry]
    /// The new print waiting for a caption.
    @State private var pendingEntry: PolaroidEntry? = nil
    @State private var pendingCaption: String = ""
    @State private var showCaptionInput = false
    @State private var viewfinderSteadyHeight: CGFloat?
    @State private var viewfinderFrameHeight: CGFloat = 0
    @State private var stripHeight: CGFloat = 0
    @State private var showLibrary = false
    @State private var libraryDetailOpen = false
    @State private var librarySelectMode = false
    @State private var showSettings = false
    @State private var selectedFilterName: String? = nil
    @State private var selectedLens: Lens? = nil
    @State private var selectedPackName: String? = nil
    @State private var activeStrip: ActiveStrip = .none
    @State private var cameraMode: CameraMode = .photo
    @State private var cameraBlurRadius: CGFloat = 0
    @State private var cameraTurn: Double = 0
    /// Hides the viewfinder while the cameras switch.
    @State private var cameraCover: CameraCover?
    @State private var isFlippingCamera = false
    @State private var hasCameraFrame = false
    /// Stays true after the first time, so coming back from the library doesn't develop it again.
    @State private var isViewfinderDeveloped = false
    @AppStorage("timelapseInterval") private var timelapsInterval: Double = 5
    @AppStorage("timelapseDuration") private var timelapseDuration: Double = 60
    @AppStorage("timelapseSaveAsVideo") private var timelapseSaveAsVideo: Bool = false
    @State private var showTimeLapseSettings = false
    @State private var shootingTimerDelay: Int = 0
    @State private var isCountingDown = false
    @State private var countdownValue = 0
    @State private var countdownTask: Task<Void, Never>? = nil
    @State private var shutterScaleTrigger = false
    /// See `DoubleExposure.balanceRange`; 0 is the default look.
    @State private var doubleExposureBalance: Double = 0
    @Namespace private var sheetZoom
    @Environment(PremiumManager.self) private var premium
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("totalPhotosCount") private var totalPhotosCount: Int = 0
    @AppStorage("defaultFilter") private var defaultFilter: String = "None"
    @AppStorage("hasAnsweredLocationPrompt") private var hasAnsweredLocationPrompt = false
    @AppStorage("hasSeenMilestonePaywall") private var hasSeenMilestonePaywall = false
    @AppStorage(FilmDrops.seenKey) private var seenDropID = 0
    @AppStorage("selectedFrameFormat") private var selectedFrameFormatRaw = FrameFormat.classic.rawValue
    // Drives the paywall sheet via `.sheet(item:)` so the sheet always sees the context it was opened with.
    @State private var paywallContext: PaywallContext? = nil
    @State private var showLocationPrompt = false
    // Set by a widget tap; the library opens this polaroid once it's on screen.
    @State private var libraryDeepLinkID: UUID? = nil
    @State private var didApplyDefaultFilter = false
    /// Set as the film row opens, so NEW badges stay for that visit even though it marks the drop as seen.
    @State private var showsNewFilmBadges = false
    @State private var printingEntry: PolaroidEntry? = nil
    @State private var printingEntries: [PolaroidEntry] = []
    @State private var timelapsePendingEntries: [PolaroidEntry] = []
    @State private var isInTimelapse = false
    /// What a "save as video" time lapse is being developed with, for its print.
    @State private var timelapseLook: CaptureLook? = nil
    /// Tail of the chain that develops captures one at a time, so prints arrive in shooting order.
    @State private var developmentQueue: Task<Void, Never>? = nil
    @State private var pendingDevelopments = 0
    @State private var pinchStartZoom: CGFloat = 1
    @State private var shutterBlink = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// VoiceOver returns to the shutter once a print has been put away.
    @AccessibilityFocusState private var isShutterFocused: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    /// Banner text over the viewfinder; grows with Dynamic Type.
    @ScaledMetric(relativeTo: .footnote) private var bannerFontSize: CGFloat = 13
    @AppStorage("printAnimationEnabled") private var printAnimationEnabled: Bool = true
    @AppStorage("frontCameraMirrored") private var frontCameraMirrored: Bool = true

    private static var recentEntriesDescriptor: FetchDescriptor<PolaroidEntry> {
        var descriptor = FetchDescriptor<PolaroidEntry>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
        descriptor.fetchLimit = 3
        return descriptor
    }

    private var activeFilter: FilmFilter? {
        filmFilter(named: selectedFilterName)
    }

    // Falls back to Classic if a subscription lapses while a premium format is selected.
    private var activeFrameFormat: FrameFormat {
        let format = FrameFormat(rawValue: selectedFrameFormatRaw) ?? .classic
        return format.isFree || premium.isPremium ? format : .classic
    }

    private var isPreviewingLockedFilter: Bool {
        lockedPreview != nil
    }

    /// The locked film stock or lens currently shown in the viewfinder, if any.
    private var lockedPreview: (name: String, color: Color)? {
        if let filter = activeFilter, filter.isLocked(for: premium) {
            return (filter.name, filter.color)
        }
        if let lens = selectedLens, lens.isLocked(for: premium) {
            return (lens.name, lens.color)
        }
        return nil
    }

    private var lockedPreviewPaywallContext: PaywallContext? {
        if let filter = activeFilter, filter.isLocked(for: premium) {
            return .filter(filter.name)
        }
        if let lens = selectedLens, lens.isLocked(for: premium) {
            return .feature(.lenses)
        }
        return nil
    }

    /// The film, lens and frame a capture is developed with, taken at the moment the shutter
    /// fires so changing the stock while it develops doesn't change the print.
    private struct CaptureLook {
        let film: FilmFilterEffect?
        let lens: Lens?
        let filterName: String?
        let packName: String?
        let frameFormat: FrameFormat
        let coordinate: CLLocationCoordinate2D?
    }

    private var currentLook: CaptureLook {
        CaptureLook(film: activeFilter?.effect, lens: selectedLens, filterName: selectedFilterName,
                    packName: selectedPackName, frameFormat: activeFrameFormat,
                    coordinate: cameraManager.lastCoordinate)
    }

    /// What the viewfinder develops live. Not in Video mode: recordings keep the camera's own colours,
    /// so showing them developed would promise a look the video doesn't have.
    private var viewfinderLook: ViewfinderLook? {
        guard cameraMode != .video, activeFilter?.effect != nil || selectedLens != nil else { return nil }
        return ViewfinderLook(film: activeFilter?.effect, lens: selectedLens,
                              isDoubleExposure: cameraMode == .doubleExposure, balance: doubleExposureBalance,
                              isStill: reduceMotion)
    }

    /// Tint, vignette and grain that stand in for the film while the viewfinder isn't developed live.
    private var showsFilmHints: Bool {
        !cameraManager.viewfinder.isShowingFilm
    }

    private func makeEntry(imageData: Data, look: CaptureLook, isTimelapse: Bool = false,
                           isDoubleExposure: Bool = false) -> PolaroidEntry {
        let entry = PolaroidEntry(
            imageData: imageData,
            isTimelapse: isTimelapse,
            filterName: look.filterName,
            lensName: look.lens?.name,
            packName: look.packName,
            frameFormat: look.frameFormat,
            coordinate: look.coordinate
        )
        entry.isDoubleExposure = isDoubleExposure
        return entry
    }

    /// Runs `work` after every capture queued before it has been developed and inserted.
    private func enqueueDevelopment(_ work: @escaping @MainActor () async -> Void) {
        let previous = developmentQueue
        pendingDevelopments += 1
        developmentQueue = Task {
            await previous?.value
            await work()
            pendingDevelopments -= 1
        }
    }

    /// A photo or double exposure is still being developed; another press would only queue up.
    private var isDevelopingStill: Bool {
        (pendingDevelopments > 0 || cameraManager.isBlendingDoubleExposure)
            && (cameraMode == .photo || cameraMode == .doubleExposure)
    }

    private var captureAnalytics: [String: String] {
        ["filter": selectedFilterName ?? "none", "lens": selectedLens?.name ?? "none"]
    }

    private func presentPaywall(_ context: PaywallContext) {
        paywallContext = context
    }

    private var isDoubleExposureLocked: Bool {
        cameraMode == .doubleExposure && !premium.isPremium
    }

    /// Camera position and zoom stay fixed between the two halves of a double exposure.
    private var isHoldingFirstExposure: Bool {
        cameraManager.doubleExposureFirstShot != nil
    }

    @ViewBuilder
    private var modeToolbarButton: some View {
        if cameraMode == .video {
            let icon = cameraManager.isAudioEnabled ? "mic.fill" : "mic.slash.fill"
            let tint: Color = cameraManager.isAudioEnabled ? .primary : .red
            Button { cameraManager.toggleAudio() } label: {
                Image(systemName: icon).foregroundStyle(tint)
            }
            .accessibilityLabel(Text("Record audio"))
            .accessibilityValue(Text(LocalizedStringKey(cameraManager.isAudioEnabled ? "On" : "Off")))
        } else if cameraMode == .timeLapse {
            Button { showTimeLapseSettings = true } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .accessibilityLabel(Text("Time Lapse"))
            .matchedTransitionSource(id: "timelapse", in: sheetZoom)
        }
    }

    /// Torch for video, flash (off / auto / on) for everything else.
    @ViewBuilder
    private var lightButton: some View {
        if cameraMode == .video {
            Button { cameraManager.toggleTorch() } label: {
                Image(systemName: cameraManager.isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                    .foregroundStyle(cameraManager.isTorchOn ? .yellow : .primary)
            }
            .accessibilityLabel(Text("Flashlight"))
            .accessibilityValue(Text(LocalizedStringKey(cameraManager.isTorchOn ? "On" : "Off")))
        } else {
            let mode = cameraManager.photoFlashMode
            Button { cameraManager.cycleFlashMode() } label: {
                Image(systemName: mode == .on ? "bolt.fill" : mode == .auto ? "bolt.badge.automatic.fill" : "bolt.slash.fill")
                    .foregroundStyle(mode == .off ? .primary : Color.yellow)
            }
            .disabled(!cameraManager.isFlashAvailable)
            .accessibilityLabel(Text("Flash"))
            .accessibilityValue(Text(LocalizedStringKey(mode == .on ? "On" : mode == .auto ? "Auto" : "Off")))
        }
    }

    /// Dimmed labels (locked, inactive) stay readable: 0.7 meets 4.5:1 on black, Increase Contrast goes further.
    private var dimmedTextOpacity: Double {
        contrast == .increased ? 0.9 : 0.7
    }

    private func filmStockAccessibilityValue(_ filter: FilmFilter, locked: Bool) -> String {
        var parts: [String] = []
        if locked { parts.append(NSLocalizedString("Locked", comment: "")) }
        if filter.isFree && !premium.isPremium { parts.append(NSLocalizedString("Free", comment: "")) }
        if filter.isNew && showsNewFilmBadges { parts.append(NSLocalizedString("New", comment: "")) }
        return parts.joined(separator: ", ")
    }

    private var isZoomLocked: Bool {
        cameraManager.isRecording || cameraManager.isTimelapsing || isHoldingFirstExposure
    }

    /// With a film loaded, waits for its first frame too, so the plain picture never flashes by.
    private var isViewfinderReady: Bool {
        hasCameraFrame && (!cameraManager.viewfinder.isActive || cameraManager.viewfinder.isShowingFilm)
    }

    private var isHardwareShutterEnabled: Bool {
        cameraManager.isAuthorized && hasSeenOnboarding && !showLibrary && !showSettings
            && !showTimeLapseSettings && paywallContext == nil
            && !isPrinting && !showCaptionInput
    }

    @ViewBuilder
    private var timerDelayButton: some View {
        if cameraMode != .timeLapse {
            Button {
                switch shootingTimerDelay {
                case 0: shootingTimerDelay = 3
                case 3: shootingTimerDelay = 5
                case 5: shootingTimerDelay = 10
                default: shootingTimerDelay = 0
                }
            } label: {
                if shootingTimerDelay > 0 {
                    Text("\(shootingTimerDelay)s")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.yellow)
                } else {
                    Image(systemName: "timer")
                }
            }
            .accessibilityLabel(Text("Self-timer"))
            .accessibilityValue(shootingTimerDelay > 0
                                ? Text(verbatim: String(format: NSLocalizedString("%d seconds", comment: ""), shootingTimerDelay))
                                : Text("Off"))
        }
    }

    /// Wide windows (iPhone Duo unfolded or half-folded) put the viewfinder on the leading edge
    /// and the controls in a pane beside it instead of below it.
    private var sidePanes: ControlPanes? {
        horizontalSizeClass == .regular ? controlPanes : nil
    }

    private var usesBottomControls: Bool {
        sidePanes == nil
    }

    private static func panes(in proxy: GeometryProxy) -> ControlPanes? {
        let size = proxy.size
        if let fold = proxy.activeVerticalFold {
            return ControlPanes(axis: .horizontal, viewfinder: fold.minX, controls: size.width - fold.maxX,
                                edgeInset: proxy.trailingOcclusionInset)
        }
        if let fold = proxy.activeHorizontalFold {
            return ControlPanes(axis: .vertical, viewfinder: fold.minY, controls: size.height - fold.maxY, edgeInset: 0)
        }
        if size.width > size.height {
            // Full-height 3:4 viewfinder, as long as the controls keep a usable width.
            let rail = proxy.trailingOcclusionInset
            let margin = ControlPanes.viewfinderMargin
            let viewfinder = min((size.height - 2 * margin) * 3 / 4 + 2 * margin,
                                 size.width - rail - ControlPanes.minimumControlWidth)
            return ControlPanes(axis: .horizontal, viewfinder: viewfinder, controls: size.width - viewfinder,
                                edgeInset: rail)
        }
        // Portrait: viewfinder over controls, split as the fold would so folding doesn't reflow.
        let half = (size.height - ControlPanes.nominalFoldGap) / 2
        return ControlPanes(axis: .vertical, viewfinder: half, controls: half, edgeInset: 0)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if cameraManager.isAuthorized {
                    VStack(spacing: 0) {
                        CameraPreviewView(
                            session: cameraManager.session,
                            viewfinder: cameraManager.viewfinder,
                            showsLiveFilm: cameraManager.viewfinder.isActive,
                            mirrorFrontCamera: frontCameraMirrored,
                            isFrontCamera: cameraManager.currentPosition == .front,
                            isZoomEnabled: !isZoomLocked,
                            onFocus: { cameraManager.focus(at: $0) },
                            onPinch: { scale in
                                if let scale {
                                    cameraManager.setZoom(factor: pinchStartZoom * scale)
                                } else {
                                    pinchStartZoom = cameraManager.currentZoomFactor
                                }
                            },
                            onFirstFrame: { hasCameraFrame = true }
                        )
                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                            .clipped()
                            .blur(radius: cameraBlurRadius)
                            .overlay {
                                if let cameraCover {
                                    cameraCover
                                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                                }
                            }
                            .saturation(showsFilmHints ? activeFilter?.previewSaturation ?? 1.0 : 1.0)
                            .overlay {
                                if cameraMode == .doubleExposure, showsFilmHints, let ghost = cameraManager.doubleExposureFirstShot {
                                    DoubleExposureGhost(image: ghost, balance: doubleExposureBalance)
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.3), value: isHoldingFirstExposure)
                            .overlay {
                                // Brief blink as the shutter fires, like a mirror flipping.
                                Color.black
                                    .opacity(shutterBlink ? 0.8 : 0)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            .overlay {
                                if showsFilmHints, let tint = activeFilter?.previewTintColor {
                                    // Stronger tint so the filter is visible in the viewfinder
                                    tint.opacity(0.20).blendMode(.multiply)
                                        .accessibilityHidden(true)
                                }
                            }
                            .overlay {
                                // Vignette hint in preview when a filter is active
                                if showsFilmHints && activeFilter?.effect != nil && selectedLens == nil {
                                    RadialGradient(
                                        colors: [.clear, .black.opacity(0.50)],
                                        center: .center,
                                        startRadius: 80,
                                        endRadius: 300
                                    )
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                            }
                            .overlay {
                                if showsFilmHints, let lens = selectedLens {
                                    LensViewfinderHint(lens: lens)
                                        .accessibilityHidden(true)
                                        .transition(.opacity)
                                }
                            }
                            .animation(.easeInOut(duration: 0.25), value: selectedLens)
                            .overlay {
                                if isCountingDown, countdownValue > 0 {
                                    ZStack {
                                        Color.black.opacity(0.25)
                                        Text("\(countdownValue)")
                                            .font(.system(size: 100, weight: .ultraLight))
                                            .foregroundStyle(.white)
                                            .shadow(color: .black.opacity(0.6), radius: 8)
                                            .contentTransition(.numericText(countsDown: true))
                                            .animation(.easeInOut(duration: 0.3), value: countdownValue)
                                    }
                                }
                            }
                            // The window takes the print's shape. The whole 3:4 frame is still drawn behind it,
                            // because films develop the full photo and the print crops it afterwards.
                            .modifier(ViewfinderDevelop(isDeveloped: isViewfinderDeveloped))
                            .clipShape(ViewfinderWindow(aspect: activeFrameFormat.imageAspect))
                            .background {
                                // The empty window, until the camera has something to show.
                                ViewfinderWindow(aspect: activeFrameFormat.imageAspect)
                                    .fill(.white.opacity(0.08))
                                    .accessibilityHidden(true)
                            }
                            .modifier(CameraTurn(angle: reduceMotion ? 0 : cameraTurn))
                            .scaleEffect(isViewfinderDeveloped || reduceMotion ? 1 : 0.94)
                            .animation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.2), value: isViewfinderDeveloped)
                            .task(id: isViewfinderReady) {
                                guard !isViewfinderDeveloped else { return }
                                // Without a first frame, show whatever the camera has rather than nothing.
                                if !isViewfinderReady { try? await Task.sleep(for: .seconds(2)) }
                                if !Task.isCancelled { isViewfinderDeveloped = true }
                            }
                            .contentShape(ViewfinderWindow(aspect: activeFrameFormat.imageAspect))
                            .overlay {
                                Color.clear
                                    .aspectRatio(activeFrameFormat.imageAspect, contentMode: .fit)
                                    .overlay(alignment: .top) {
                                        if let locked = lockedPreview {
                                            lockedPreviewBanner(name: locked.name, color: locked.color)
                                                .padding(.top, 12)
                                                .transition(.move(edge: .top).combined(with: .opacity))
                                        } else if cameraMode == .doubleExposure {
                                            doubleExposureBanner
                                                .padding(.top, 12)
                                                .transition(.move(edge: .top).combined(with: .opacity))
                                        }
                                    }
                            }
                            .animation(.spring(duration: 0.4, bounce: 0.2), value: isPreviewingLockedFilter)
                            .animation(.spring(duration: 0.4, bounce: 0.2), value: cameraMode == .doubleExposure)
                            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.15), value: activeFrameFormat)
                            .padding(.horizontal, usesBottomControls ? ViewfinderWindow.margin : 0)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewfinderFrameHeight = $0 }
                            .scaleEffect(viewfinderScale, anchor: .top)
                            .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: viewfinderScale)
                            .frame(maxWidth: .infinity)
                        if usesBottomControls {
                            Spacer()
                        }
                    }
                    // The keyboard for the caption shrinks this layout, and the viewfinder fits whatever
                    // height it gets. Its height from before the caption card is kept instead, so the
                    // keyboard covers the viewfinder rather than squeezing it.
                    .frame(height: usesBottomControls && showCaptionInput ? viewfinderSteadyHeight : nil,
                           alignment: .top)
                    .pinned(to: sidePanes?.axis == .vertical ? .center : .top)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if !showCaptionInput { viewfinderSteadyHeight = height }
                    }
                    .viewfinderPane(sidePanes)
                } else if cameraManager.isAccessDenied {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.fill")
                            .font(.largeTitle)
                        Text("Camera access required")
                            .font(.headline)
                        // Without this, someone who tapped "Don't Allow" during onboarding is stuck.
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            Text("Turn on camera access in Settings to start shooting.")
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                            Button("Open Settings") { openURL(settingsURL) }
                                .buttonStyle(.borderedProminent)
                                .tint(.white)
                                .foregroundStyle(.black)
                                .padding(.top, 8)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
                }

                VStack(spacing: 0) {
                    Spacer()
                    if usesBottomControls && showLocationPrompt && printingEntry == nil && !showCaptionInput {
                        locationPromptCard
                            .frame(maxWidth: 520)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if usesBottomControls && showCaptionInput && printingEntry == nil {
                        captionInputCard
                            .frame(maxWidth: 520)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    Group {
                        if showsStrip {
                            Group {
                                switch activeStrip {
                                // The row being left clears quickly, so it isn't seen behind the new cards.
                                case .films: filmStrip.transition(.opacity.animation(.easeOut(duration: 0.12)))
                                case .lenses: lensStrip.transition(.opacity.animation(.easeOut(duration: 0.12)))
                                case .frames, .none: frameStrip.transition(.opacity.animation(.easeOut(duration: 0.12)))
                                }
                            }
                            .modifier(EdgeFade())
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stripHeight = $0 }
                            // The cards bring themselves in, one after another.
                            .transition(.asymmetric(insertion: .identity,
                                                    removal: .move(edge: .bottom).combined(with: .opacity)))
                        } else if usesBottomControls && showsBalanceControl {
                            doubleExposureBalanceControl
                                .padding(.horizontal, 20)
                                .foldAvoiding()
                                .padding(.bottom, 2)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        } else if usesBottomControls && cameraManager.availableZoomOptions.count > 1 {
                            zoomControlRow
                                .foldAvoiding()
                                .padding(.bottom, 2)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .animation(.spring(duration: 0.45, bounce: 0.2), value: activeStrip)
                .onChange(of: showsBalanceControl) { _, shows in
                    // The balance slider takes the strip's place once the first exposure is held.
                    if shows { activeStrip = .none }
                }
                .animation(.spring(duration: 0.4, bounce: 0.1), value: showCaptionInput)
                .animation(.spring(duration: 0.4, bounce: 0.1), value: showLocationPrompt)
                .animation(.spring(duration: 0.4, bounce: 0.1), value: showsBalanceControl)
                .viewfinderPane(sidePanes)

                if let panes = sidePanes {
                    let sideBySide = panes.axis == .horizontal
                    controlPane(axis: panes.axis)
                        .padding(.trailing, panes.edgeInset)
                        .frame(width: sideBySide ? panes.controls : nil, height: sideBySide ? nil : panes.controls)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sideBySide ? .trailing : .bottom)
                }
            }
            .onGeometryChange(for: ControlPanes?.self) { proxy in
                Self.panes(in: proxy)
            } action: { panes in
                controlPanes = panes
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if usesBottomControls {
                    bottomRow
                        // Not sideways: the iPhone Duo's side rail swallows taps on anything under it.
                        .ignoresSafeArea(edges: .vertical)
                }
            }
            // Only the compact layout's caption card lifts the screen with the keyboard. The print
            // animation moves its own caption field, and the side layout keeps its shape, so the
            // viewfinder and the bottom row stay where they are.
            .ignoresSafeArea(.keyboard, edges: usesBottomControls && showCaptionInput ? [] : .all)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill")
                    }
                    .accessibilityLabel(Text("Settings"))
                    .matchedTransitionSource(id: "settings", in: sheetZoom)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    lightButton
                }

                ToolbarItem(placement: .topBarTrailing) {
                    timerDelayButton
                }

                ToolbarItem(placement: .topBarTrailing) {
                    modeToolbarButton
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button { flipCameraWithAnimation() } label: {
                        Image(systemName: "arrow.triangle.2.circlepath.camera")
                            .symbolEffect(.rotate, value: cameraTurn)
                    }
                    .accessibilityLabel(Text("Flip Camera"))
                    .disabled(isHoldingFirstExposure)
                }
            }
        }
        .fullScreenCover(isPresented: $showLibrary) {
            LibraryView(isDetailOpen: $libraryDetailOpen, isSelectMode: $librarySelectMode, openEntryID: $libraryDeepLinkID,
                        onClose: { showLibrary = false })
                .ignoresSafeArea()
                .environment(PremiumManager.shared)
                .navigationTransition(.zoom(sourceID: "library", in: sheetZoom))
                .interactiveDismissDisabled(libraryDetailOpen || librarySelectMode)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environment(PremiumManager.shared)
                .environment(LanguageManager.shared)
                .navigationTransition(.zoom(sourceID: "settings", in: sheetZoom))
        }
        .sheet(item: $paywallContext) { context in
            PaywallView(
                context: context,
                previewImage: context.highlighted == .filmStocks ? recentEntries.first?.thumbnail(maxPixelSize: 1200) : nil,
                onClose: { paywallContext = nil }
            )
            .environment(PremiumManager.shared)
        }
        .sheet(isPresented: $showTimeLapseSettings) {
            TimeLapseSettingsView()
                .navigationTransition(.zoom(sourceID: "timelapse", in: sheetZoom))
        }
        .overlay {
            if usesBottomControls, isPrinting {
                printAnimation()
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .overlay {
            if cameraManager.isFinishingTimelapseVideo {
                ProcessingTimeLapseOverlay()
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(.easeIn(duration: 0.15), value: printingEntry == nil)
        .animation(.easeIn(duration: 0.15), value: printingEntries.isEmpty)
        .animation(.easeInOut(duration: 0.25), value: cameraManager.isFinishingTimelapseVideo)
        .task {
            applyDefaultFilterIfNeeded()
            if hasSeenOnboarding {
                await cameraManager.configure()
            }
            store.migrateIfNeeded(into: modelContext)
        }
        .onChange(of: premium.isPremium) { _, isPremium in
            if isPremium { applyDefaultFilterIfNeeded() }
            MemoryWidgetExporter.export(from: library, container: modelContext.container, isPremium: isPremium)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                // Catch renewals, expirations and refunds that happened while the app was in the background.
                Task { await premium.refreshPurchaseStatus() }
            case .background:
                MemoryWidgetExporter.export(from: library, container: modelContext.container, isPremium: premium.isPremium)
            default:
                break
            }
        }
        .onOpenURL { handleDeepLink($0) }
        .onChange(of: countdownValue) { _, value in
            guard isCountingDown, value > 0 else { return }
            AccessibilityNotification.Announcement("\(value)").post()
        }
        .onChange(of: viewfinderLook, initial: true) { _, look in
            cameraManager.viewfinder.setLook(look)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: cameraManager.shutterCount)
        .onChange(of: cameraManager.shutterCount) {
            shutterBlink = true
            Task {
                try? await Task.sleep(for: .milliseconds(50))
                withAnimation(.easeOut(duration: 0.18)) { shutterBlink = false }
            }
        }
        // Volume buttons and Camera Control take a photo, or start and stop a recording.
        // Kept behind the screen: placed on the screen itself, it takes every tap meant for the
        // iPhone Duo's side toolbar. It must be a drawn color, because a clear one drops the events.
        .background {
            Color.black.onCameraCaptureEvent(isEnabled: isHardwareShutterEnabled) { event in
                if event.phase == .ended { handleShutter() }
            }
        }
        .onChange(of: cameraMode) { _, mode in
            if mode != .video {
                cameraManager.turnTorchOff()
            }
            if mode == .video {
                Task { await cameraManager.prepareMicrophone() }
            }
            if mode != .doubleExposure {
                cameraManager.discardDoubleExposure()
                doubleExposureBalance = 0
            }
        }
        .onChange(of: hasSeenOnboarding) { _, newValue in
            if newValue {
                Task { await cameraManager.configure() }
            }
        }
        .onChange(of: showLibrary) { _, isShowing in
            if isShowing {
                cameraManager.stop()
            } else {
                cameraManager.resume()
            }
        }
        .onChange(of: totalPhotosCount) { oldCount, newCount in
            if newCount > oldCount { ReviewPrompter.recordCaptureDay() }
        }
        .onChange(of: frontCameraMirrored) { _, mirrored in
            cameraManager.setFrontCameraMirrored(mirrored)
        }
        .onChange(of: cameraManager.capturedImage) { _, image in
            guard let image else { return }
            cameraManager.capturedImage = nil
            let look = currentLook
            let inTimelapse = isInTimelapse
            let mode = cameraMode
            enqueueDevelopment {
                let jpeg = await CaptureDevelopment.developedJPEG(from: image, film: look.film, lens: look.lens)
                // Time-lapse frames saved as separate prints are marked too, for the library's kind filter.
                let entry = makeEntry(imageData: jpeg, look: look, isTimelapse: inTimelapse,
                                      isDoubleExposure: mode == .doubleExposure)
                modelContext.insert(entry)
                if inTimelapse {
                    timelapsePendingEntries.append(entry)
                    return
                }
                pendingEntry = entry
                totalPhotosCount += 1
                Analytics.track(mode == .doubleExposure ? .doubleExposureCaptured : .photoCaptured, captureAnalytics)
                if mode == .doubleExposure {
                    // Each double exposure starts from the default balance; Retake keeps it.
                    doubleExposureBalance = 0
                }
                presentNewPrint(entry)
            }
        }
        .onChange(of: cameraManager.capturedVideoURL) { _, url in
            guard let url else { return }
            cameraManager.capturedVideoURL = nil
            let look = currentLook
            enqueueDevelopment {
                let thumbnail = await videoThumbnail(from: url) ?? UIImage()
                let jpeg = await CaptureDevelopment.developedJPEG(from: thumbnail, film: look.film, lens: look.lens)
                let entry = makeEntry(imageData: jpeg, look: look)
                entry.videoFilename = store.saveVideo(from: url, id: entry.id)
                modelContext.insert(entry)
                pendingEntry = entry
                totalPhotosCount += 1
                Analytics.track(.videoCaptured, captureAnalytics)
                presentNewPrint(entry)
            }
        }
        .onChange(of: cameraManager.finishedTimelapseVideo) { _, video in
            guard let video else { return }
            cameraManager.finishedTimelapseVideo = nil
            let look = timelapseLook ?? currentLook
            let entry = makeEntry(imageData: video.thumbnailJPEG, look: look, isTimelapse: true)
            entry.videoFilename = store.saveVideo(from: video.url, id: entry.id)
            modelContext.insert(entry)
            pendingEntry = entry
            Analytics.track(.timelapseCaptured, captureAnalytics)
            presentNewPrint(entry)
        }
        .onChange(of: cameraManager.isTimelapsing) { _, isActive in
            if isActive {
                isInTimelapse = true
                timelapsePendingEntries = []
            } else {
                // Flip the local flag inside a Task so that the capturedImage onChange
                // for the final frame (batched in the same SwiftUI update) still sees
                // isInTimelapse = true, then wait for the queued frames to finish developing
                // so they are all on the stack before we collect it.
                Task { @MainActor in
                    isInTimelapse = false
                    await developmentQueue?.value
                    guard !timelapsePendingEntries.isEmpty else { return }
                    totalPhotosCount += timelapsePendingEntries.count
                    Analytics.track(.timelapseCaptured, captureAnalytics)
                    if printAnimationEnabled {
                        printingEntries = timelapsePendingEntries
                    } else {
                        captureFlowFinished()
                    }
                    timelapsePendingEntries = []
                }
            }
        }
    }

    // MARK: - Lens and frame strips

    private var showsStrip: Bool {
        usesBottomControls && activeStrip != .none && !showCaptionInput
    }

    /// Shrinks the viewfinder just enough to clear an open strip, so the lens or format being
    /// picked is seen in full. Scaled rather than resized to leave the camera layers alone.
    private var viewfinderScale: CGFloat {
        guard showsStrip, viewfinderFrameHeight > 0, let available = viewfinderSteadyHeight else { return 1 }
        return min(1, max(0.5, (available - stripHeight) / viewfinderFrameHeight))
    }

    /// Titles set the rows apart in the wide layout, so they need less room of their own.
    private var stripPadding: CGFloat { usesBottomControls ? 6 : 3 }

    private var lensStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                lensCard(nil)
                    .modifier(StripEntrance(index: 0, isEnabled: usesBottomControls))
                ForEach(Array(Lens.allCases.enumerated()), id: \.element) { index, lens in
                    lensCard(lens)
                        .modifier(StripEntrance(index: index + 1, isEnabled: usesBottomControls))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, stripPadding)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .defaultScrollAnchor(usesBottomControls ? .center : .leading, for: .alignment)
        .sensoryFeedback(.selection, trigger: selectedLens)
        .task(id: selectedFilterName) {
            guard let reference = Self.stripReference else { return }
            let film = activeFilter?.effect
            var previews = await FilmStockPreviews.renderLenses(film: film, from: reference)
            if let film, let name = selectedFilterName {
                previews[""] = await FilmStockPreviews.render([(name: name, effect: film)], from: reference)[name]
            }
            guard !Task.isCancelled else { return }
            lensPreviews = previews
        }
    }

    private static let stripReference: UIImage? = UIImage(named: "filter_reference").map {
        $0.preparingThumbnail(of: CGSize(width: 180, height: 180)) ?? $0
    }

    private func lensCard(_ lens: Lens?) -> some View {
        let isSelected = selectedLens == lens
        let locked = lens?.isLocked(for: premium) ?? false
        let name = lens?.name ?? NSLocalizedString("No lens", comment: "")
        return Button {
            // Locked lenses can be tried in the viewfinder, like locked films; the shutter asks to unlock.
            if let lens, locked, !isSelected {
                Analytics.track(.lockedFilterPreviewed, ["filter": lens.name])
            }
            withAnimation(.snappy) { selectedLens = lens }
        } label: {
            thumbnailCardLabel(name: name, color: lens?.color ?? .white, isSelected: isSelected, locked: locked,
                               image: lensPreviews[lens?.name ?? ""])
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(LocalizedStringKey(locked ? "Locked" : "")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label { Text(verbatim: name) } icon: { Image(systemName: "camera.aperture") }
        }
    }

    /// Formats, then frame colors, in one row so the viewfinder above keeps its size.
    private var frameStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 10) {
                HStack(spacing: 8) {
                    ForEach(Array(FrameFormat.allCases.enumerated()), id: \.element) { index, format in
                        frameFormatChip(format)
                            .frame(width: 56)
                            .modifier(StripEntrance(index: index, isEnabled: usesBottomControls))
                    }
                }
                .sensoryFeedback(.selection, trigger: selectedFrameFormatRaw)

                stripDivider
                    .modifier(StripEntrance(index: FrameFormat.allCases.count, isEnabled: usesBottomControls))

                packCards
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }

    // MARK: - Filter strip

    private var filmStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    originalFilmCard
                        .modifier(StripEntrance(index: filmEntranceIndex(0), isEnabled: usesBottomControls))
                    filmCards(filmFilters, startingAt: 1)
                    stripDivider
                    filmCards(instantFilters, startingAt: 1 + filmFilters.count)
                    stripDivider
                    filmCards(weirdFilters, startingAt: 1 + filmFilters.count + instantFilters.count)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, stripPadding)
            }
            .onAppear {
                if let selectedFilterName { proxy.scrollTo(selectedFilterName, anchor: .center) }
                showsNewFilmBadges = seenDropID < FilmDrops.latestDropID
                seenDropID = FilmDrops.latestDropID
            }
        }
        .sensoryFeedback(.selection, trigger: selectedFilterName)
        .task {
            guard filmStockPreviews.isEmpty, let reference = Self.stripReference else { return }
            filmStockPreviews = await renderFilmStockPreviews(from: reference)
        }
    }

    /// The row opens centred on the selected film, so the stagger starts at the first card on screen.
    private func filmEntranceIndex(_ position: Int) -> Int {
        let films = filmFilters + instantFilters + weirdFilters
        let selected = films.firstIndex { $0.name == selectedFilterName }.map { $0 + 1 } ?? 0
        let firstVisible = min(max(0, selected - 2), max(0, films.count - 4))
        return position - firstVisible
    }

    private func filmCards(_ filters: [FilmFilter], startingAt start: Int) -> some View {
        ForEach(Array(filters.enumerated()), id: \.element.id) { index, filter in
            let isSelected = selectedFilterName == filter.name
            let locked = filter.isLocked(for: premium)
            filterCard(filter: filter, isSelected: isSelected, locked: locked,
                       previewImage: filmStockPreviews[filter.name]) {
                // Locked stocks can still be picked: the viewfinder previews them and the
                // shutter asks to unlock, so people see the look before being asked to pay.
                if locked && !isSelected {
                    Analytics.track(.lockedFilterPreviewed, ["filter": filter.name])
                }
                withAnimation(.snappy) { selectedFilterName = isSelected ? nil : filter.name }
            }
            .modifier(StripEntrance(index: filmEntranceIndex(start + index), isEnabled: usesBottomControls))
            .id(filter.name)
        }
    }

    private var originalFilmCard: some View {
        let isSelected = selectedFilterName == nil
        return Button {
            withAnimation(.snappy) { selectedFilterName = nil }
        } label: {
            thumbnailCardLabel(name: NSLocalizedString("Original", comment: ""), color: .white, isSelected: isSelected,
                               locked: false, image: nil)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Original"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label("Original", systemImage: "camera.filters")
        }
    }

    private var stripDivider: some View {
        Capsule()
            .fill(.white.opacity(0.25))
            .frame(width: 1, height: 44)
            .frame(maxHeight: .infinity)
    }

    // MARK: - Frame format row

    /// Classic / Square / Wide / Mini, as on the Filters sheet; shown in the wide layout's control pane.
    private var frameFormatRow: some View {
        HStack(spacing: 8) {
            ForEach(FrameFormat.allCases) { format in
                frameFormatChip(format)
            }
        }
        .sensoryFeedback(.selection, trigger: selectedFrameFormatRaw)
    }

    private func frameFormatChip(_ format: FrameFormat) -> some View {
        let isSelected = activeFrameFormat == format
        let locked = !format.isFree && !premium.isPremium
        return Button {
            if locked {
                presentPaywall(.feature(.frameFormats))
            } else {
                withAnimation(.snappy) { selectedFrameFormatRaw = format.rawValue }
            }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    // Miniature polaroid in the format's proportions
                    let height: CGFloat = 34
                    let width = min(44, height * format.frameAspect)
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.black.opacity(0.35))
                            .padding([.horizontal, .top], 2)
                        Color.clear.frame(height: 6)
                    }
                    .frame(width: width, height: width / format.frameAspect)
                    .background(.white)

                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isSelected ? Color.yellow : .clear, lineWidth: 1.5)
                )

                Text(LocalizedStringKey(format.displayName))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(locked ? .white.opacity(dimmedTextOpacity) : .white)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected { SelectionCheckmark().offset(x: 4, y: -4) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LocalizedStringKey(format.displayName)))
        .accessibilityValue(Text(LocalizedStringKey(locked ? "Locked" : "")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer()
    }

    // MARK: - Color strip

    private var colorStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                packCards
            }
            .padding(.horizontal, 20)
            .padding(.vertical, stripPadding)
        }
    }

    @ViewBuilder
    private var packCards: some View {
        packCard(name: NSLocalizedString("White", comment: "Frame color"), color: .white, isFree: true,
                 isSelected: selectedPackName == nil) {
            withAnimation(.snappy) { selectedPackName = nil }
        }
        .modifier(StripEntrance(index: FrameFormat.allCases.count + 1, isEnabled: usesBottomControls))
        ForEach(Array(polaPackColors.enumerated()), id: \.element.id) { index, pack in
            let isSelected = selectedPackName == pack.name
            let locked = pack.isLocked(for: premium)
            packCard(name: pack.name, color: pack.color, isFree: pack.isFree, isSelected: isSelected, locked: locked) {
                if locked {
                    presentPaywall(.feature(.frameColors))
                } else {
                    withAnimation(.snappy) {
                        selectedPackName = isSelected ? nil : pack.name
                    }
                }
            }
            .modifier(StripEntrance(index: FrameFormat.allCases.count + 2 + index, isEnabled: usesBottomControls))
        }
    }

    private func packCard(name: String, color: Color, isFree: Bool, isSelected: Bool, locked: Bool = false,
                          onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(spacing: 5) {
                ZStack {
                    color

                    if locked {
                        // Lighter than on films, whose look survives more dimming than a flat color.
                        Color.black.opacity(0.3)
                        Image(systemName: "lock.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if isSelected {
                        // The black gap keeps the ring visible around a yellow or white square.
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.black, lineWidth: 4)
                        RoundedRectangle(cornerRadius: 12).strokeBorder(.yellow, lineWidth: 2)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        SelectionCheckmark()
                            .shadow(color: .black.opacity(0.4), radius: 1.5)
                            .padding(2)
                    }
                }

                Text(name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(locked ? .white.opacity(dimmedTextOpacity) : .white)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(LocalizedStringKey(locked ? "Locked" : isFree ? "Free" : "")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label { Text(verbatim: name) } icon: { Image(systemName: "circle.fill") }
        }
    }

    private func filterCard(filter: FilmFilter, isSelected: Bool, locked: Bool = false,
                            previewImage: UIImage? = nil, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            thumbnailCardLabel(name: filter.name, color: filter.color, isSelected: isSelected, locked: locked,
                               image: previewImage,
                               showsNewBadge: showsNewFilmBadges && filter.isNew)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: filter.name))
        .accessibilityValue(Text(filmStockAccessibilityValue(filter, locked: locked)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label { Text(verbatim: filter.name) } icon: { Image(systemName: "camera.filters") }
        }
    }

    /// Shows the plain sample photo until `image` has been rendered.
    private func thumbnailCardLabel(name: String, color: Color, isSelected: Bool, locked: Bool,
                                    image: UIImage?, showsNewBadge: Bool = false) -> some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(isSelected ? color.opacity(0.3) : Color.white.opacity(0.12))

                if let image = image ?? Self.stripReference {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }

                if locked {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(.black.opacity(0.5))
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isSelected ? color : Color.clear, lineWidth: 1.5)
            )
            .overlay(alignment: .topTrailing) {
                if isSelected { SelectionCheckmark() }
            }
            .overlay(alignment: .bottom) {
                if showsNewBadge { NewBadge().padding(.bottom, 4) }
            }

            Text(name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(locked ? .white.opacity(dimmedTextOpacity) : .white)
                .lineLimit(1)
        }
    }

    // MARK: - Shutter row

    private var shutterRow: some View {
        shutterButton
            .foldAvoiding()
    }

    private var shutterAccessibilityLabel: LocalizedStringKey {
        switch cameraMode {
        case .photo: "Take Photo"
        case .video: cameraManager.isRecording ? "Stop Recording" : "Start Recording"
        case .timeLapse: cameraManager.isTimelapsing ? "Stop Time Lapse" : "Start Time Lapse"
        case .doubleExposure: isHoldingFirstExposure ? "Take Second Exposure" : "Take First Exposure"
        }
    }

    private var shutterButton: some View {
        Button {
            handleShutter()
        } label: {
            ZStack {
                Circle()
                    .fill(cameraMode == .video ? Color.red : Color.white)
                    .frame(width: 72, height: 72)
                    .padding(1)

                if cameraMode == .video && cameraManager.isRecording {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.white)
                        .frame(width: 22, height: 22)
                        .transition(.scale.combined(with: .opacity))
                } else if cameraMode == .timeLapse {
                    VStack(spacing: 1) {
                        Text("\(Int(timelapsInterval))s")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.black)
                        if cameraManager.isTimelapsing {
                            Text("\(cameraManager.timelapsePhotoCount)/\(cameraManager.timelapseMaxPhotos)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.black.opacity(0.7))
                        }
                    }
                    .transition(.scale.combined(with: .opacity))
                } else if cameraMode == .doubleExposure {
                    Group {
                        if isDoubleExposureLocked {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 18, weight: .bold))
                        } else {
                            VStack(spacing: 1) {
                                Image(systemName: "square.on.square")
                                    .font(.system(size: 13, weight: .bold))
                                Text(verbatim: isHoldingFirstExposure ? "2/2" : "1/2")
                                    .font(.system(size: 13, weight: .bold, design: .rounded))
                                    .contentTransition(.numericText())
                            }
                        }
                    }
                    .foregroundStyle(.black)
                    .transition(.scale.combined(with: .opacity))
                }

                // Timelapse progress ring — animates linearly between each shot
                if cameraMode == .timeLapse && cameraManager.isTimelapsing {
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: false)) { context in
                        let elapsed = context.date.timeIntervalSince(cameraManager.timelapsePhaseStart)
                        let progress = min(1.0, max(0.0, elapsed / timelapsInterval))
                        Circle()
                            .trim(from: 0, to: progress)
                            .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .frame(width: 82, height: 82)
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
            .frame(width: 82, height: 82)
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.35), value: cameraMode)
            .animation(.snappy, value: isHoldingFirstExposure)
        }
        .scaleEffect(shutterScaleTrigger ? 0.88 : 1.0)
        .animation(.spring(duration: 0.45, bounce: 0.5), value: shutterScaleTrigger)
        .onChange(of: cameraMode) {
            guard !reduceMotion else { return }
            shutterScaleTrigger = true
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                shutterScaleTrigger = false
            }
        }
        .modifier(PolaGlassEffectModifier())
        .accessibilityLabel(Text(shutterAccessibilityLabel))
        .accessibilityFocused($isShutterFocused)
    }

    private var filmButton: some View {
        let hasNewFilms = seenDropID < FilmDrops.latestDropID
        return stripToggleButton(icon: "camera.filters", label: "FILM", strip: .films,
                                 isCustomized: selectedFilterName != nil, showsDot: hasNewFilms,
                                 value: [
                                     selectedFilterName ?? NSLocalizedString("Original", comment: ""),
                                     hasNewFilms ? NSLocalizedString("New film stocks", comment: "") : nil,
                                 ].compactMap { $0 }.joined(separator: ", "))
    }

    private var lensButton: some View {
        stripToggleButton(icon: "camera.aperture", label: "Lens", strip: .lenses, isCustomized: selectedLens != nil,
                          value: selectedLens?.name ?? NSLocalizedString("No lens", comment: ""))
    }

    private var frameButton: some View {
        stripToggleButton(icon: "photo.artframe", label: "Frame", strip: .frames,
                          isCustomized: selectedPackName != nil || activeFrameFormat != .classic,
                          value: [NSLocalizedString(activeFrameFormat.displayName, comment: ""), selectedPackName]
                              .compactMap { $0 }.joined(separator: ", "))
    }

    /// `isCustomized` lights the button up while a film, lens or frame is in use.
    private func stripToggleButton(icon: String, label: LocalizedStringKey, strip: ActiveStrip,
                                   isCustomized: Bool, showsDot: Bool = false, value: String) -> some View {
        let isOpen = activeStrip == strip
        let isActive = isOpen || isCustomized
        return Button {
            activeStrip = isOpen ? .none : strip
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isOpen ? .black : isActive ? .white : .white.opacity(dimmedTextOpacity))
                    .frame(width: 46, height: 46)
                    .background(isOpen ? Color.yellow : .white.opacity(isActive ? 0.28 : 0.12), in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if showsDot {
                            Circle()
                                .fill(Color(red: 1.0, green: 0.8, blue: 0.3))
                                .frame(width: 10, height: 10)
                                .overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
                                .offset(x: -2, y: 2)
                        }
                    }
                Text(label)
                    .textCase(.uppercase)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isActive ? .white : .white.opacity(dimmedTextOpacity))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: isOpen)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            Label(label, systemImage: icon)
        }
    }

    // MARK: - Zoom controls

    private var zoomControlRow: some View {
        ZoomSelectorView(options: cameraManager.availableZoomOptions, factor: cameraManager.currentZoomFactor,
                         onSelect: { cameraManager.switchZoom(to: $0) },
                         onDrag: { cameraManager.setZoom(factor: $0) })
            .disabled(isZoomLocked)
            .opacity(isZoomLocked ? 0.4 : 1.0)
    }

    // MARK: - Bottom row

    private var libraryButton: some View {
        Button { showLibrary = true } label: {
            let excludeID = printingEntry?.id
            let recent = Array(recentEntries.filter { $0.id != excludeID }.prefix(2))

            // Ticks every second to animate the developing print, so it must use cached thumbnails:
            // decoding full-resolution photos here kept the camera screen busy the whole time.
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                ZStack {
                    if recent.isEmpty {
                        Circle()
                            .fill(.white.opacity(0.15))
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(systemName: "photo.on.rectangle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(.white)
                            }
                    }
                    if recent.count >= 2, let img = recent[1].thumbnail(maxPixelSize: 160) {
                        miniPolaroid(image: img, entry: recent[1])
                            .rotationEffect(.degrees(-9))
                            .scaleEffect(0.85)
                            .opacity(0.85)
                            .offset(x: -5, y: 4)
                            .id(recent[1].id)
                    }
                    if let front = recent.first, let img = front.thumbnail(maxPixelSize: 160) {
                        miniPolaroid(image: img, entry: front)
                            .rotationEffect(.degrees(5))
                            .id(front.id)
                            .transition(.asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity),
                                removal: .identity
                            ))
                    }
                }
                .animation(.spring(duration: 0.5, bounce: 0.4), value: recent.first?.id)
                .frame(width: 44, height: 44)
            }
        }
        .accessibilityLabel(Text("Library"))
        .matchedTransitionSource(id: "library", in: sheetZoom)
    }

    /// Control pane of the wide layout. The modes and shutter row stay pinned to the bottom;
    /// above them sit the note cards, frame and film options and zoom, or the print animation.
    private func controlPane(axis: ControlPanes.Axis) -> some View {
        // Stacked under the viewfinder the pane is short, so the print takes all of it
        // and a note replaces the option rows while it's up.
        let stacked = axis == .vertical
        let showsNote = showCaptionInput || showLocationPrompt
        // Beside the viewfinder four titled rows only just fit above the shutter.
        let spacing: CGFloat = stacked ? 14 : 8
        return VStack(spacing: spacing) {
            ZStack {
                if isPrinting {
                    GeometryReader { geo in
                        printAnimation(fitting: geo.size.height)
                    }
                    .clipped()
                } else {
                    VStack(spacing: spacing) {
                        // Notes sit at the top so the caption field stays above the keyboard.
                        if showLocationPrompt && !showCaptionInput {
                            locationPromptCard
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                        if showCaptionInput {
                            captionInputCard
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        Spacer(minLength: 0)

                        if stacked {
                            if !showsNote {
                                // The pane is wide here, so shape and color share a row.
                                HStack(alignment: .top, spacing: 8) {
                                    optionSection("Format") { frameFormatRow.padding(.horizontal, 20) }
                                        .frame(width: 310)
                                    optionSection("Color") { colorStrip.modifier(EdgeFade()) }
                                }
                                HStack(alignment: .top, spacing: 8) {
                                    optionSection("Lens") { lensStrip.modifier(EdgeFade()) }
                                        .frame(width: 310)
                                    optionSection("Film") { filmStrip.modifier(EdgeFade()) }
                                }
                            }
                        } else {
                            VStack(spacing: 6) {
                                optionSection("Format") { frameFormatRow.padding(.horizontal, 20) }
                                optionSection("Color") { colorStrip.modifier(EdgeFade()) }
                                optionSection("Lens") { lensStrip.modifier(EdgeFade()) }
                                optionSection("Film") { filmStrip.modifier(EdgeFade()) }
                            }
                        }

                        // Zoom is locked while the first exposure is held, so the balance takes its place.
                        if showsBalanceControl {
                            doubleExposureBalanceControl
                                .foldAvoiding()
                                .transition(.opacity)
                        } else if cameraManager.availableZoomOptions.count > 1 {
                            zoomControlRow
                                .foldAvoiding()
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)

            if !(stacked && isPrinting) {
                modePicker
                    .frame(maxWidth: .infinity)
                    .foldAvoiding(coreWidth: 90, strategy: .inset)

                HStack(spacing: 0) {
                    libraryButton
                        .frame(maxWidth: .infinity)
                    shutterRow
                    // Films are always on show above; this keeps the shutter centred.
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: 1)
                }
                .frame(maxWidth: 440)
                // The full-screen print blocks the shutter on phones; here it stays visible, so pause it.
                .disabled(isPrinting)
                .opacity(isPrinting ? 0.4 : 1)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxHeight: .infinity)
        .background(.black)
        .animation(.spring(duration: 0.4, bounce: 0.1), value: showCaptionInput)
        .animation(.spring(duration: 0.4, bounce: 0.1), value: showLocationPrompt)
        .animation(.easeInOut(duration: 0.2), value: isPrinting)
    }

    /// A titled row of the wide layout, where every option is on show at once.
    private func optionSection(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(dimmedTextOpacity))
                .padding(.horizontal, 20)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isPrinting: Bool {
        printingEntry != nil || !printingEntries.isEmpty
    }
    /// The print-and-develop animation for the latest capture: full screen on phones, inside the
    /// control pane in the wide layout. `height` shrinks the polaroid so the whole sequence fits.
    @ViewBuilder
    private func printAnimation(fitting height: CGFloat? = nil) -> some View {
        if let entry = printingEntry {
            PolaroidPrintAnimationView(
                entry: entry,
                captionEnabled: captionPromptEnabled,
                polaroidWidth: height.map { Self.polaroidWidth(fitting: $0) } ?? 220,
                onComplete: {
                    printingEntry = nil
                    isShutterFocused = true
                    captureFlowFinished()
                }
            )
        } else if !printingEntries.isEmpty {
            MultiPolaroidPrintAnimationView(
                entries: printingEntries,
                onComplete: {
                    printingEntries = []
                    isShutterFocused = true
                    captureFlowFinished()
                }
            )
        }
    }

    /// Widest polaroid whose print sequence (polaroid, shake hint and caption bar, about 216pt
    /// besides the photo) fits `height`, assuming the tallest 3:4 frame.
    private static func polaroidWidth(fitting height: CGFloat) -> CGFloat {
        min(220, max(120, (height - 216) * 0.75 + 16))
    }

    private var bottomRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                lensButton
                Spacer()
                shutterRow
                Spacer()
                frameButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            .padding(.bottom, 2)

            HStack(spacing: 0) {
                libraryButton
                    // Centred under the lens button.
                    .frame(width: 52)
                    .frame(width: 72, alignment: .leading)

                modePicker
                    .frame(maxWidth: .infinity)
                    // The selected mode sits in a 90pt capsule at the picker's centre.
                    .foldAvoiding(coreWidth: 90, strategy: .inset)

                filmButton
                    .frame(width: 72, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .background(.black)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    // MARK: - Mode picker

    private var modePicker: some View {
        CameraModeSelectorView(cameraMode: $cameraMode)
            .frame(height: 44)
    }

    // MARK: - Mini polaroid thumbnail

    @ViewBuilder
    private func miniPolaroid(image: UIImage, entry: PolaroidEntry) -> some View {
        let borderColor: Color = {
            if let hex = entry.packColorHex, let c = Color(hex: hex) { return c }
            return polaPackColors.first(where: { $0.name == entry.packName })?.color ?? .white
        }()
        let devProgress: Double = {
            guard entry.developmentProgress < 1.0 else { return 1.0 }
            let timeBased = min(1.0, Date().timeIntervalSince(entry.timestamp) / 30.0)
            return max(entry.developmentProgress, timeBased)
        }()
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 28, height: 28)
            .clipped()
            .overlay {
                if devProgress < 1.0 {
                    Color.black.opacity(max(0, 0.93 * (1.0 - devProgress)))
                }
            }
            .padding(.horizontal, 3)
            .padding(.top, 3)
            .padding(.bottom, 10)
            .background(borderColor)
            .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 2)
    }

    // MARK: - Caption input

    private var captionInputCard: some View {
        VStack(spacing: 12) {
            TextField("Add a note...", text: $pendingCaption)
                .font(.headline)
                .padding(10)
                .background(Color(.systemGray5))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .submitLabel(.done)
                .onSubmit { commitCaption() }

            HStack {
                Button("Skip") { commitCaption() }
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { commitCaption() }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
            }
            .font(.callout)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private func commitCaption() {
        pendingEntry?.caption = pendingCaption
        pendingCaption = ""
        pendingEntry = nil
        withAnimation { showCaptionInput = false }
        captureFlowFinished()
    }

    // MARK: - Post-capture moments

    /// Runs once a capture has fully settled (print animation or caption done). At most one
    /// follow-up is shown per capture, in priority order: location opt-in, milestone paywall, review.
    /// Starts the print animation for a new capture, or goes straight to the caption prompt.
    private func presentNewPrint(_ entry: PolaroidEntry) {
        if printAnimationEnabled {
            printingEntry = entry
        } else if captionPromptEnabled {
            showCaptionInput = true
        } else {
            captureFlowFinished()
        }
    }

    private func captureFlowFinished() {
        if !hasAnsweredLocationPrompt && cameraManager.locationStatus == .notDetermined {
            withAnimation { showLocationPrompt = true }
            return
        }
        if !premium.isPremium && !hasSeenMilestonePaywall && totalPhotosCount >= 3 {
            hasSeenMilestonePaywall = true
            Task {
                try? await Task.sleep(for: .seconds(0.4))
                presentPaywall(.milestone)
            }
            return
        }
        // No review prompt here: it would interrupt someone mid-shoot. Saves and shares ask instead.
    }

    private func handleDeepLink(_ url: URL) {
        guard url.scheme == PolyDeepLink.scheme else { return }
        switch url.host() {
        case "premium":
            if !premium.isPremium { presentPaywall(.feature(.widget)) }
        case "memory":
            libraryDeepLinkID = UUID(uuidString: url.lastPathComponent)
            showLibrary = true
        default:
            break
        }
    }

    private func applyDefaultFilterIfNeeded() {
        guard !didApplyDefaultFilter,
              let filter = filmFilter(named: defaultFilter),
              !filter.isLocked(for: premium) else { return }
        didApplyDefaultFilter = true
        selectedFilterName = filter.name
    }

    // MARK: - Locked filter preview

    private func lockedPreviewBanner(name: String, color: Color) -> some View {
        Button {
            if let context = lockedPreviewPaywallContext {
                presentPaywall(context)
            }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(String(format: NSLocalizedString("Previewing %@", comment: ""), name))
                    .font(.system(size: bannerFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Unlock")
                    .font(.system(size: bannerFontSize - 1, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color(red: 1.0, green: 0.8, blue: 0.3), in: Capsule())
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .padding(.vertical, -6)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(format: NSLocalizedString("Previewing %@", comment: ""), name)))
        .accessibilityHint(Text("Unlock"))
        .accessibilityAddTraits(.isButton)
        .onAppear {
            AccessibilityNotification.Announcement(
                String(format: NSLocalizedString("Previewing %@", comment: ""), name)
            ).post()
        }
    }

    // MARK: - Double exposure

    /// Shows which half of the double exposure is next, with a way to throw the first shot away,
    /// or the unlock pitch when the mode is locked.
    @ViewBuilder
    private var doubleExposureBanner: some View {
        if isDoubleExposureLocked {
            Button { presentPaywall(.feature(.doubleExposure)) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "square.on.square")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PremiumFeature.doubleExposure.color)
                    Text("Double Exposure")
                        .font(.system(size: bannerFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Unlock")
                        .font(.system(size: bannerFontSize - 1, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color(red: 1.0, green: 0.8, blue: 0.3), in: Capsule())
                }
                .padding(.leading, 14)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.vertical, 6)
                .contentShape(Rectangle())
                .padding(.vertical, -6)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Double Exposure"))
            .accessibilityHint(Text("Unlock"))
            .accessibilityAddTraits(.isButton)
        } else {
            HStack(spacing: 8) {
                Text(verbatim: isHoldingFirstExposure ? "2/2" : "1/2")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(PremiumFeature.doubleExposure.color, in: Capsule())
                    .contentTransition(.numericText())
                Text(isHoldingFirstExposure ? "Line up the second shot" : "Take the first shot")
                    .font(.system(size: bannerFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if isHoldingFirstExposure {
                    Button {
                        withAnimation(.snappy) { cameraManager.discardDoubleExposure() }
                    } label: {
                        Label("Retake", systemImage: "arrow.counterclockwise")
                            .font(.system(size: bannerFontSize - 1, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.white, in: Capsule())
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                            .padding(.vertical, -10)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Discards the first shot"))
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, isHoldingFirstExposure ? 5 : 14)
            .padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .animation(.snappy, value: isHoldingFirstExposure)
            .sensoryFeedback(.impact(weight: .light), trigger: isHoldingFirstExposure)
            .onChange(of: isHoldingFirstExposure, initial: true) { _, holding in
                AccessibilityNotification.Announcement(NSLocalizedString(
                    holding ? "Line up the second shot" : "Take the first shot", comment: "")).post()
            }
        }
    }

    private var showsBalanceControl: Bool {
        cameraMode == .doubleExposure && isHoldingFirstExposure
    }

    private var balanceDescription: LocalizedStringKey {
        switch doubleExposureBalance {
        case ..<(-0.05): "More of the first shot"
        case 0.05...: "More of the second shot"
        default: "Default blend"
        }
    }

    /// Slides the double exposure's weight between the two shots. The middle is the default look,
    /// and it snaps back there so it's easy to find again.
    private var doubleExposureBalanceControl: some View {
        HStack(spacing: 10) {
            Text("1st")
            Slider(value: $doubleExposureBalance, in: DoubleExposure.balanceRange, onEditingChanged: { editing in
                if !editing && abs(doubleExposureBalance) < 0.08 {
                    doubleExposureBalance = 0
                }
            })
            .tint(PremiumFeature.doubleExposure.color)
            .accessibilityLabel(Text("Blend balance"))
            .accessibilityValue(Text(balanceDescription))
            Text("2nd")
        }
        .font(.system(size: 12, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(maxWidth: 320)
        .background(.black.opacity(0.55), in: Capsule())
        .sensoryFeedback(.selection, trigger: doubleExposureBalance == 0)
    }

    // MARK: - Location opt-in

    private var locationPromptCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "map.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color(red: 0.2, green: 0.85, blue: 0.55))
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.2, green: 0.85, blue: 0.55).opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remember where you shot it?")
                        .font(.headline)
                    Text("Double-tap a print to flip it and see a map of where it was taken.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Not Now") { answerLocationPrompt(enable: false) }
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Enable Location") { answerLocationPrompt(enable: true) }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
            }
            .font(.callout)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    }

    private func answerLocationPrompt(enable: Bool) {
        hasAnsweredLocationPrompt = true
        withAnimation { showLocationPrompt = false }
        Analytics.track(.locationPromptAnswered, ["enabled": enable ? "yes" : "no"])
        if enable { cameraManager.requestLocationAccess() }
    }

    // MARK: - Video helpers

    private func videoThumbnail(from url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: .zero) { cgImage, _, _ in
                if let cgImage {
                    continuation.resume(returning: UIImage(cgImage: cgImage))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    // MARK: - Shutter actions

    private func handleShutter() {
        if let locked = lockedPreview, let context = lockedPreviewPaywallContext,
           !cameraManager.isRecording, !cameraManager.isTimelapsing {
            Analytics.track(.lockedFilterCaptureBlocked, ["filter": locked.name])
            presentPaywall(context)
            return
        }
        if isDoubleExposureLocked {
            presentPaywall(.feature(.doubleExposure))
            return
        }
        if cameraMode == .video && cameraManager.isRecording {
            cameraManager.stopVideoRecording()
            return
        }
        if cameraMode == .timeLapse && cameraManager.isTimelapsing {
            cameraManager.stopTimelapse()
            return
        }
        if isDevelopingStill {
            return
        }
        if isCountingDown {
            countdownTask?.cancel()
            countdownTask = nil
            withAnimation { isCountingDown = false }
            countdownValue = 0
            return
        }
        guard shootingTimerDelay > 0 else {
            executeCapture()
            return
        }
        isCountingDown = true
        countdownValue = shootingTimerDelay
        countdownTask = Task {
            var count = shootingTimerDelay
            while count > 0 {
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
                count -= 1
                await MainActor.run { countdownValue = count }
            }
            await MainActor.run {
                isCountingDown = false
                countdownValue = 0
                executeCapture()
            }
        }
    }

    private func executeCapture() {
        switch cameraMode {
        case .photo:
            cameraManager.capturePhoto()
        case .video:
            cameraManager.startVideoRecording()
        case .timeLapse:
            let look = currentLook
            timelapseLook = look
            cameraManager.startTimelapse(interval: timelapsInterval, duration: timelapseDuration,
                                         saveAsVideo: timelapseSaveAsVideo, film: look.film, lens: look.lens)
        case .doubleExposure:
            cameraManager.captureDoubleExposureShot(balance: doubleExposureBalance)
        }
    }

    // MARK: - Flip animation

    /// The viewfinder turns over like a card: the old camera on one side, the new one on the other.
    /// The cameras switch while it is edge-on, and a blurred still fills in until the new one is ready.
    private func flipCameraWithAnimation() {
        guard !isFlippingCamera else { return }
        isFlippingCamera = true
        let isTurningToFront = cameraManager.currentPosition == .back
        Task {
            async let still = cameraManager.viewfinderStill()
            withAnimation(.easeIn(duration: 0.2)) {
                cameraBlurRadius = 16
                cameraTurn = 90
            }
            // Just before it is edge-on, so the turn carries on without stopping there.
            try? await Task.sleep(for: .milliseconds(150))
            cameraCover = CameraCover(image: await still)
            withAnimation(.spring(duration: 0.45, bounce: 0.2)) {
                cameraTurn = isTurningToFront ? 180 : 0
            }
            await cameraManager.flipCamera()
            withAnimation(.easeOut(duration: 0.35)) {
                cameraCover = nil
                cameraBlurRadius = 0
            }
            isFlippingCamera = false
        }
    }
}

/// The last picture of the camera being switched off.
private struct CameraCover: View {
    let image: UIImage?

    var body: some View {
        Color(white: 0.12)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Turns the viewfinder around its vertical axis. Past 90° its other side faces the front, so the
/// picture is never seen reversed.
private struct CameraTurn: ViewModifier, Animatable {
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let shown = angle.remainder(dividingBy: 180)
        content
            .scaleEffect(1 - 0.1 * abs(sin(shown * .pi / 180)))
            .rotation3DEffect(.degrees(shown), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
    }
}

#Preview {
    ContentView()
}

/// The first half of a double exposure, laid over the live preview so the second shot can be lined up.
private struct DoubleExposureGhost: View {
    let image: UIImage
    /// Tracks the blend balance: a stronger ghost when the first shot will show through more.
    let balance: Double

    var body: some View {
        // Matches the 3:4 preview inside the full-width viewfinder frame.
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .opacity(balance < 0 ? 0.45 - 0.2 * balance : 0.45 - 0.3 * balance)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The visible part of the 3:4 viewfinder: what the selected film format keeps, with rounded corners.
private struct ViewfinderWindow: Shape {
    static let margin: CGFloat = 12
    static let cornerRadius: CGFloat = 28

    /// Width / height of the print's photo area.
    var aspect: CGFloat

    var animatableData: CGFloat {
        get { aspect }
        set { aspect = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = min(rect.width, rect.height * aspect)
        let height = min(rect.height, rect.width / aspect)
        let window = CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        return RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).path(in: window)
    }
}

/// The viewfinder comes up like an instant photo: pale and soft first, then clear.
private struct ViewfinderDevelop: ViewModifier {
    let isDeveloped: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .blur(radius: isDeveloped || reduceMotion ? 0 : 24)
            .saturation(isDeveloped || reduceMotion ? 1 : 0.1)
            .brightness(isDeveloped || reduceMotion ? 0 : 0.15)
            .animation(.easeOut(duration: 0.9), value: isDeveloped)
            .opacity(isDeveloped ? 1 : 0)
            .animation(.easeOut(duration: 0.35), value: isDeveloped)
    }
}

private struct ProcessingTimeLapseOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 16) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.4)
                Text("Processing time lapse…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(28)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

private struct TimeLapseSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimeLapseSettingsForm()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
        }
    }
}

private struct PolaGlassEffectModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .circle)
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

/// The viewfinder and control panes of the wide camera layout: side by side in landscape
/// (viewfinder leading), stacked in portrait (viewfinder on top).
nonisolated private struct ControlPanes: Equatable, Sendable {
    enum Axis: Equatable, Sendable {
        case horizontal
        case vertical
    }

    static let minimumControlWidth: CGFloat = 340
    /// Inset of the viewfinder from the display edges and the fold.
    static let viewfinderMargin: CGFloat = 16
    /// Roughly the iPhone Duo's fold region, used to split an unfolded portrait screen like a folded one.
    static let nominalFoldGap: CGFloat = 24

    let axis: Axis
    /// Width (side by side) or height (stacked) of each pane.
    let viewfinder: CGFloat
    let controls: CGFloat
    /// Part of the control pane covered by system UI along the trailing edge.
    let edgeInset: CGFloat
}

private extension View {
    /// Pins the view to the viewfinder pane of the wide layout. Without panes it lays out as before;
    /// the modifiers stay in place either way so the camera preview isn't rebuilt on fold changes.
    /// Takes exactly the space offered and places the view in it, letting anything taller spill
    /// past the bottom instead of growing the container and shifting it off-center.
    func pinned(to alignment: Alignment) -> some View {
        Color.clear.overlay(alignment: alignment) { self }
    }

    func viewfinderPane(_ panes: ControlPanes?) -> some View {
        padding(panes == nil ? 0 : ControlPanes.viewfinderMargin)
            .frame(width: panes?.axis == .horizontal ? panes?.viewfinder : nil,
                   height: panes?.axis == .vertical ? panes?.viewfinder : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: panes == nil ? .center : .topLeading)
    }
}

/// Brings the cards of a freshly opened row in one after another.
private struct StripEntrance: ViewModifier {
    /// Place among the cards on screen; cards further along share the last one's delay.
    let index: Int
    let isEnabled: Bool
    @State private var hasEntered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isIn = hasEntered || !isEnabled
        content
            .scaleEffect(isIn || reduceMotion ? 1 : 0.8, anchor: .bottom)
            .offset(y: isIn || reduceMotion ? 0 : 28)
            .opacity(isIn ? 1 : 0)
            .onAppear {
                let delay = reduceMotion ? 0 : Double(min(max(index, 0), 7)) * 0.035
                withAnimation(.spring(duration: 0.4, bounce: reduceMotion ? 0 : 0.3).delay(delay)) {
                    hasEntered = true
                }
            }
    }
}

/// Fades a horizontal scroll view's edges, like the mode picker, but only on a side with more
/// content hidden past it, so items dissolve instead of being cut off at the edge.
private struct EdgeFade: ViewModifier {
    nonisolated struct Overflow: Equatable, Sendable {
        var leading = false
        var trailing = false
    }

    /// Matches the strips' 20pt content padding, so the first and last items rest clear of it.
    var width: CGFloat = 20
    @State private var overflow = Overflow()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Overflow.self) { geometry in
                Overflow(leading: geometry.visibleRect.minX > 1,
                         trailing: geometry.visibleRect.maxX < geometry.contentSize.width - 1)
            } action: { _, newValue in
                withAnimation(.easeOut(duration: 0.15)) { overflow = newValue }
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [overflow.leading ? .clear : .black, .black],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: width)
                    Color.black
                    LinearGradient(colors: [.black, overflow.trailing ? .clear : .black],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: width)
                }
            }
    }
}
