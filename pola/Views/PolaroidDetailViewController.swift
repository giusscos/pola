import CoreMotion
import Photos
import SwiftData
import SwiftUI
import UIKit

// Shared observable video state so toolbar buttons update the SwiftUI page view.
@Observable
private final class DetailVideoState {
    var isPlaying = true
    var isLooping: Bool

    init() {
        isLooping = UserDefaults.standard.object(forKey: "videoLooping") as? Bool ?? true
    }

    func persistLooping() {
        UserDefaults.standard.set(isLooping, forKey: "videoLooping")
    }
}

/// How far the print on screen has developed. Kept out of the model until it is done: writing it
/// there on every step would count as an edit of the library each time.
@Observable
private final class DetailDevelopmentState {
    var entryID: UUID?
    var progress: Double = 1
}

@Observable
private final class PageZoomState {
    var isZoomedIn = false
    /// Goes up each time the flip button is pressed.
    var flipCount = 0
}

/// The pages' safe area, applied as padding: the hosting view ignores its own safe area because
/// zooming scales it, which would otherwise make SwiftUI relayout mid-pinch.
@Observable
private final class DetailLayoutState {
    private(set) var insets = EdgeInsets()
    /// Set while the bars are hidden, so the print keeps its place on screen.
    @ObservationIgnored var isFrozen = false

    func update(_ safeArea: UIEdgeInsets) {
        guard !isFrozen else { return }
        insets = EdgeInsets(top: safeArea.top, leading: safeArea.left, bottom: safeArea.bottom, trailing: safeArea.right)
    }
}

private struct DetailPageView: View {
    @Bindable var entry: PolaroidEntry
    let store: PhotoStore
    let videoState: DetailVideoState
    let development: DetailDevelopmentState
    let zoomState: PageZoomState
    let layout: DetailLayoutState
    let onTap: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var pageSize: CGSize = .zero
    /// Downsampled to the screen; the full photo is only decoded for export.
    @State private var screenImage: UIImage?

    /// The longest side of the page already covers about twice the print's width, so doubling it
    /// while zoomed reaches the full 12 MP photo without decoding it for every page.
    private var screenPixelSize: Int {
        let zoomMultiplier: CGFloat = zoomState.isZoomedIn ? 2 : 1
        return Int((max(pageSize.width, pageSize.height) * displayScale * zoomMultiplier).rounded(.up))
    }

    private var developmentProgress: Double {
        development.entryID == entry.id ? development.progress : entry.developmentProgress
    }

    var body: some View {
        PolaroidPhotoCell(
            image: screenImage ?? entry.latestThumbnail,
            videoURL: entry.videoURL(in: store.videoDirectory),
            isTimelapse: entry.isTimelapse,
            playVideo: true,
            isVideoPlaying: videoState.isPlaying,
            isVideoLooping: videoState.isLooping,
            developmentProgress: developmentProgress,
            animatedExternally: true,
            caption: entry.caption,
            backText: entry.backText,
            showMap: entry.showMap,
            coordinate: entry.coordinate,
            timestamp: entry.timestamp,
            filterName: entry.filterName,
            packName: entry.packName,
            packColorHex: entry.packColorHex,
            captionStyle: entry.captionStyle,
            fontScale: 1.7,
            isLifted: true,
            flipTrigger: zoomState.flipCount,
            onSingleTap: onTap
        )
        .aspectRatio(entry.frameFormat.frameAspect, contentMode: .fit)
        .animation(.snappy(duration: 0.3), value: entry.frameFormatRaw)
        .padding(.horizontal)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        .task(id: screenPixelSize) {
            guard screenPixelSize > 0 else { return }
            screenImage = await entry.downsampledImage(maxPixelSize: CGFloat(screenPixelSize))
        }
        .padding(layout.insets)
    }
}

/// One detail page inside a scroll view, so the print can be pinched and panned like in Photos.
/// Double-tap stays the print's flip, so zooming is pinch-only.
private final class ZoomablePageViewController: UIViewController, UIScrollViewDelegate {
    private static let maximumZoomScale: CGFloat = 4

    let index: Int
    private let zoomState = PageZoomState()
    private let layout: DetailLayoutState
    private let scrollView = UIScrollView()
    private let hostingController: UIHostingController<DetailPageView>

    var isZoomedIn: Bool { zoomState.isZoomedIn }

    init(index: Int, entry: PolaroidEntry, store: PhotoStore, videoState: DetailVideoState,
         development: DetailDevelopmentState, layout: DetailLayoutState, onTap: @escaping () -> Void) {
        self.index = index
        self.layout = layout
        hostingController = UIHostingController(rootView: DetailPageView(
            entry: entry, store: store, videoState: videoState, development: development,
            zoomState: zoomState, layout: layout, onTap: onTap
        ))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func flip() {
        zoomState.flipCount += 1
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = Self.maximumZoomScale
        scrollView.bouncesZoom = true
        // Without edge bounce a zoomed print hands the swipe to the page view at its edge.
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.hideTopEdgeEffect()
        view.addSubview(scrollView)

        hostingController.safeAreaRegions = []
        hostingController.view.backgroundColor = .clear
        addChild(hostingController)
        scrollView.addSubview(hostingController.view)
        hostingController.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard hostingController.view.bounds.size != scrollView.bounds.size else { return }
        scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
        hostingController.view.frame = scrollView.bounds
        scrollView.contentSize = scrollView.bounds.size
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        layout.update(view.safeAreaInsets)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        hostingController.view
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let zoomedIn = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01
        if zoomState.isZoomedIn != zoomedIn { zoomState.isZoomedIn = zoomedIn }
    }
}

private extension UIScrollView {
    /// Pages always count as scrolled, which from iOS 26 leaves a pale band behind the title.
    func hideTopEdgeEffect() {
        if #available(iOS 26, *) { topEdgeEffect.isHidden = true }
    }
}

final class PolaroidDetailViewController: UIViewController {

    var entries: [PrintRecord] = []
    var startIndex: Int = 0
    var store: PhotoStore!
    var library: PrintLibrary!
    var onCurrentIndexChange: ((UUID) -> Void)?
    /// Set by the library so a delete from here can be undone like one from the grid.
    var onDelete: ((PrintRecord) -> Void)?

    var currentEntryID: UUID? {
        guard currentIndex < entries.count else { return nil }
        return entries[currentIndex].id
    }

    private var currentIndex: Int = 0 {
        didSet {
            manageDevelopment()
            updateNavigationTitle()
            updateToolbar()
            thumbnailStrip.setCurrentIndex(currentIndex, animated: true)
            if let id = currentEntryID { onCurrentIndexChange?(id) }
        }
    }

    private let videoState = DetailVideoState()
    private let development = DetailDevelopmentState()
    private let layout = DetailLayoutState()
    private var pageVC: UIPageViewController!
    private let thumbnailStrip = DetailThumbnailStrip()
    private var isSaving = false
    private var saveDidSucceed = false

    private var titleStackView: UIStackView?
    private var dateLabel: UILabel?
    private var detailsLabel: UILabel?
    private var titleNeedsSettleAnimation = false
    private var contentOffsetObservation: NSKeyValueObservation?
    private let shakeManager = CMMotionManager()
    private var developmentLink: CADisplayLink?
    private var shakeBonus: TimeInterval = 0

    /// The print on screen, photo included; only it and its neighbors' pages hold theirs.
    private var currentEntry: PolaroidEntry? {
        guard let id = currentEntryID else { return nil }
        if loadedEntry?.id != id { loadedEntry = library.entry(for: id).map { (id, $0) } }
        return loadedEntry?.entry
    }
    private var loadedEntry: (id: UUID, entry: PolaroidEntry)?

    // MARK: - Development & shake

    private static let developmentDuration: TimeInterval = 30

    private func manageDevelopment() {
        stopDevelopment()
        guard let entry = currentEntry else { return }
        let elapsed = Date().timeIntervalSince(entry.timestamp)

        // Already fully developed — mark it and bail
        if elapsed >= Self.developmentDuration || entry.developmentProgress >= 1.0 {
            // Setting it again would count as an edit and make the library update.
            if entry.developmentProgress < 1.0 { entry.developmentProgress = 1.0 }
            return
        }

        // Seed shakeBonus from stored progress so we never go backwards.
        // Stored progress may be ahead of real time (due to prior shaking).
        shakeBonus = max(0, entry.developmentProgress * Self.developmentDuration - elapsed)
        development.progress = max(entry.developmentProgress, elapsed / Self.developmentDuration)
        development.entryID = entry.id

        let link = CADisplayLink(target: self, selector: #selector(tickDevelopment))
        // Half a minute of slow fading needs no more steps than this to look smooth.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20)
        link.add(to: .main, forMode: .common)
        developmentLink = link

        guard shakeManager.isAccelerometerAvailable else { return }
        shakeManager.accelerometerUpdateInterval = 0.1
        shakeManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let data, let self else { return }
            let a = data.acceleration
            if sqrt(a.x*a.x + a.y*a.y + a.z*a.z) > 2.5 {
                self.shakeBonus += 6          // each shake jumps 6 s of development
                let impactFeedback = UIImpactFeedbackGenerator(style: .light)
                impactFeedback.impactOccurred()
            }
        }
    }

    /// Stores how far the print got, so it carries on from there next time.
    private func stopDevelopment() {
        developmentLink?.invalidate()
        developmentLink = nil
        shakeManager.stopAccelerometerUpdates()
        shakeBonus = 0
        if let id = development.entryID, let entry = library.entry(for: id),
           development.progress > entry.developmentProgress {
            entry.developmentProgress = development.progress
        }
        development.entryID = nil
    }

    @objc private func tickDevelopment() {
        guard let entry = currentEntry, development.entryID == entry.id else { return stopDevelopment() }
        let elapsed = Date().timeIntervalSince(entry.timestamp) + shakeBonus
        development.progress = max(development.progress, min(1.0, elapsed / Self.developmentDuration))
        if development.progress >= 1.0 {
            stopDevelopment()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("Developed", comment: ""))
            library.reload()
            updateToolbar()
        }
    }

    deinit {
        contentOffsetObservation?.invalidate()
        developmentLink?.invalidate()
        shakeManager.stopAccelerometerUpdates()
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.backdrop
        setupTitleView()
        thumbnailStrip.library = library
        thumbnailStrip.entries = entries
        currentIndex = startIndex
        setupPageViewController()
        setupThumbnailStrip()
        thumbnailStrip.setCurrentIndex(currentIndex, animated: false)
    }

    /// A shade darker than white in light mode, so white frames stand out from it.
    private static let backdrop = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemBackground : .secondarySystemBackground
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setBarsHidden(false)
        navigationController?.setToolbarHidden(true, animated: animated)
        stopDevelopment()
        library.reload()
    }

    // MARK: - Showing only the print

    private var areBarsHidden = false

    private func setBarsHidden(_ hidden: Bool) {
        guard areBarsHidden != hidden else { return }
        areBarsHidden = hidden
        layout.isFrozen = true
        navigationController?.setNavigationBarHidden(hidden, animated: true)
        navigationController?.setToolbarHidden(hidden, animated: true)
        // Turns the clock and battery light against the black.
        navigationController?.overrideUserInterfaceStyle = hidden ? .dark : .unspecified
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.thumbnailStrip.alpha = hidden ? 0 : 1
            self.view.backgroundColor = hidden ? .black : Self.backdrop
        } completion: { _ in
            self.layout.isFrozen = self.areBarsHidden
            self.updatePageInsets()
        }
    }

    private func updatePageInsets() {
        guard let page = pageVC.viewControllers?.first else { return }
        layout.update(page.view.safeAreaInsets)
    }

    /// The place kept for the print only fits the size the bars were hidden at.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        setBarsHidden(false)
        coordinator.animate(alongsideTransition: nil) { _ in self.updatePageInsets() }
    }

    private func toggleBars() {
        // Without the bars VoiceOver users would have nothing to navigate to.
        guard !UIAccessibility.isVoiceOverRunning else { return }
        setBarsHidden(!areBarsHidden)
    }

    /// Follows edits, and drops prints that were deleted on another device while this view was open.
    func libraryDidChange(_ prints: [PrintRecord]) {
        let latest = Dictionary(prints.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let id = currentEntryID
        let count = entries.count
        entries = entries.compactMap { latest[$0.id] }
        guard entries.count != count else { return }
        guard !entries.isEmpty else { navigationController?.popViewController(animated: true); return }
        thumbnailStrip.entries = entries
        let index = entries.firstIndex { $0.id == id }
        show(index ?? min(currentIndex, entries.count - 1))
    }

    private func show(_ index: Int, direction: UIPageViewController.NavigationDirection = .forward) {
        currentIndex = index
        guard let page = makePage(for: index) else { return }
        pageVC.setViewControllers([page], direction: direction, animated: false)
    }

    // MARK: - Page view controller

    private func setupPageViewController() {
        pageVC = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        pageVC.dataSource = self
        pageVC.delegate = self

        addChild(pageVC)
        pageVC.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pageVC.view)
        NSLayoutConstraint.activate([
            pageVC.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pageVC.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pageVC.view.topAnchor.constraint(equalTo: view.topAnchor),
            pageVC.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        pageVC.didMove(toParent: self)

        guard !entries.isEmpty else { return }
        if let page = makePage(for: currentIndex) {
            pageVC.setViewControllers([page], direction: .forward, animated: false)
        }
        observePageScroll()
    }

    private func setupThumbnailStrip() {
        let gap: CGFloat = 8
        thumbnailStrip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(thumbnailStrip)
        NSLayoutConstraint.activate([
            thumbnailStrip.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            thumbnailStrip.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            thumbnailStrip.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -gap),
            thumbnailStrip.heightAnchor.constraint(equalToConstant: DetailThumbnailStrip.height)
        ])
        // The pages lay the print out above the strip rather than behind it.
        pageVC.additionalSafeAreaInsets.bottom = DetailThumbnailStrip.height + gap * 2
        thumbnailStrip.onSelect = { [weak self] index in self?.showPage(at: index) }
    }

    /// Jumps straight to a print picked in the thumbnail strip, without the page-turn animation.
    private func showPage(at index: Int) {
        guard index != currentIndex, index < entries.count else { return }
        let direction: UIPageViewController.NavigationDirection = index > currentIndex ? .forward : .reverse
        show(index, direction: direction)
        videoState.isPlaying = true
    }

    private func observePageScroll() {
        guard let sv = pageVC.view.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
        sv.hideTopEdgeEffect()
        contentOffsetObservation = sv.observe(\.contentOffset, options: .new) { [weak self] scrollView, _ in
            self?.applyTitleParallax(offsetX: scrollView.contentOffset.x, width: scrollView.bounds.width)
        }
    }

    private func applyTitleParallax(offsetX: CGFloat, width: CGFloat) {
        guard width > 0, let stack = titleStackView else { return }
        let fraction = (offsetX - width) / width   // –1 (prev) … 0 (rest) … +1 (next)
        let magnitude = min(1, abs(fraction))
        guard magnitude > 0.001 else { return }    // skip when scroll view snaps back to center
        let scale = 1 - magnitude * 0.08
        stack.transform = CGAffineTransform(scaleX: scale, y: scale)
        stack.alpha = 1 - magnitude * 0.72
    }

    private func makePage(for index: Int) -> UIViewController? {
        guard entries.indices.contains(index), let entry = library.entry(for: entries[index].id) else { return nil }
        let vc = ZoomablePageViewController(index: index, entry: entry, store: store, videoState: videoState,
                                            development: development, layout: layout, onTap: { [weak self] in self?.toggleBars() })
        vc.view.tag = index
        return vc
    }

    private var isCurrentPageZoomedIn: Bool {
        (pageVC?.viewControllers?.first as? ZoomablePageViewController)?.isZoomedIn ?? false
    }

    /// Asked by the library's zoom transition before a drag closes this view. Sideways drags
    /// belong to paging and the thumbnail strip, so only a drag from the left edge or a clearly
    /// downward one closes it, and never while the print is zoomed in.
    func shouldBeginInteractiveDismiss(at location: CGPoint, velocity: CGVector) -> Bool {
        guard !isCurrentPageZoomedIn else { return false }
        guard !thumbnailStrip.frame.contains(location) else { return false }
        let backSwipeEdgeWidth: CGFloat = 24
        if location.x <= backSwipeEdgeWidth { return true }
        let isMostlyDownward = velocity.dy > 0 && velocity.dy > abs(velocity.dx) * 2
        return isMostlyDownward
    }

    // MARK: - Navigation title

    private func setupTitleView() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 1

        let date = UILabel()
        date.font = .preferredFont(forTextStyle: .headline)

        let details = UILabel()
        details.font = .preferredFont(forTextStyle: .caption1)
        details.textColor = .secondaryLabel

        stack.addArrangedSubview(date)
        stack.addArrangedSubview(details)
        dateLabel = date
        detailsLabel = details
        titleStackView = stack
        navigationItem.titleView = stack
    }

    /// "Today" and "Yesterday" when they apply, otherwise the full date.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEjmm")
        return formatter
    }()

    private func updateNavigationTitle() {
        guard let entry = currentEntry else { return }

        let hadDirection = titleNeedsSettleAnimation
        titleNeedsSettleAnimation = false

        dateLabel?.text = Self.dateFormatter.string(from: entry.timestamp)
        detailsLabel?.text = [Self.timeFormatter.string(from: entry.timestamp), entry.filterName]
            .compactMap { $0 }
            .joined(separator: " · ")

        if hadDirection {
            UIView.animate(withDuration: 0.4, delay: 0,
                           usingSpringWithDamping: 0.72, initialSpringVelocity: 0.4) {
                self.titleStackView?.transform = .identity
                self.titleStackView?.alpha = 1
            }
        } else {
            titleStackView?.transform = .identity
            titleStackView?.alpha = 1
        }
    }

    // MARK: - Toolbar

    /// Tap shares the polaroid; long-press offers the story layout.
    private lazy var shareItem: UIBarButtonItem = {
        let item = UIBarButtonItem(
            title: nil,
            image: UIImage(systemName: "square.and.arrow.up"),
            primaryAction: UIAction { [weak self] _ in self?.shareCurrent() },
            menu: UIMenu(children: [
                UIAction(title: NSLocalizedString("Share as Story", comment: ""),
                         image: UIImage(systemName: "rectangle.portrait.on.rectangle.portrait")) { [weak self] _ in
                    self?.shareCurrentAsStory()
                }
            ])
        )
        item.accessibilityLabel = NSLocalizedString("Share", comment: "")
        return item
    }()
    private lazy var favoriteItem = makeItem("heart", "Add to Favorites", #selector(toggleFavorite))
    private lazy var saveItem = makeItem("square.and.arrow.down", "Save to Photos", #selector(saveCurrent))
    private lazy var editItem = makeItem("pencil", "Edit Print", #selector(editCurrent))
    private lazy var deleteItem: UIBarButtonItem = {
        let item = makeItem("trash", "Delete", #selector(deleteCurrentPrompt))
        item.tintColor = .systemRed
        return item
    }()
    private lazy var flipItem = makeItem("arrow.left.and.right.righttriangle.left.righttriangle.right", "Flip",
                                         #selector(flipCurrent))
    private lazy var playItem = makeItem("pause.fill", "Pause", #selector(togglePlay))
    private lazy var loopItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: nil, menu: nil)
        item.accessibilityLabel = NSLocalizedString("Loop", comment: "")
        return item
    }()
    /// The visible alternative to shaking the phone.
    private lazy var developItem = makeItem("wand.and.rays", "Develop faster", #selector(developFaster))

    private func makeItem(_ icon: String, _ label: String, _ action: Selector) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: icon), style: .plain, target: self, action: action)
        item.accessibilityLabel = NSLocalizedString(label, comment: "")
        return item
    }

    /// The buttons are made once and only changed when they differ, so paging through prints
    /// doesn't rebuild the bars each time.
    private func updateToolbar() {
        if toolbarItems == nil {
            let flex = { UIBarButtonItem(systemItem: .flexibleSpace) }
            toolbarItems = [shareItem, flex(), favoriteItem, flex(), saveItem, flex(), editItem, flex(), deleteItem]
        }
        saveItem.image = UIImage(systemName: saveDidSucceed ? "checkmark" : "square.and.arrow.down")
        saveItem.isEnabled = !isSaving && !saveDidSucceed
        let isFavorite = currentEntry?.isFavorite == true
        favoriteItem.image = UIImage(systemName: isFavorite ? "heart.fill" : "heart")
        favoriteItem.tintColor = isFavorite ? .systemPink : nil
        favoriteItem.accessibilityLabel = NSLocalizedString(isFavorite ? "Remove from Favorites" : "Add to Favorites", comment: "")

        var items = [flipItem]
        if currentEntry?.videoFilename != nil {
            loopItem.image = UIImage(systemName: videoState.isLooping ? "repeat" : "1.circle")
            loopItem.menu = makeLoopMenu()
            playItem.image = UIImage(systemName: videoState.isPlaying ? "pause.fill" : "play.fill")
            playItem.accessibilityLabel = NSLocalizedString(videoState.isPlaying ? "Pause" : "Play", comment: "")
            items += [playItem, loopItem]
        } else if development.entryID != nil {
            // A print can't be turned over until it has developed.
            items = [developItem]
        }
        if navigationItem.rightBarButtonItems != items {
            navigationItem.rightBarButtonItems = items
        }
    }

    private func makeLoopMenu() -> UIMenu {
        UIMenu(children: [
            UIAction(title: NSLocalizedString("Loop", comment: ""),
                     image: UIImage(systemName: videoState.isLooping ? "checkmark" : "repeat")) { [weak self] _ in
                self?.videoState.isLooping = true
                self?.videoState.persistLooping()
                self?.updateToolbar()
            },
            UIAction(title: NSLocalizedString("Play Once", comment: ""),
                     image: UIImage(systemName: !videoState.isLooping ? "checkmark" : "1.circle")) { [weak self] _ in
                self?.videoState.isLooping = false
                self?.videoState.persistLooping()
                self?.updateToolbar()
            }
        ])
    }

    // MARK: - Actions

    @objc private func flipCurrent() {
        (pageVC.viewControllers?.first as? ZoomablePageViewController)?.flip()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Same as one shake: six seconds of development.
    @objc private func developFaster() {
        shakeBonus += 6
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @objc private func toggleFavorite() {
        guard let entry = currentEntry else { return }
        entry.isFavorite.toggle()
        library.reload()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateToolbar()
    }

    @objc private func togglePlay() {
        videoState.isPlaying.toggle()
        updateToolbar()
    }

    private func shareCurrent() {
        guard let entry = currentEntry else { return }
        Task {
            let items = await prepareShareItems(for: [entry], videoDirectory: store.videoDirectory)
            presentShareSheet(items: items, sourceItem: toolbarItems?.first)
        }
    }

    private func shareCurrentAsStory() {
        guard let entry = currentEntry else { return }
        presentShareSheet(items: [renderPolaroidStory(entry)], event: .storyShared, sourceItem: toolbarItems?.first)
    }

    @objc private func saveCurrent() {
        guard !isSaving, !saveDidSucceed, let entry = currentEntry else { return }
        Task { await saveToPhotos(entry) }
    }

    @MainActor
    private func saveToPhotos(_ entry: PolaroidEntry) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return }
        isSaving = true; updateToolbar()
        if let filename = entry.videoFilename {
            let src = store.videoDirectory.appendingPathComponent(filename)
            let url = await compositePolaroidVideo(entry, sourceURL: src) ?? src
            try? await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
        } else {
            let image = renderPolaroidFrame(entry)
            try? await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
        }
        isSaving = false; saveDidSucceed = true; updateToolbar()
        ReviewPrompter.requestIfAppropriate()
        try? await Task.sleep(for: .seconds(2))
        saveDidSucceed = false; updateToolbar()
    }

    @objc private func editCurrent() {
        guard let entry = currentEntry else { return }
        let vc = UIHostingController(rootView: EditPolaroidSheet(entry: entry)
            .onDisappear { [weak self] in self?.library.reload() })
        vc.sheetPresentationController?.detents = [.medium(), .large()]
        vc.sheetPresentationController?.prefersGrabberVisible = true
        present(vc, animated: true)
    }

    @objc private func deleteCurrentPrompt() {
        let alert = UIAlertController(title: NSLocalizedString("Delete this photo?", comment: ""),
                                      message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: NSLocalizedString("Delete", comment: ""), style: .destructive) { [weak self] _ in
            self?.deleteCurrentPhoto()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
        present(alert, animated: true)
    }

    private func deleteCurrentPhoto() {
        guard currentIndex < entries.count else { return }
        let removed = entries.remove(at: currentIndex)
        thumbnailStrip.entries = entries
        onDelete?(removed)
        guard !entries.isEmpty else { navigationController?.popViewController(animated: true); return }
        show(min(currentIndex, entries.count - 1))
    }
}

// MARK: - UIPageViewControllerDataSource
extension PolaroidDetailViewController: UIPageViewControllerDataSource {
    func pageViewController(_ pvc: UIPageViewController,
                             viewControllerBefore vc: UIViewController) -> UIViewController? {
        let idx = vc.view.tag
        guard idx > 0 else { return nil }
        return makePage(for: idx - 1)
    }

    func pageViewController(_ pvc: UIPageViewController,
                             viewControllerAfter vc: UIViewController) -> UIViewController? {
        let idx = vc.view.tag
        guard idx < entries.count - 1 else { return nil }
        return makePage(for: idx + 1)
    }
}

// MARK: - UIPageViewControllerDelegate
extension PolaroidDetailViewController: UIPageViewControllerDelegate {
    func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                             previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        guard completed, let current = pvc.viewControllers?.first else { return }
        titleNeedsSettleAnimation = true
        currentIndex = current.view.tag
        videoState.isPlaying = true
    }
}
