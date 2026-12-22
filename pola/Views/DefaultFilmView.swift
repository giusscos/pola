import SwiftUI

/// Picks the film loaded when the app opens: a page per film, each showing the same photo as a print on it.
/// Swiping only browses; the button below makes the choice.
struct DefaultFilmView: View {
    /// Called with the film's name when someone without Premium wants a locked one.
    var onLocked: (String) -> Void

    /// Stored when no film is loaded.
    static let noFilm = "None"

    @Environment(PremiumManager.self) private var premium
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("defaultFilter") private var defaultFilter = Self.noFilm

    @State private var currentID: String?
    @State private var thumbnails: [String: UIImage] = [:]
    /// Only the pages around the current one, since all of them would take a lot of memory.
    @State private var previews: [String: UIImage] = [:]

    private static let pageIDs = [noFilm] + allFilters.map(\.name)
    private static let accent = Color(red: 1.0, green: 0.8, blue: 0.3)
    private static let reference: UIImage? = UIImage(named: "filter_reference").map {
        $0.preparingThumbnail(of: CGSize(width: 900, height: 900)) ?? $0
    }
    private static let smallReference: UIImage? = reference.map {
        $0.preparingThumbnail(of: CGSize(width: 180, height: 180)) ?? $0
    }

    /// The saved film, or no film if it became locked, just like when the camera opens.
    static func activeFilm(_ saved: String, premium: PremiumManager) -> String {
        guard let film = filmFilter(named: saved), !film.isLocked(for: premium) else { return noFilm }
        return film.name
    }

    static func displayName(_ id: String) -> String {
        id == noFilm ? NSLocalizedString("Original", comment: "") : id
    }

    private var activeID: String { Self.activeFilm(defaultFilter, premium: premium) }
    private var shownID: String { currentID ?? activeID }

    private func isLocked(_ id: String) -> Bool {
        filmFilter(named: id)?.isLocked(for: premium) ?? false
    }

    var body: some View {
        VStack(spacing: 16) {
            pager
            title
            strip
            actionButton
        }
        .padding(.vertical, 16)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Default film")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: shownID)
        .sensoryFeedback(.success, trigger: defaultFilter)
        .onAppear {
            if currentID == nil { currentID = activeID }
        }
        .task {
            guard thumbnails.isEmpty, let reference = Self.smallReference else { return }
            var images: [String: UIImage] = [:]
            for film in allFilters {
                guard let effect = film.effect else { continue }
                images[film.name] = await FilmStockPreviews.renderPrint(effect, from: reference)
            }
            thumbnails = images
        }
        .task(id: shownID) { await renderPreviews(around: shownID) }
    }

    // MARK: - Pages

    private var pager: some View {
        GeometryReader { proxy in
            let aspect = FrameFormat.classic.frameAspect
            // Leaves the neighbors peeking in, so it's clear there is more to swipe to.
            let width = max(1, min(proxy.size.width * 0.72, (proxy.size.height - 32) * aspect))
            let sideScale = reduceMotion ? 1 : 0.9
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 20) {
                    ForEach(Self.pageIDs, id: \.self) { id in
                        page(id)
                            .frame(width: width, height: width / aspect)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                content
                                    .scaleEffect(phase.isIdentity ? 1 : sideScale)
                                    .opacity(phase.isIdentity ? 1 : 0.5)
                            }
                    }
                }
                .scrollTargetLayout()
                .frame(height: proxy.size.height)
            }
            .contentMargins(.horizontal, max(0, (proxy.size.width - width) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $currentID, anchor: .center)
        }
        .frame(minHeight: 180)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.displayName(shownID)))
        .accessibilityValue(Text(LocalizedStringKey(isLocked(shownID) ? "Locked" : "")))
        .accessibilityAdjustableAction { direction in
            step(direction == .increment ? 1 : -1)
        }
    }

    private func page(_ id: String) -> some View {
        PolaroidPhotoCell(image: id == Self.noFilm ? Self.reference : previews[id] ?? thumbnails[id],
                          flipsOnDoubleTap: false)
            .allowsHitTesting(false)
    }

    private var title: some View {
        VStack(spacing: 4) {
            Text(verbatim: Self.displayName(shownID))
                .font(.title2.width(.expanded).weight(.bold))
                .contentTransition(.opacity)
            // Pack names are product names and stay in English, like the film names.
            Text(verbatim: packName(of: shownID) ?? " ")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .animation(.easeOut(duration: 0.15), value: shownID)
        .accessibilityHidden(true)
    }

    private func packName(of id: String) -> String? {
        if filmFilters.contains(where: { $0.name == id }) { return "Classic Film" }
        if instantFilters.contains(where: { $0.name == id }) { return "Instant Film" }
        if weirdFilters.contains(where: { $0.name == id }) { return "Weird Film" }
        return nil
    }

    private func step(_ offset: Int) {
        guard let index = Self.pageIDs.firstIndex(of: shownID),
              Self.pageIDs.indices.contains(index + offset) else { return }
        show(Self.pageIDs[index + offset])
    }

    private func show(_ id: String) {
        withAnimation(reduceMotion ? nil : .snappy) { currentID = id }
    }

    // MARK: - Thumbnails

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.pageIDs, id: \.self) { id in
                        thumbnail(id).id(id)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
            .onAppear { proxy.scrollTo(activeID, anchor: .center) }
            .onChange(of: shownID) { _, id in
                withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func thumbnail(_ id: String) -> some View {
        let isShown = id == shownID
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { show(id) } label: {
            Color(.tertiarySystemFill)
                .overlay {
                    if let image = id == Self.noFilm ? Self.smallReference : thumbnails[id] {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(shape)
                .overlay { shape.strokeBorder(Color(.label), lineWidth: isShown ? 2 : 0) }
                .overlay(alignment: .topTrailing) {
                    if id == activeID {
                        badge("checkmark", foreground: .black, background: Self.accent)
                    } else if isLocked(id) {
                        badge("lock.fill", foreground: .white, background: .black.opacity(0.6))
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: Self.displayName(id)))
        .accessibilityValue(Text(LocalizedStringKey(id == activeID ? "Default film" : isLocked(id) ? "Locked" : "")))
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    private func badge(_ systemImage: String, foreground: Color, background: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(foreground)
            .frame(width: 18, height: 18)
            .background(background, in: Circle())
            .padding(3)
    }

    // MARK: - Choosing

    private var actionButton: some View {
        let id = shownID
        let isActive = id == activeID
        let locked = isLocked(id)
        return Button {
            if locked { onLocked(id) } else { defaultFilter = id }
        } label: {
            HStack(spacing: 8) {
                if isActive || locked {
                    Image(systemName: isActive ? "checkmark" : "lock.fill")
                }
                Text(LocalizedStringKey(isActive ? "Default film" : locked ? "Unlock Premium" : "Use as Default"))
            }
            .font(.headline)
            .foregroundStyle(isActive ? Color(.secondaryLabel) : .black)
            .frame(maxWidth: 520, minHeight: 54)
            .background(isActive ? Color(.tertiarySystemFill) : Self.accent,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isActive)
        .padding(.horizontal, 20)
        .animation(.easeOut(duration: 0.15), value: id)
    }

    // MARK: - Rendering

    private func renderPreviews(around id: String) async {
        guard let reference = Self.reference, let index = Self.pageIDs.firstIndex(of: id) else { return }
        let nearby = [0, 1, -1, 2, -2].map { index + $0 }
            .filter(Self.pageIDs.indices.contains)
            .map { Self.pageIDs[$0] }
        previews = previews.filter { nearby.contains($0.key) }
        for name in nearby where previews[name] == nil {
            guard let film = filmFilter(named: name)?.effect else { continue }
            let image = await FilmStockPreviews.renderPrint(film, from: reference)
            guard !Task.isCancelled else { return }
            previews[name] = image
        }
    }
}

#Preview {
    NavigationStack { DefaultFilmView(onLocked: { _ in }) }
        .environment(PremiumManager.shared)
}
