import SwiftData
import SwiftUI

struct LibraryView: UIViewControllerRepresentable {
    @Environment(PhotoStore.self) private var store
    @Environment(\.modelContext) private var modelContext
    @Environment(PremiumManager.self) private var premium
    @Environment(PrintLibrary.self) private var library
    @Binding var isDetailOpen: Bool
    @Binding var isSelectMode: Bool
    @Binding var openEntryID: UUID?
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let vc = LibraryViewController()
        vc.store = store
        vc.premium = premium
        vc.modelContext = modelContext
        vc.onClose = onClose
        vc.library = library
        let coordinator = context.coordinator
        vc.onDetailStateChange = { [weak coordinator] isOpen in
            coordinator?.isDetailOpen = isOpen
        }
        vc.onSelectModeChange = { [weak coordinator] isSelect in
            coordinator?.isSelectMode = isSelect
        }
        let nav = UINavigationController(rootViewController: vc)
        coordinator.libraryVC = vc
        return nav
    }

    func updateUIViewController(_ nav: UINavigationController, context: Context) {
        guard let vc = context.coordinator.libraryVC else { return }
        vc.store = store
        vc.premium = premium
        vc.modelContext = modelContext
        guard let deepLinkID = openEntryID else { return }
        // SwiftUI calls this from inside a UIKit layout pass that UIKit observation-tracks (iOS 26+).
        // Changing the library's views inside that pass invalidates it again, which hangs the
        // app or makes SwiftUI abort the presentation, so do it right after.
        DispatchQueue.main.async {
            vc.requestDetail(for: deepLinkID)
            openEntryID = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(isDetailOpen: $isDetailOpen, isSelectMode: $isSelectMode) }

    final class Coordinator {
        weak var libraryVC: LibraryViewController?
        private var detailBinding: Binding<Bool>
        private var selectBinding: Binding<Bool>

        var isDetailOpen: Bool = false {
            didSet { detailBinding.wrappedValue = isDetailOpen }
        }

        var isSelectMode: Bool = false {
            didSet { selectBinding.wrappedValue = isSelectMode }
        }

        init(isDetailOpen: Binding<Bool>, isSelectMode: Binding<Bool>) {
            self.detailBinding = isDetailOpen
            self.selectBinding = isSelectMode
        }
    }
}
