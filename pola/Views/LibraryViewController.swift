import Photos
import PhotosUI
import UniformTypeIdentifiers
import SwiftData
import SwiftUI
import UIKit

final class LibraryViewController: UICollectionViewController {

    // MARK: - Dependencies
    var onDetailStateChange: ((Bool) -> Void)?
    var onSelectModeChange: ((Bool) -> Void)?
    var onClose: (() -> Void)?

    private var entries: [PrintRecord] = [] {
        didSet {
            guard isViewLoaded else { return }
            entriesByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            // The last photo on the selected stock was deleted or re-filmed.
            if !categoryNames.contains(selectedCategory) { selectedCategory = "All" }
            if let selectedKind, !kinds.contains(selectedKind) { self.selectedKind = nil }
            applySnapshot(animated: !oldValue.isEmpty, reconfiguring: changedIDs)
            pruneThumbnailsIfNeeded()
            // Select and the options menu only exist when there are photos.
            if entries.isEmpty != oldValue.isEmpty { updateNavigationBarButtons() }
        }
    }
    /// Entries whose cells show something different since the last snapshot.
    private var changedIDs: [UUID] = []

    private func setEntries(_ newEntries: [PrintRecord]) {
        guard newEntries != entries else { return }
        changedIDs = newEntries.filter { entriesByID[$0.id] != $0 }.map(\.id)
        changedIDs.forEach { searchTexts[$0] = nil }
        entries = newEntries
        changedIDs = []
        (navigationController?.topViewController as? PolaroidDetailViewController)?.libraryDidChange(newEntries)
    }

    var store: PhotoStore!
    var premium: PremiumManager!
    var modelContext: ModelContext!
    /// Set last: it fills the grid.
    var library: PrintLibrary! {
        didSet {
            guard library !== oldValue else { return }
            library.onChange = { [weak self] in
                guard let self else { return }
                self.setEntries(self.library.prints)
            }
            library.reload()
            setEntries(library.prints)
        }
    }

    // MARK: - State
    /// Filter-menu value for favourites; stock names are upper-case words, so this can't clash.
    private static let favoritesCategory = "favorites"
    private var selectedCategory = "All"
    private var selectedKind: EntryKind?
    private var sortNewest = true
    // Drag to select: a sideways drag, or a hold then drag, selects every print between where it
    // started and the finger; the grid scrolls only when the finger nears the top or bottom edge.
    private var dragSelectInitialState: Bool?
    private var dragSelectAnchor: Int?
    private var dragSelectOriginal: Set<UUID> = []
    private weak var dragSelectPanGesture: UIPanGestureRecognizer?
    private weak var dragSelectHoldGesture: UILongPressGestureRecognizer?
    private weak var twoFingerSelectGesture: TwoFingerDragGestureRecognizer?
    private weak var activeDragSelectGesture: UIGestureRecognizer?
    private var autoScrollLink: CADisplayLink?
    private var autoScrollLastTimestamp: CFTimeInterval = 0
    private var isSelectMode = false {
        didSet {
            if !isSelectMode { selectedIDs.removeAll() }
            onSelectModeChange?(isSelectMode)
            animateSelectModeChange()
            reconfigureVisible()
        }
    }
    private var selectedIDs: Set<UUID> = [] {
        didSet {
            updateNavigationTitle()
            updateSelectToolbar()
            if isSelectMode { navigationItem.leftBarButtonItem?.title = selectAllTitle }
        }
    }
    private var entriesByID: [UUID: PrintRecord] = [:]
    private var isSaving = false
    private var saveDidSucceed = false
    private var pendingDetailID: UUID?
    private var loadingThumbnailIDs: Set<UUID> = []
    /// Prints whose cell was filled before its thumbnail was ready.
    private var awaitingThumbnailIDs: Set<UUID> = []
    private var didPruneThumbnails = false

    private var columnCount: Int {
        get { UserDefaults.standard.object(forKey: "libraryColumnCount") as? Int ?? 3 }
        set {
            UserDefaults.standard.set(newValue, forKey: "libraryColumnCount")
            updateLayout()
            applySnapshot(animated: false, reconfiguring: shownEntries.map(\.id))
            updateNavigationBarButtons()
        }
    }

    /// Wide windows (iPhone Duo unfolded, Split View) get one extra column so photos don't balloon.
    private var displayedColumnCount: Int {
        traitCollection.horizontalSizeClass == .regular ? columnCount + 1 : columnCount
    }

    private var cellFontScale: CGFloat {
        switch displayedColumnCount { case 1: return 1.3; case 2: return 1; default: return 0.6 }
    }

    /// Longest side of a grid photo in pixels; polaroids are taller than wide, hence the 0.75 ratio.
    private var thumbnailPixelSize: CGFloat {
        let width = view.bounds.width > 0 ? view.bounds.width : 430
        return width / CGFloat(displayedColumnCount) / 0.75 * traitCollection.displayScale
    }

    /// "All" plus the film stocks at least one photo was shot on, in catalogue order.
    /// Frame colors share the stock names, so they're deliberately not counted.
    private var categoryNames: [String] {
        let used = Set(entries.compactMap(\.filterName))
        let favorites = entries.contains(where: \.isFavorite) ? [Self.favoritesCategory] : []
        return ["All"] + favorites + allFilters.map(\.name).filter(used.contains)
    }

    /// Only offered once the library holds more than one kind.
    private var kinds: [EntryKind] {
        let present = EntryKind.allCases.filter { kind in entries.contains(where: kind.matches) }
        return present.count > 1 ? present : []
    }

    private func displayName(ofCategory name: String) -> String {
        switch name {
        case "All": NSLocalizedString("All", comment: "Library filter")
        case Self.favoritesCategory: NSLocalizedString("Favorites", comment: "Library filter")
        default: name
        }
    }

    /// Deleted prints stay in SwiftData for a few seconds so the delete can be undone.
    private var pendingDeletionIDs: Set<UUID> = []
    private var deletionTask: Task<Void, Never>?
    private var undoBanner: UIView?

    private var liveEntries: [PrintRecord] {
        pendingDeletionIDs.isEmpty ? entries : entries.filter { !pendingDeletionIDs.contains($0.id) }
    }

    /// What the grid shows now: `filteredEntries` as of the last snapshot. Filtering reads every
    /// entry, too slow to repeat while scrolling.
    private var shownEntries: [PrintRecord] = []

    private var filteredEntries: [PrintRecord] {
        var result = liveEntries
        if let selectedKind {
            result = result.filter(selectedKind.matches)
        }
        if selectedCategory == Self.favoritesCategory {
            result = result.filter(\.isFavorite)
        } else if selectedCategory != "All" {
            result = result.filter { $0.filterName == selectedCategory }
        }
        // Every word has to match something, so "flarn may" finds May's prints on FLÄRN.
        let words = searchWords
        if !words.isEmpty {
            result = result.filter { entry in
                let text = searchText(for: entry)
                return words.allSatisfy(text.localizedStandardContains)
            }
        }
        return sortNewest ? result : result.reversed()
    }

    private var searchWords: [String] {
        (searchController.searchBar.text ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// What search looks through for each print, built the first time it is needed.
    private var searchTexts: [UUID: String] = [:]

    private func searchText(for entry: PrintRecord) -> String {
        if let text = searchTexts[entry.id] { return text }
        let kind = EntryKind.allCases.first { $0 != .photo && $0.matches(entry) }?.title
        let text = [entry.caption, entry.backText, entry.filterName, entry.lensName, kind,
                    Self.monthTitleFormatter.string(from: entry.timestamp)]
            .compactMap { $0 }
            .joined(separator: "\n")
        searchTexts[entry.id] = text
        return text
    }

    // MARK: - UI
    /// Sections are months ("2026-11") while month headers show, otherwise a single section.
    private var dataSource: UICollectionViewDiffableDataSource<String, UUID>!
    private var layoutHasHeaders = false
    private var layoutHasFilters = false
    /// Width / height of every print by section, from which the layout works out each row's height.
    private var sectionAspects: [[CGFloat]] = []
    private static let filtersKind = "filters"
    private weak var filterBarView: UICollectionViewCell?
    private var monthTitles: [String: String] = [:]
    /// The month of the topmost visible prints, shown beside the item count.
    private var visibleMonthTitle: String?
    private static let singleSection = "all"
    private let searchController = UISearchController(searchResultsController: nil)

    init() { super.init(collectionViewLayout: UICollectionViewFlowLayout()) }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCollectionView()
        setupDataSource()
        setupSearchController()
        setupGestures()
        entriesByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        updateNavigationBar()
        applySnapshot(animated: false)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.collectionView.collectionViewLayout = self.makeLayout()
            self.applySnapshot(animated: false, reconfiguring: self.shownEntries.map(\.id))
        }
    }

    // MARK: - Collection view

    private func setupCollectionView() {
        collectionView.backgroundColor = .systemBackground
        collectionView.allowsMultipleSelection = true
        collectionView.collectionViewLayout = makeLayout()
        collectionView.keyboardDismissMode = .onDrag
        collectionView.prefetchDataSource = self
    }

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        layoutHasHeaders = showsMonthHeaders
        layoutHasFilters = filterChips.count > 1
        let columns = displayedColumnCount
        let hasHeaders = layoutHasHeaders
        let configuration = UICollectionViewCompositionalLayoutConfiguration()
        if layoutHasFilters {
            configuration.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
                elementKind: Self.filtersKind,
                alignment: .top
            )]
        }
        return UICollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            let aspects = self.flatMap { $0.sectionAspects.indices.contains(index) ? $0.sectionAspects[index] : nil } ?? []
            let side: CGFloat = columns == 1 ? 60 : 7
            let group = Self.rows(of: aspects, columns: columns,
                                  width: environment.container.effectiveContentSize.width - side * 2)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: side, bottom: 7, trailing: side)
            if hasHeaders {
                // Inline titles scroll with the prints; the month at the top shows in the navigation header.
                section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(36)),
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )]
            }
            return section
        }, configuration: configuration)
    }

    /// Lays a section out in rows as tall as their tallest print, with the prints standing on a
    /// common baseline, so mixed formats leave no gaps between rows.
    private static func rows(of aspects: [CGFloat], columns: Int, width: CGFloat) -> NSCollectionLayoutGroup {
        let margin: CGFloat = 5
        let columnWidth = max(1, width / CGFloat(columns))
        let printWidth = max(1, columnWidth - margin * 2)
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for start in stride(from: 0, to: aspects.count, by: columns) {
            let heights = aspects[start..<min(start + columns, aspects.count)].map { (printWidth / $0).rounded() }
            let rowHeight = heights.max() ?? 0
            for (column, height) in heights.enumerated() {
                frames.append(CGRect(x: CGFloat(column) * columnWidth + margin, y: y + margin + rowHeight - height,
                                     width: printWidth, height: height))
            }
            y += rowHeight + margin * 2
        }
        let size = NSCollectionLayoutSize(widthDimension: .absolute(max(1, width)), heightDimension: .absolute(max(1, y)))
        return .custom(layoutSize: size) { _ in frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) } }
    }

    /// Month headers organise the full library; a short filtered or searched list reads better without them.
    private var showsMonthHeaders: Bool {
        let isNarrowed = selectedCategory != "All" || selectedKind != nil
            || !(searchController.searchBar.text ?? "").isEmpty
        return !isNarrowed || shownEntries.count >= 12
    }

    private static let monthKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        return formatter
    }()

    private static let monthTitleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMyyyy")
        return formatter
    }()

    private func updateLayout() {
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
            self.collectionView.collectionViewLayout = self.makeLayout()
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Data source

    private func setupDataSource() {
        let cellReg = UICollectionView.CellRegistration<UICollectionViewCell, UUID> { [weak self] cell, _, id in
            self?.configure(cell: cell, forID: id)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { cv, indexPath, id in
            cv.dequeueConfiguredReusableCell(using: cellReg, for: indexPath, item: id)
        }
        let headerReg = UICollectionView.SupplementaryRegistration<MonthHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, indexPath in
            guard let self,
                  let key = self.dataSource.sectionIdentifier(for: indexPath.section) else { return }
            header.title = self.monthTitles[key] ?? ""
        }
        let filtersReg = UICollectionView.SupplementaryRegistration<UICollectionViewCell>(
            elementKind: Self.filtersKind
        ) { [weak self] view, _, _ in
            self?.filterBarView = view
            self?.updateFilterBar()
        }
        dataSource.supplementaryViewProvider = { cv, kind, indexPath in
            kind == Self.filtersKind
                ? cv.dequeueConfiguredReusableSupplementary(using: filtersReg, for: indexPath)
                : cv.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
        }
    }

    // MARK: - Filters

    private static let kindPrefix = "kind-"

    /// Everything, then favorites, kinds and films. One kind combines with favorites or one film.
    private var filterChips: [LibraryFilterChip] {
        let categories = categoryNames
        let isUnfiltered = selectedCategory == "All" && selectedKind == nil
        var chips = [LibraryFilterChip(id: "All", title: displayName(ofCategory: "All"), isOn: isUnfiltered)]
        if categories.contains(Self.favoritesCategory) {
            chips.append(LibraryFilterChip(id: Self.favoritesCategory, title: displayName(ofCategory: Self.favoritesCategory),
                                           icon: "heart.fill", isOn: selectedCategory == Self.favoritesCategory))
        }
        for kind in kinds {
            chips.append(LibraryFilterChip(id: Self.kindPrefix + kind.rawValue, title: kind.title, icon: kind.icon,
                                           isOn: selectedKind == kind))
        }
        for name in categories where name != "All" && name != Self.favoritesCategory {
            chips.append(LibraryFilterChip(id: name, title: name, dot: filmFilter(named: name)?.color,
                                           isOn: selectedCategory == name))
        }
        return chips
    }

    private func updateFilterBar() {
        filterBarView?.contentConfiguration = UIHostingConfiguration {
            LibraryFilterBar(chips: filterChips) { [weak self] id in self?.toggleFilter(id) }
        }
        .margins(.all, 0)
    }

    private func toggleFilter(_ id: String) {
        if id == "All" {
            selectedCategory = "All"
            selectedKind = nil
        } else if id.hasPrefix(Self.kindPrefix) {
            let kind = EntryKind(rawValue: String(id.dropFirst(Self.kindPrefix.count)))
            selectedKind = selectedKind == kind ? nil : kind
        } else {
            selectedCategory = selectedCategory == id ? "All" : id
        }
        applySnapshot()
    }

    // MARK: - Cells

    private func configure(cell: UICollectionViewCell, forID id: UUID) {
        guard let entry = entriesByID[id] else { return }
        let isSelected = selectedIDs.contains(id)
        let selectMode = isSelectMode
        let fontScale = cellFontScale
        let showsDateStamp = premium.isPremium && UserDefaults.standard.bool(forKey: "dateStampEnabled")
        let store = store!
        // Never decode on the main thread here: until the thumbnail is loaded the cell shows
        // the frame around a soft tint of its film.
        let thumbnail = entry.cachedThumbnail(maxPixelSize: thumbnailPixelSize)
        if thumbnail == nil {
            awaitingThumbnailIDs.insert(id)
            loadThumbnail(for: entry)
        } else {
            awaitingThumbnailIDs.remove(id)
        }

        cell.contentConfiguration = UIHostingConfiguration {
            PolaroidPhotoCell(
                image: thumbnail,
                videoURL: entry.videoURL(in: store.videoDirectory),
                isTimelapse: entry.isTimelapse,
                playVideo: entry.isTimelapse,
                developmentProgress: entry.developmentProgress,
                caption: entry.caption,
                backText: entry.backText,
                showMap: entry.showMap,
                coordinate: entry.coordinate,
                timestamp: entry.timestamp,
                filterName: entry.filterName,
                packName: entry.packName,
                packColorHex: entry.packColorHex,
                captionStyle: entry.captionStyle,
                fontScale: fontScale,
                flipsOnDoubleTap: !selectMode,
                onDeveloped: { [weak self] in self?.library.update(id) { $0.developmentProgress = 1.0 } },
                onSingleTap: { [weak self] in
                    guard let self else { return }
                    if self.isSelectMode {
                        self.toggleSelection(id)
                    } else if let entry = self.entriesByID[id] {
                        self.openDetail(for: entry)
                    }
                }
            )
            .id("\(id.uuidString)-\(Int(entry.developmentProgress * 100))")
            .aspectRatio(entry.frameFormat.frameAspect, contentMode: .fit)
            .accessibilityAddTraits(selectMode && isSelected ? .isSelected : [])
            .accessibilityAction(named: Text(selectMode && isSelected ? "Deselect" : "Select")) { [weak self] in
                guard let self else { return }
                if !self.isSelectMode { self.isSelectMode = true }
                self.toggleSelection(id)
            }
            .accessibilityAction(named: Text(entry.isFavorite ? "Remove from Favorites" : "Add to Favorites")) { [weak self] in
                self?.toggleFavorite(entry)
            }
            .accessibilityAction(named: Text("Edit Caption & Notes")) { [weak self] in
                self?.editEntry(entry)
            }
            .accessibilityAction(named: Text("Share")) { [weak self] in
                guard let self else { return }
                Task {
                    let items = await prepareShareItems(for: self.library.entries(for: [entry.id]), videoDirectory: store.videoDirectory)
                    self.presentShareSheet(items: items)
                }
            }
            .accessibilityAction(named: Text("Save to Photos")) { [weak self] in
                Task { await self?.saveToPhotosApp([entry.id]) }
            }
            .accessibilityAction(named: Text("Delete")) { [weak self] in
                self?.deleteEntries(ids: [id])
            }
            // In the photo's corner, clear of the caption and of the date stamp when that is on.
            .overlay(alignment: showsDateStamp ? .bottomLeading : .bottomTrailing) {
                if entry.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10 * max(fontScale, 0.8), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(4)
                        .background(.black.opacity(0.45), in: Circle())
                        .padding(.horizontal, 12)
                        .padding(.bottom, 32 * fontScale + 4)
                        .accessibilityHidden(true)
                }
            }
            // Overlays sit on the print itself, so wide and square frames get them on their corner too.
            .overlay(alignment: .topLeading) {
                if selectMode {
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(isSelected ? 0.15 : 0)
                        SelectionBadge(isSelected: isSelected)
                            .padding(6)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
                }
            }
            .scaleEffect(selectMode && isSelected ? 0.92 : 1)
            .animation(.snappy(duration: 0.2), value: isSelected)
            .animation(.snappy(duration: 0.25), value: selectMode)
            // Cells passing under the navigation bar must not shrink to fit its safe area.
            .ignoresSafeArea()
            // Reconfiguring cells while the grid auto-scrolls must not animate their content.
            .transaction { if selectMode { $0.animation = nil } }
        }
        .margins(.all, 0)
    }

    private func loadThumbnail(for entry: PrintRecord) {
        let id = entry.id
        guard !loadingThumbnailIDs.contains(id) else { return }
        loadingThumbnailIDs.insert(id)
        let pixelSize = thumbnailPixelSize
        Task { [weak self, library] in
            let image = await library?.loadThumbnail(for: id, maxPixelSize: pixelSize)
            guard let self else { return }
            self.loadingThumbnailIDs.remove(id)
            if image != nil { self.thumbnailDidLoad(id) }
        }
    }

    /// Refills the cell directly. Going through a snapshot would diff the whole library for every photo.
    private func thumbnailDidLoad(_ id: UUID) {
        guard awaitingThumbnailIDs.contains(id),
              let indexPath = dataSource.indexPath(for: id),
              let cell = collectionView.cellForItem(at: indexPath) else { return }
        configure(cell: cell, forID: id)
    }

    /// Cells are prepared ahead of scrolling, so a thumbnail can arrive before its cell is on screen.
    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell,
                                 forItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), awaitingThumbnailIDs.contains(id),
              entriesByID[id]?.cachedThumbnail(maxPixelSize: thumbnailPixelSize) != nil else { return }
        configure(cell: cell, forID: id)
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateVisibleMonth()
    }

    private func updateVisibleMonth() {
        guard layoutHasHeaders else { return }
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let section = collectionView.indexPathsForVisibleItems
            .filter { collectionView.layoutAttributesForItem(at: $0).map { $0.frame.maxY > top } ?? false }
            .min()?.section
        let title = section.flatMap { dataSource.sectionIdentifier(for: $0) }.flatMap { monthTitles[$0] }
        guard title != visibleMonthTitle else { return }
        visibleMonthTitle = title
        updateNavigationTitle()
    }

    private func pruneThumbnailsIfNeeded() {
        guard !didPruneThumbnails, !entries.isEmpty else { return }
        didPruneThumbnails = true
        let ids = Set(entries.map(\.id))
        Task.detached(priority: .background) { await ThumbnailCache.prune(keeping: ids) }
    }

    /// `changed` lists the prints already in the grid whose cells must be redrawn.
    private func applySnapshot(animated: Bool = true, reconfiguring changed: [UUID] = []) {
        let filtered = filteredEntries
        shownEntries = filtered
        updateEmptyState()
        updateNavigationTitle()
        var snap = NSDiffableDataSourceSnapshot<String, UUID>()
        let hasHeaders = showsMonthHeaders
        let months = hasHeaders ? Self.months(of: filtered) : []
        let oldAspects = sectionAspects
        sectionAspects = hasHeaders
            ? months.map { $0.entries.map(\.frameFormat.frameAspect) }
            : [filtered.map(\.frameFormat.frameAspect)]
        if hasHeaders != layoutHasHeaders || (filterChips.count > 1) != layoutHasFilters {
            collectionView.setCollectionViewLayout(makeLayout(), animated: false)
        }
        updateFilterBar()
        if layoutHasHeaders {
            for month in months {
                let key = Self.monthKeyFormatter.string(from: month.start)
                if monthTitles[key] == nil { monthTitles[key] = Self.monthTitleFormatter.string(from: month.start) }
                if snap.indexOfSection(key) == nil { snap.appendSections([key]) }
                snap.appendItems(month.entries.map(\.id), toSection: key)
            }
        } else {
            snap.appendSections([Self.singleSection])
            snap.appendItems(filtered.map(\.id))
        }
        let toReconfigure = changed.filter {
            dataSource.indexPath(for: $0) != nil && snap.indexOfItem($0) != nil
        }
        if !toReconfigure.isEmpty { snap.reconfigureItems(toReconfigure) }
        dataSource.apply(snap, animatingDifferences: animated) { [weak self] in
            self?.updateVisibleMonth()
        }
        // Applying the same prints again keeps the old rows, even when a print changed format.
        if sectionAspects != oldAspects, sectionAspects.map(\.count) == oldAspects.map(\.count) {
            UIView.animate(withDuration: animated ? 0.3 : 0) {
                self.collectionView.collectionViewLayout.invalidateLayout()
                self.collectionView.layoutIfNeeded()
            }
        }
    }

    /// Entries are in date order, so each month is one contiguous run.
    private static func months(of entries: [PrintRecord]) -> [(start: Date, entries: [PrintRecord])] {
        var months: [(start: Date, entries: [PrintRecord])] = []
        var current: DateInterval?
        for entry in entries {
            let date = entry.timestamp
            // The interval's end is the first moment of the next month.
            if let current, date >= current.start, date < current.end {
                months[months.count - 1].entries.append(entry)
            } else {
                current = Calendar.current.dateInterval(of: .month, for: date)
                months.append((start: current?.start ?? date, entries: [entry]))
            }
        }
        return months
    }

    private func reconfigureVisible() {
        let ids = collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
        guard !ids.isEmpty else { return }
        var snap = dataSource.snapshot()
        snap.reconfigureItems(ids)
        dataSource.apply(snap, animatingDifferences: false)
    }

    // MARK: - Empty state

    private func updateEmptyState() {
        let filtered = shownEntries
        if liveEntries.isEmpty {
            setBackground(title: NSLocalizedString("No Photos Yet", comment: ""),
                          subtitle: NSLocalizedString("Take your first photo to see it here", comment: ""),
                          showsImport: true)
        } else if filtered.isEmpty {
            let search = searchController.searchBar.text ?? ""
            let query = !search.isEmpty ? search
                : filterChips.filter(\.isOn).map(\.title).joined(separator: ", ")
            setBackground(title: NSLocalizedString("No Results", comment: ""),
                          subtitle: String(format: NSLocalizedString("No photos matching \"%@\"", comment: ""), query))
        } else {
            collectionView.backgroundView = nil
        }
    }

    private func setBackground(title: String, subtitle: String, showsImport: Bool = false) {
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.adjustsFontForContentSizeCategory = true
        let attr = NSMutableAttributedString(string: title + "\n",
                                             attributes: [.font: UIFont.preferredFont(forTextStyle: .headline)])
        attr.append(NSAttributedString(string: subtitle,
                                       attributes: [.font: UIFont.preferredFont(forTextStyle: .subheadline),
                                                    .foregroundColor: UIColor.secondaryLabel]))
        label.attributedText = attr
        guard showsImport else {
            collectionView.backgroundView = label
            return
        }
        var config = UIButton.Configuration.bordered()
        config.title = NSLocalizedString("Import from Photos", comment: "")
        config.image = UIImage(systemName: "photo.badge.plus")
        config.imagePadding = 6
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.importFromPhotos()
        })
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.spacing = 16
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.layoutMarginsGuide.leadingAnchor),
        ])
        collectionView.backgroundView = container
    }

    // MARK: - Import

    /// One photo at a time; the system picker needs no Photos permission.
    private func importFromPhotos() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentImport(_ photo: ImportedPhoto) {
        let view = ImportPhotoView(photo: photo, onFinish: { [weak self] in
            self?.library.reload()
            self?.dismiss(animated: true)
        })
            .environment(PremiumManager.shared)
            .environment(\.modelContext, modelContext)
        let host = UIHostingController(rootView: view)
        host.modalPresentationStyle = .fullScreen
        present(host, animated: true)
    }

    // MARK: - Navigation bar

    private func updateNavigationBar() {
        navigationItem.largeTitleDisplayMode = .never
        updateNavigationTitle()
        updateNavigationBarButtons()
    }

    /// The title view is built once and only its text changes. Replacing `navigationItem.titleView`
    /// on every update makes UIKit schedule another SwiftUI update, which calls back into
    /// `updateUIViewController` and loops forever.
    private let titleView = LibraryTitleView()

    private func updateNavigationTitle() {
        let subtitle: String?
        if entries.isEmpty {
            subtitle = nil
        } else if isSelectMode && !selectedIDs.isEmpty {
            subtitle = selectedIDs.count == 1
                ? NSLocalizedString("1 selected", comment: "")
                : String(format: NSLocalizedString("%d selected", comment: ""), selectedIDs.count)
        } else {
            let count = shownEntries.count
            let items = count == 1
                ? NSLocalizedString("1 item", comment: "")
                : String(format: NSLocalizedString("%d items", comment: ""), count)
            if layoutHasHeaders, let month = visibleMonthTitle {
                subtitle = "\(month) · \(items)"
            } else {
                subtitle = items
            }
        }
        titleView.subtitle = subtitle
        if navigationItem.titleView !== titleView { navigationItem.titleView = titleView }
    }

    private func updateNavigationBarButtons(animated: Bool = false) {
        guard !isSelectMode else {
            let selectAll = UIBarButtonItem(title: selectAllTitle, style: .plain,
                                            target: self, action: #selector(toggleSelectAll))
            navigationItem.setLeftBarButtonItems([selectAll], animated: animated)
            navigationItem.setRightBarButtonItems([
                UIBarButtonItem(title: NSLocalizedString("Cancel", comment: ""), style: .plain,
                                target: self, action: #selector(toggleSelectMode))
            ], animated: animated)
            return
        }
        let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.onClose?() })
        close.accessibilityLabel = NSLocalizedString("Close", comment: "")
        navigationItem.setLeftBarButtonItems([close], animated: animated)

        var items: [UIBarButtonItem] = []
        if !liveEntries.isEmpty {
            // Rebuilt on every open so checkmarks and the film list are never stale.
            let menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.makeOptionsMenu() ?? [])
            }])
            items.append(UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu))
            items.append(UIBarButtonItem(title: NSLocalizedString("Select", comment: ""), style: .plain,
                                         target: self, action: #selector(toggleSelectMode)))
        }
        navigationItem.setRightBarButtonItems(items, animated: animated)
    }

    /// Moves the title between the close button and the middle while the buttons around it change.
    private func animateSelectModeChange() {
        let animated = !UIAccessibility.isReduceMotionEnabled
        if animated { titleView.slideOnNextLayout() }
        crossfadeBarButtons(scaling: animated) {
            updateNavigationBarButtons(animated: true)
            titleView.isCentered = isSelectMode
            updateNavigationTitle()
        }
        updateSelectToolbar()
        navigationController?.setToolbarHidden(!isSelectMode, animated: animated)
    }

    /// iOS 26 morphs bar buttons on its own; before that they just swap, even when animated.
    private func crossfadeBarButtons(scaling: Bool, changes: () -> Void) {
        guard #unavailable(iOS 26), let bar = navigationController?.navigationBar, bar.window != nil else {
            return changes()
        }
        let leaving = barButtons(in: bar).compactMap { button -> UIView? in
            let copy = button.snapshotView(afterScreenUpdates: false)
            copy?.frame = button.convert(button.bounds, to: bar)
            return copy
        }
        changes()
        bar.layoutIfNeeded()
        let arriving = barButtons(in: bar)
        arriving.forEach { $0.alpha = 0 }
        leaving.forEach(bar.addSubview)
        UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
            for view in leaving {
                view.alpha = 0
                if scaling { view.transform = CGAffineTransform(scaleX: 0.7, y: 0.7) }
            }
        } completion: { _ in
            leaving.forEach { $0.removeFromSuperview() }
        }
        // Waits for the title to slide clear of the wider "Select All".
        UIView.animate(withDuration: 0.22, delay: 0.14, options: [.curveEaseOut, .allowUserInteraction]) {
            arriving.forEach { $0.alpha = 1 }
        }
    }

    private func barButtons(in view: UIView) -> [UIView] {
        // UIKit wraps the title in a control too, but the title slides instead of fading.
        if view is UISearchBar || view === titleView { return [] }
        if view is UIControl, !titleView.isDescendant(of: view) { return [view] }
        return view.subviews.flatMap(barButtons(in:))
    }

    private var allShownSelected: Bool {
        !shownEntries.isEmpty && shownEntries.allSatisfy { selectedIDs.contains($0.id) }
    }

    private var selectAllTitle: String {
        NSLocalizedString(allShownSelected ? "Deselect All" : "Select All", comment: "")
    }

    /// Acts on the prints on show, so a filter or search narrows it.
    @objc private func toggleSelectAll() {
        let shown = Set(shownEntries.map(\.id))
        if allShownSelected { selectedIDs.subtract(shown) } else { selectedIDs.formUnion(shown) }
        reconfigureVisible()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func makeOptionsMenu() -> [UIMenuElement] {
        var elements: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: [
                UIAction(title: NSLocalizedString("Import from Photos", comment: ""),
                         image: UIImage(systemName: "photo.badge.plus")) { [weak self] _ in self?.importFromPhotos() }
            ])
        ]

        elements.append(UIMenu(title: NSLocalizedString("Sort", comment: ""),
                               image: UIImage(systemName: "arrow.up.arrow.down"), children: [
            UIAction(title: NSLocalizedString("Newest First", comment: ""), image: UIImage(systemName: "arrow.up"),
                     state: sortNewest ? .on : .off) { [weak self] _ in
                self?.sortNewest = true; self?.applySnapshot()
            },
            UIAction(title: NSLocalizedString("Oldest First", comment: ""), image: UIImage(systemName: "arrow.down"),
                     state: sortNewest ? .off : .on) { [weak self] _ in
                self?.sortNewest = false; self?.applySnapshot()
            },
        ]))

        let col = columnCount
        elements.append(UIMenu(title: NSLocalizedString("Grid", comment: ""),
                               image: UIImage(systemName: "square.grid.2x2"), children: [
            UIAction(title: NSLocalizedString("1 Column", comment: ""), image: UIImage(systemName: "rectangle.grid.1x2"),
                     state: col == 1 ? .on : .off) { [weak self] _ in self?.columnCount = 1 },
            UIAction(title: NSLocalizedString("2 Columns", comment: ""), image: UIImage(systemName: "square.grid.2x2"),
                     state: col == 2 ? .on : .off) { [weak self] _ in self?.columnCount = 2 },
            UIAction(title: NSLocalizedString("3 Columns", comment: ""), image: UIImage(systemName: "square.grid.3x2"),
                     state: col == 3 ? .on : .off) { [weak self] _ in self?.columnCount = 3 },
        ]))

        guard premium.isPremium else {
            elements.append(UIAction(title: NSLocalizedString("Caption Font", comment: ""),
                                     image: UIImage(systemName: "lock.fill")) { [weak self] _ in self?.showPaywall(.feature(.captionStyle)) })
            elements.append(UIAction(title: NSLocalizedString("Font Weight", comment: ""),
                                     image: UIImage(systemName: "lock.fill")) { [weak self] _ in self?.showPaywall(.feature(.captionStyle)) })
            return elements
        }

        let defaults = UserDefaults.standard
        let currentFont = PolaroidFont(rawValue: defaults.string(forKey: "polaroidFont") ?? "") ?? .handwriting
        let currentWeight = PolaroidFontWeight(rawValue: defaults.string(forKey: "polaroidFontWeight") ?? "") ?? .regular

        // Each row previews itself: "Aa" drawn in that font, at the current weight.
        elements.append(UIMenu(title: NSLocalizedString("Caption Font", comment: ""),
                               image: UIImage(systemName: "textformat"),
                               children: PolaroidFont.allCases.map { font in
            UIAction(title: font.displayName,
                     image: Self.fontPreview(font.uiFont(size: 18, weight: currentWeight)),
                     state: font == currentFont ? .on : .off) { [weak self] _ in
                defaults.set(font.rawValue, forKey: "polaroidFont")
                self?.reconfigureVisible()
            }
        }))

        // Handwriting is a single-weight typeface, so weights only apply to the other fonts.
        let weightMenu = UIMenu(title: NSLocalizedString("Font Weight", comment: ""),
                                image: UIImage(systemName: "bold"),
                                children: PolaroidFontWeight.allCases.map { weight in
            UIAction(title: weight.displayName,
                     image: Self.fontPreview(currentFont.uiFont(size: 18, weight: weight)),
                     attributes: currentFont == .handwriting ? .disabled : [],
                     state: weight == currentWeight ? .on : .off) { [weak self] _ in
                defaults.set(weight.rawValue, forKey: "polaroidFontWeight")
                self?.reconfigureVisible()
            }
        })
        if currentFont == .handwriting {
            weightMenu.subtitle = NSLocalizedString("Not available for Handwriting", comment: "")
        }
        elements.append(weightMenu)
        return elements
    }

    private static func fontPreview(_ font: UIFont) -> UIImage {
        let text = NSAttributedString(string: "Aa", attributes: [.font: font])
        let size = text.size()
        return UIGraphicsImageRenderer(size: CGSize(width: ceil(size.width), height: ceil(size.height)))
            .image { _ in text.draw(at: .zero) }
            .withRenderingMode(.alwaysTemplate)
    }

    // MARK: - Select toolbar

    private func updateSelectToolbar() {
        guard isSelectMode else { return }
        func item(_ icon: String, _ label: String, _ action: Selector) -> UIBarButtonItem {
            let item = UIBarButtonItem(image: UIImage(systemName: icon), style: .plain, target: self, action: action)
            item.accessibilityLabel = NSLocalizedString(label, comment: "")
            item.isEnabled = !selectedIDs.isEmpty
            return item
        }
        let share = item("square.and.arrow.up", "Share", #selector(shareSelected))
        let save = item(saveDidSucceed ? "checkmark" : "square.and.arrow.down", "Save to Photos", #selector(saveSelected))
        if isSaving || saveDidSucceed { save.isEnabled = false }
        let print = item(premium.isPremium ? "printer" : "printer.fill", "Print Sheets", #selector(printSheetSelected))
        let delete = item("trash", "Delete", #selector(deleteSelectedPrompt))
        delete.tintColor = .systemRed
        let flex = UIBarButtonItem(systemItem: .flexibleSpace)
        toolbarItems = [share, flex, save, flex, print, flex, delete]
    }

    // MARK: - Search

    private func setupSearchController() {
        searchController.searchResultsUpdater = self
        searchController.obscuresBackgroundDuringPresentation = false
        searchController.searchBar.placeholder = NSLocalizedString("Search captions, films, dates", comment: "")
        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = true
        definesPresentationContext = true
    }

    // MARK: - Pinch / drag-select

    private func setupGestures() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        collectionView.addGestureRecognizer(pinch)

        // Works outside select mode too, and turns it on, like in Mail and Files.
        let twoFingerDrag = TwoFingerDragGestureRecognizer(target: self, action: #selector(handleDragSelect(_:)))
        twoFingerDrag.delegate = self
        collectionView.addGestureRecognizer(twoFingerDrag)
        twoFingerSelectGesture = twoFingerDrag
        collectionView.panGestureRecognizer.maximumNumberOfTouches = 1

        let dragPan = UIPanGestureRecognizer(target: self, action: #selector(handleDragSelect(_:)))
        dragPan.delegate = self
        collectionView.addGestureRecognizer(dragPan)
        dragSelectPanGesture = dragPan

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleDragSelect(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = .greatestFiniteMagnitude
        hold.delegate = self
        collectionView.addGestureRecognizer(hold)
        dragSelectHoldGesture = hold
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        guard gr.state == .ended else { return }
        if gr.scale > 1.4, columnCount > 1 { columnCount -= 1 }
        else if gr.scale < 0.75, columnCount < 3 { columnCount += 1 }
    }

    @objc private func handleDragSelect(_ gr: UIGestureRecognizer) {
        guard isSelectMode || gr === twoFingerSelectGesture else { return }
        switch gr.state {
        case .began:
            guard activeDragSelectGesture == nil,
                  let indexPath = dragSelectStart(of: gr),
                  let id = dataSource.itemIdentifier(for: indexPath),
                  let anchor = dataSource.snapshot().indexOfItem(id) else { return }
            if !isSelectMode { isSelectMode = true }
            activeDragSelectGesture = gr
            dragSelectAnchor = anchor
            dragSelectOriginal = selectedIDs
            dragSelectInitialState = !selectedIDs.contains(id)
            // The finger now selects instead of scrolling. Pausing the pan (rather than turning
            // scrolling off) cancels any scroll in progress without changing how cells get safe areas.
            collectionView.panGestureRecognizer.isEnabled = false
            updateDragSelection()
            startAutoScroll()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()

        case .changed:
            guard gr === activeDragSelectGesture else { return }
            updateDragSelection()

        case .ended, .cancelled, .failed:
            guard gr === activeDragSelectGesture else { return }
            endDragSelection()

        default: break
        }
    }

    /// The print a drag starts from. Two fingers often land on either side of a gap, so when nothing
    /// is between them the print under one of them counts.
    private func dragSelectStart(of gr: UIGestureRecognizer) -> IndexPath? {
        guard let drag = gr as? TwoFingerDragGestureRecognizer else {
            return collectionView.indexPathForItem(at: gr.location(in: collectionView))
        }
        return drag.startPoints(in: collectionView).lazy
            .compactMap { self.collectionView.indexPathForItem(at: $0) }
            .first
    }

    /// Where the drag is now, or nil once a two-finger drag is down to one finger: the point
    /// between the fingers would jump to the one still down and select more prints.
    private func dragSelectLocation(of gr: UIGestureRecognizer) -> CGPoint? {
        if gr === twoFingerSelectGesture, gr.numberOfTouches < 2 { return nil }
        return gr.location(in: collectionView)
    }

    /// Applies the anchor-to-finger range on top of the selection as it was when the drag began,
    /// so moving back un-selects what the drag added and fast drags never skip prints.
    private func updateDragSelection() {
        guard let gr = activeDragSelectGesture, let anchor = dragSelectAnchor,
              let selecting = dragSelectInitialState else { return }
        let snapshot = dataSource.snapshot()
        guard let location = dragSelectLocation(of: gr),
              let indexPath = collectionView.indexPathForItem(at: location),
              let id = dataSource.itemIdentifier(for: indexPath),
              let current = snapshot.indexOfItem(id) else { return }
        let ids = snapshot.itemIdentifiers
        let range = Set(ids[min(anchor, current)...max(anchor, current)])
        let updated = selecting ? dragSelectOriginal.union(range) : dragSelectOriginal.subtracting(range)
        guard updated != selectedIDs else { return }
        let changed = updated.symmetricDifference(selectedIDs)
        selectedIDs = updated
        // Only cells on screen need redrawing; the rest pick up the selection when they appear.
        let visible = Set(collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) })
        let toRedraw = changed.intersection(visible)
        if !toRedraw.isEmpty {
            var snap = snapshot
            snap.reconfigureItems(Array(toRedraw))
            UIView.performWithoutAnimation {
                dataSource.apply(snap, animatingDifferences: false)
            }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func endDragSelection() {
        activeDragSelectGesture = nil
        dragSelectAnchor = nil
        dragSelectInitialState = nil
        dragSelectOriginal = []
        collectionView.panGestureRecognizer.isEnabled = true
        autoScrollLink?.invalidate()
        autoScrollLink = nil
    }

    private func startAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLastTimestamp = 0
        let link = CADisplayLink(target: self, selector: #selector(autoScrollTick(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollLink = link
    }

    /// Scrolls only while the finger is in the outer fifth of the visible grid, faster the
    /// further it is from the centre, up to `maxSpeed` at the edge.
    @objc private func autoScrollTick(_ link: CADisplayLink) {
        guard let gr = activeDragSelectGesture, let location = dragSelectLocation(of: gr) else { return }
        let elapsed = autoScrollLastTimestamp == 0 ? 0 : link.timestamp - autoScrollLastTimestamp
        autoScrollLastTimestamp = link.timestamp

        let insets = collectionView.adjustedContentInset
        let visibleHeight = collectionView.bounds.height - insets.top - insets.bottom
        guard visibleHeight > 0 else { return }
        let fingerY = location.y - collectionView.contentOffset.y - insets.top
        let half = visibleHeight / 2
        let fromCenter = fingerY - half
        let zoneStart = half * 0.6
        guard abs(fromCenter) > zoneStart else { return }

        let progress = min(1, (abs(fromCenter) - zoneStart) / (half - zoneStart))
        let maxSpeed: CGFloat = 1600
        let delta = (fromCenter > 0 ? 1 : -1) * maxSpeed * progress * progress * CGFloat(elapsed)
        let minY = -insets.top
        let maxY = max(minY, collectionView.contentSize.height + insets.bottom - collectionView.bounds.height)
        let newY = min(max(collectionView.contentOffset.y + delta, minY), maxY)
        guard newY != collectionView.contentOffset.y else { return }
        UIView.performWithoutAnimation {
            collectionView.contentOffset.y = newY
            updateDragSelection()
            collectionView.layoutIfNeeded()
        }
    }

    // MARK: - Navigation

    private func openDetail(for entry: PrintRecord) {
        let live = liveEntries
        guard let idx = live.firstIndex(where: { $0.id == entry.id }) else { return }
        let vc = PolaroidDetailViewController()
        vc.entries = live
        vc.onDelete = { [weak self] entry in self?.deleteEntries(ids: [entry.id]) }
        vc.startIndex = idx
        vc.store = store
        vc.library = library

        if #available(iOS 18.0, *) {
            let options = UIViewController.Transition.ZoomOptions()
            options.interactiveDismissShouldBegin = { [weak vc] context in
                vc?.shouldBeginInteractiveDismiss(at: context.location, velocity: context.velocity) ?? true
            }
            vc.preferredTransition = .zoom(options: options) { [weak self] context in
                guard let self,
                      let detailVC = context.zoomedViewController as? PolaroidDetailViewController,
                      let entryID = detailVC.currentEntryID,
                      let indexPath = self.dataSource.indexPath(for: entryID) else { return nil }
                return self.collectionView.cellForItem(at: indexPath)
            }
        }

        vc.onCurrentIndexChange = { [weak self] entryID in
            guard let self,
                  let indexPath = self.dataSource.indexPath(for: entryID) else { return }
            // Coming back to a grid that moved for no reason is disorienting.
            let visible = self.collectionView.bounds.inset(by: self.collectionView.adjustedContentInset)
            if let frame = self.collectionView.layoutAttributesForItem(at: indexPath)?.frame,
               visible.contains(frame) { return }
            self.collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        }

        navigationController?.pushViewController(vc, animated: true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        navigationController?.delegate = self
        // The first prints are in place before there is a layout to read the month from.
        updateVisibleMonth()
        openPendingDetailIfPossible()
    }

    /// Opens a polaroid from outside the library (e.g. a widget tap), waiting until the view is on screen.
    func requestDetail(for id: UUID) {
        pendingDetailID = id
        openPendingDetailIfPossible()
    }

    private func openPendingDetailIfPossible() {
        guard let id = pendingDetailID, view.window != nil,
              let entry = entriesByID[id] else { return }
        pendingDetailID = nil
        if isSelectMode { isSelectMode = false }
        navigationController?.popToRootViewController(animated: false)
        openDetail(for: entry)
    }

    // MARK: - Actions

    @objc private func toggleSelectMode() {
        isSelectMode.toggle()
    }

    private func toggleSelection(_ id: UUID) {
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
        UISelectionFeedbackGenerator().selectionChanged()
        if let indexPath = dataSource.indexPath(for: id),
           let cell = collectionView.cellForItem(at: indexPath) {
            configure(cell: cell, forID: id)
        }
    }

    @objc private func shareSelected() {
        let selected = entries.map(\.id).filter(selectedIDs.contains)
        Task {
            let items = await prepareShareItems(for: library.entries(for: selected), videoDirectory: store.videoDirectory)
            presentShareSheet(items: items)
        }
    }

    @objc private func printSheetSelected() {
        guard premium.isPremium else {
            showPaywall(.feature(.printSheets))
            return
        }
        // From every entry, not just those on show: a search can hide prints that are still selected.
        let selected = (sortNewest ? entries : entries.reversed()).map(\.id).filter(selectedIDs.contains)
        guard !selected.isEmpty, let url = renderPolaroidPrintSheet(library.entries(for: selected)) else { return }
        Analytics.track(.printSheetCreated, ["count": "\(selected.count)"])
        presentShareSheet(items: [url], event: .printSheetCreated)
    }

    @objc private func saveSelected() {
        guard !isSaving, !saveDidSucceed else { return }
        let selected = entries.map(\.id).filter(selectedIDs.contains)
        Task { await saveToPhotosApp(selected) }
    }

    @objc private func deleteSelectedPrompt() {
        let count = selectedIDs.count
        let title = count == 1
            ? NSLocalizedString("Delete 1 photo?", comment: "")
            : String(format: NSLocalizedString("Delete %d photos?", comment: ""), count)
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: NSLocalizedString("Delete", comment: ""), style: .destructive) { [weak self] _ in
            guard let self else { return }
            let ids = self.selectedIDs
            self.selectedIDs.removeAll()
            self.isSelectMode = false
            self.deleteEntries(ids: ids)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
        present(alert, animated: true)
    }

    @MainActor
    private func saveToPhotosApp(_ ids: [UUID]) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return }
        isSaving = true
        updateSelectToolbar()
        var items: [(UIImage?, URL?)] = []
        for entry in library.entries(for: ids) {
            if let filename = entry.videoFilename {
                let src = store.videoDirectory.appendingPathComponent(filename)
                let composited = await compositePolaroidVideo(entry, sourceURL: src) ?? src
                items.append((nil, composited))
            } else {
                items.append((renderPolaroidFrame(entry), nil))
            }
        }
        try? await PHPhotoLibrary.shared().performChanges {
            for (image, videoURL) in items {
                if let videoURL { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: videoURL) }
                else if let image { PHAssetChangeRequest.creationRequestForAsset(from: image) }
            }
        }
        isSaving = false
        saveDidSucceed = true
        updateSelectToolbar()
        ReviewPrompter.requestIfAppropriate()
        try? await Task.sleep(for: .seconds(2))
        saveDidSucceed = false
        updateSelectToolbar()
    }

    /// Hides the prints at once and deletes them for real (with their video files) once the undo
    /// banner expires. The deletion task holds what it needs, so it still runs if the library closes.
    private func deleteEntries(ids: Set<UUID>) {
        commitPendingDeletion()
        let doomed = entries.filter { ids.contains($0.id) }
        guard !doomed.isEmpty else { return }
        pendingDeletionIDs = Set(doomed.map(\.id))
        applySnapshot(animated: true)
        updateNavigationBarButtons()
        showUndoBanner(count: doomed.count)

        let store = store!
        let library = library!
        deletionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoDuration))
            guard !Task.isCancelled else { return }
            Self.permanentlyDelete(doomed, store: store, library: library)
            self?.pendingDeletionIDs.removeAll()
            self?.hideUndoBanner()
        }
    }

    private static let undoDuration: Double = 5

    private static func permanentlyDelete(_ doomed: [PrintRecord], store: PhotoStore, library: PrintLibrary) {
        for entry in doomed {
            if let filename = entry.videoFilename { store.deleteVideo(filename: filename) }
            ThumbnailCache.remove(id: entry.id)
        }
        library.delete(Set(doomed.map(\.id)))
    }

    /// Deletes a batch still waiting on its undo banner straight away.
    private func commitPendingDeletion() {
        guard !pendingDeletionIDs.isEmpty else { return }
        deletionTask?.cancel()
        deletionTask = nil
        let doomed = entries.filter { pendingDeletionIDs.contains($0.id) }
        pendingDeletionIDs.removeAll()
        Self.permanentlyDelete(doomed, store: store, library: library)
        hideUndoBanner()
    }

    @objc private func undoDeletion() {
        deletionTask?.cancel()
        deletionTask = nil
        pendingDeletionIDs.removeAll()
        hideUndoBanner()
        applySnapshot(animated: true)
        updateNavigationBarButtons()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func showUndoBanner(count: Int) {
        hideUndoBanner()
        guard let host = navigationController?.view ?? view else { return }
        let message = count == 1
            ? NSLocalizedString("Print deleted", comment: "")
            : String(format: NSLocalizedString("%d prints deleted", comment: ""), count)

        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0

        var config = UIButton.Configuration.plain()
        config.title = NSLocalizedString("Undo", comment: "")
        config.baseForegroundColor = .systemYellow
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.preferredFont(forTextStyle: .headline)
            return attributes
        }
        let undo = UIButton(configuration: config)
        undo.addTarget(self, action: #selector(undoDeletion), for: .touchUpInside)
        undo.setContentHuggingPriority(.required, for: .horizontal)
        undo.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        let stack = UIStackView(arrangedSubviews: [label, undo])
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false

        let banner = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        banner.layer.cornerRadius = 22
        banner.clipsToBounds = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        banner.contentView.addSubview(stack)
        host.addSubview(banner)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: banner.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: banner.contentView.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: banner.contentView.topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: banner.contentView.bottomAnchor, constant: -2),
            banner.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 16),
            banner.bottomAnchor.constraint(equalTo: host.safeAreaLayoutGuide.bottomAnchor, constant: -60),
        ])
        undoBanner = banner
        banner.alpha = 0
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) { banner.alpha = 1 }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func hideUndoBanner() {
        guard let banner = undoBanner else { return }
        undoBanner = nil
        UIView.animate(withDuration: 0.2, animations: { banner.alpha = 0 }) { _ in banner.removeFromSuperview() }
    }

    private func showPaywall(_ context: PaywallContext) {
        let paywall = PaywallView(context: context, onClose: { [weak self] in
            self?.dismiss(animated: true)
            self?.updateNavigationBarButtons()
            self?.updateSelectToolbar()
        })
        present(UIHostingController(rootView: paywall.environment(PremiumManager.shared)), animated: true)
    }

    // MARK: - Context menu

    override func collectionView(_ collectionView: UICollectionView,
                                  contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                                  point: CGPoint) -> UIContextMenuConfiguration? {
        // In select mode a hold starts a drag selection instead.
        guard !isSelectMode,
              let indexPath = indexPaths.first,
              let id = dataSource.itemIdentifier(for: indexPath),
              let entry = entriesByID[id] else { return nil }

        return UIContextMenuConfiguration(
            identifier: nil,
            previewProvider: nil,
            actionProvider: { [weak self] _ in
                guard let self else { return UIMenu() }
                return UIMenu(children: [
                    UIAction(title: NSLocalizedString(entry.isFavorite ? "Remove from Favorites" : "Add to Favorites", comment: ""),
                             image: UIImage(systemName: entry.isFavorite ? "heart.slash" : "heart")) { [weak self] _ in
                        self?.toggleFavorite(entry)
                    },
                    UIAction(title: NSLocalizedString("Edit Caption & Notes", comment: ""),
                             image: UIImage(systemName: "pencil.and.outline")) { [weak self] _ in
                        self?.editEntry(entry)
                    },
                    UIAction(title: NSLocalizedString("Save to Photos", comment: ""),
                             image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                        Task { await self?.saveToPhotosApp([entry.id]) }
                    },
                    UIAction(title: NSLocalizedString("Share", comment: ""),
                             image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                        guard let self else { return }
                        Task {
                            let items = await prepareShareItems(for: self.library.entries(for: [entry.id]), videoDirectory: self.store.videoDirectory)
                            self.presentShareSheet(items: items)
                        }
                    },
                    UIAction(title: NSLocalizedString("Share as Story", comment: ""),
                             image: UIImage(systemName: "rectangle.portrait.on.rectangle.portrait")) { [weak self] _ in
                        guard let self, let print = self.library.entry(for: entry.id) else { return }
                        self.presentShareSheet(items: [renderPolaroidStory(print)], event: .storyShared)
                    },
                    UIAction(title: NSLocalizedString("Delete", comment: ""),
                             image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                        self?.deleteEntries(ids: [entry.id])
                    }
                ])
            }
        )
    }

    private func toggleFavorite(_ entry: PrintRecord) {
        library.update(entry.id) { $0.isFavorite.toggle() }
    }

    private func editEntry(_ entry: PrintRecord) {
        guard let print = library.entry(for: entry.id) else { return }
        let vc = UIHostingController(rootView: EditPolaroidSheet(entry: print)
            .onDisappear { [weak self] in self?.library.reload() })
        vc.sheetPresentationController?.detents = [.medium(), .large()]
        vc.sheetPresentationController?.prefersGrabberVisible = true
        present(vc, animated: true)
    }
}

// MARK: - PHPickerViewControllerDelegate
extension LibraryViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            guard let data else { return }
            Task { @MainActor in
                guard let photo = await PhotoImporter.load(data) else { return }
                self?.presentImport(photo)
            }
        }
    }
}

// MARK: - UICollectionViewDataSourcePrefetching
extension LibraryViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let pixelSize = thumbnailPixelSize
        for indexPath in indexPaths {
            guard let id = dataSource.itemIdentifier(for: indexPath),
                  let entry = entriesByID[id],
                  entry.cachedThumbnail(maxPixelSize: pixelSize) == nil else { continue }
            loadThumbnail(for: entry)
        }
    }
}

// MARK: - UIGestureRecognizerDelegate
extension LibraryViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gr: UIGestureRecognizer) -> Bool {
        if let drag = gr as? TwoFingerDragGestureRecognizer {
            return !collectionView.isDragging && !drag.isPinching && dragSelectStart(of: drag) != nil
        }
        if gr is UIPinchGestureRecognizer {
            guard let drag = twoFingerSelectGesture, drag.state == .possible, drag.isTrackingTwoFingers else { return true }
            // With no column left to add, pinching in is the system's gesture for closing the library.
            if drag.isPinching, drag.isPinchingIn, columnCount == 3, !isSelectMode {
                drag.giveUp()
                return false
            }
            return drag.isPinching
        }
        guard gr === dragSelectPanGesture || gr === dragSelectHoldGesture else { return true }
        guard isSelectMode,
              collectionView.indexPathForItem(at: gr.location(in: collectionView)) != nil else { return false }
        // A vertical swipe scrolls; a sideways one selects. A hold selects in any direction.
        if let pan = gr as? UIPanGestureRecognizer {
            let velocity = pan.velocity(in: collectionView)
            return abs(velocity.x) > abs(velocity.y)
        }
        return true
    }

    func gestureRecognizer(_ gr: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        let ours: [UIGestureRecognizer?] = [dragSelectPanGesture, dragSelectHoldGesture]
        if gr is TwoFingerDragGestureRecognizer || other is TwoFingerDragGestureRecognizer { return false }
        return ours.contains { $0 === gr || $0 === other }
    }

    /// Makes the sheet wait: iOS closes it on a drag down or a pinch in, which would win over
    /// selecting and over adding a column. A single finger fails the two-finger drag as soon as it
    /// moves, so ordinary drags aren't held up.
    func gestureRecognizer(_ gr: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard gr is TwoFingerDragGestureRecognizer, let view = other.view,
              view !== collectionView, collectionView.isDescendant(of: view) else { return false }
        return other is UIPanGestureRecognizer
            || other.name?.hasPrefix("com.apple.UIKit.ZoomInteractiveDismiss") == true
    }
}

/// A two-finger drag that can tell fingers moving together from a pinch.
private final class TwoFingerDragGestureRecognizer: UIPanGestureRecognizer {
    private var starts: [UITouch: CGPoint] = [:]
    private var current: [UITouch: CGPoint] = [:]

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        minimumNumberOfTouches = 2
        maximumNumberOfTouches = 2
    }

    var isTrackingTwoFingers: Bool { starts.count == 2 }

    /// The fingers' distance from each other has changed more than their midpoint has moved.
    var isPinching: Bool { abs(movement.spread) > movement.travel }
    var isPinchingIn: Bool { movement.spread < 0 }

    private var movement: (spread: CGFloat, travel: CGFloat) {
        let pairs = starts.compactMap { touch, start in current[touch].map { (start: start, now: $0) } }
        guard pairs.count == 2 else { return (0, 0) }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        return (distance(pairs[0].now, pairs[1].now) - distance(pairs[0].start, pairs[1].start),
                distance(middle(pairs[0].now, pairs[1].now), middle(pairs[0].start, pairs[1].start)))
    }

    func giveUp() {
        if state == .possible { state = .failed }
    }

    /// Where the drag began: between the fingers first, then under each of them.
    func startPoints(in view: UIView) -> [CGPoint] {
        let points = starts.values.map { view.convert($0, from: nil) }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        guard points.count == 2 else { return points }
        return [CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)] + points
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        for touch in touches {
            starts[touch] = touch.location(in: nil)
            current[touch] = starts[touch]
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { current[touch] = touch.location(in: nil) }
        if state == .possible, starts.count == 1, let touch = starts.keys.first,
           let start = starts[touch], let now = current[touch], hypot(now.x - start.x, now.y - start.y) > 6 {
            state = .failed
            return
        }
        // Waits instead of failing, or the sheet would follow one of the pinching fingers and close.
        if state == .possible, isPinching { return }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        starts = [:]
        current = [:]
    }
}

// MARK: - UISearchResultsUpdating
extension LibraryViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        applySnapshot()
    }
}

// MARK: - UINavigationControllerDelegate
extension LibraryViewController: UINavigationControllerDelegate {
    func navigationController(_ navigationController: UINavigationController,
                               didShow viewController: UIViewController, animated: Bool) {
        let isDeep = navigationController.viewControllers.count > 1
        // Notify SwiftUI so interactiveDismissDisabled can block the zoom-transition dismiss gesture.
        onDetailStateChange?(isDeep)
        if !isDeep {
            library.reload()
            reconfigureVisible()
        }
    }
}

/// What a print was shot as, for the library's kind filter.
private enum EntryKind: String, CaseIterable {
    case video, timelapse, doubleExposure, photo

    func matches(_ entry: PrintRecord) -> Bool {
        switch self {
        case .photo: entry.videoFilename == nil && !entry.isTimelapse && !entry.isDoubleExposure
        case .video: entry.videoFilename != nil && !entry.isTimelapse
        case .timelapse: entry.isTimelapse
        case .doubleExposure: entry.isDoubleExposure
        }
    }

    var title: String {
        switch self {
        case .photo: NSLocalizedString("Photos", comment: "Library kind filter")
        case .video: NSLocalizedString("Videos", comment: "Library kind filter")
        case .timelapse: NSLocalizedString("Time Lapses", comment: "Library kind filter")
        case .doubleExposure: NSLocalizedString("Double Exposures", comment: "Library kind filter")
        }
    }

    var icon: String {
        switch self {
        case .photo: "photo"
        case .video: "video"
        case .timelapse: "timer"
        case .doubleExposure: "square.on.square"
        }
    }
}

/// "Library" over the item count, beside the close button or, in select mode, in the middle.
private final class LibraryTitleView: UIView {
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let spacing: CGFloat = 1
    /// Where each line was on screen before the bar changed.
    private var slideOrigins: [CGFloat]?

    var subtitle: String? {
        didSet {
            guard subtitle != oldValue else { return }
            subtitleLabel.text = subtitle
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    var isCentered = false {
        didSet { if isCentered != oldValue { setNeedsLayout() } }
    }

    init() {
        titleLabel.text = NSLocalizedString("Library", comment: "")
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .bold),
                                                                         maximumPointSize: 34)
        titleLabel.accessibilityTraits = .header
        subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
        subtitleLabel.textColor = .secondaryLabel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        for label in [titleLabel, subtitleLabel] {
            label.adjustsFontForContentSizeCategory = true
            addSubview(label)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Asks for all the room between the buttons, so the title can sit right beside the first one.
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.layoutFittingExpandedSize.width, height: contentHeight)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        intrinsicContentSize
    }

    private var contentHeight: CGFloat {
        let subtitleHeight = subtitle == nil ? 0 : subtitleLabel.intrinsicContentSize.height + spacing
        return titleLabel.intrinsicContentSize.height + subtitleHeight
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let origins = slideOrigins, window != nil else { return placeLabels() }
        slideOrigins = nil
        let labels = [titleLabel, subtitleLabel]
        UIView.performWithoutAnimation {
            placeLabels()
            for (label, x) in zip(labels, origins) {
                label.transform = CGAffineTransform(translationX: x - slidePosition(of: label), y: 0)
            }
        }
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .overrideInheritedDuration, .overrideInheritedCurve]) {
            labels.forEach { $0.transform = .identity }
        }
    }

    /// Makes the next layout slide each line from where it is now to its new place.
    func slideOnNextLayout() {
        guard window != nil else { return }
        slideOrigins = [titleLabel, subtitleLabel].map(slidePosition(of:))
        setNeedsLayout()
    }

    /// From iOS 26 the bar slides this view itself, so the labels only make up the move inside it.
    private func slidePosition(of label: UILabel) -> CGFloat {
        if #available(iOS 26, *) { return label.center.x }
        return convert(label.center, to: nil).x
    }

    private func placeLabels() {
        var y = (bounds.height - contentHeight) / 2
        for label in [titleLabel, subtitleLabel] {
            let size = label.intrinsicContentSize
            let width = min(size.width, bounds.width)
            // Set through bounds and center, which stay valid while a transform is animating.
            label.bounds.size = CGSize(width: width, height: size.height)
            label.center = CGPoint(x: leadingEdge(forWidth: width) + width / 2, y: y + size.height / 2)
            y += size.height + spacing
        }
    }

    /// Centers on the whole bar, not on the gap between buttons of different widths.
    private func leadingEdge(forWidth width: CGFloat) -> CGFloat {
        guard isCentered else { return 0 }
        let middle = window.map { convert(CGPoint(x: $0.bounds.midX, y: 0), from: $0).x } ?? bounds.midX
        return max(0, min(middle - width / 2, bounds.width - width))
    }
}

/// Sticky "November 2026" header above each month of prints.
private final class MonthHeaderView: UICollectionReusableView {
    private let label = UILabel()

    var title: String {
        get { label.text ?? "" }
        set {
            label.text = newValue
            accessibilityLabel = newValue
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .header
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// The select-mode circle: a dimmed, outlined disc when empty so it shows on white and pale
/// frames as well as on dark photos; the app's yellow with a checkmark when selected.
private struct SelectionBadge: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .yellow)
            } else {
                Circle()
                    .fill(.black.opacity(0.25))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .padding(2)
            }
        }
        .font(.title3)
        .frame(width: 24, height: 24)
        .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
    }
}
