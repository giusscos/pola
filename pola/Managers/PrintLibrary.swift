import CoreData
import SwiftData
import SwiftUI

/// Every print, newest first, without the photos. SwiftData can't leave the photos out: reading
/// 1,500 prints through it takes over a second and 800 MB. So the list comes from the same database
/// through Core Data, which takes a few milliseconds, and is simply read again after every change.
@Observable
final class PrintLibrary {
    private(set) var prints: [PrintRecord] = []

    /// Called when a print was added, removed or edited, here or on another device.
    @ObservationIgnored var onChange: (() -> Void)?

    private let context: ModelContext
    @ObservationIgnored private var reader: NSManagedObjectContext?
    @ObservationIgnored private var hasLoaded = false

    init(context: ModelContext) {
        self.context = context
        observeChanges()
    }

    // MARK: - Reading

    /// Saves what is still waiting for SwiftData's autosave, then reads the list.
    func reload() {
        hasLoaded = true
        if context.hasChanges { try? context.save() }
        let latest = readRecords() ?? readRecordsThroughSwiftData()
        guard latest != prints else { return }
        prints = latest
        onChange?()
    }

    /// The full print, photo included. Let go of it when done; each holds megabytes.
    func entry(for id: UUID) -> PolaroidEntry? {
        Self.fetchEntry(id, in: context)
    }

    /// The prints one at a time, so an export never holds more than one photo.
    func entries(for ids: [UUID]) -> some Sequence<PolaroidEntry> {
        ids.lazy.compactMap { self.entry(for: $0) }
    }

    /// From memory, the disk cache or the photo, whichever comes first; all off the main actor.
    func loadThumbnail(for id: UUID, maxPixelSize: CGFloat) async -> UIImage? {
        let bucket = ThumbnailCache.bucket(for: maxPixelSize)
        if let cached = ThumbnailCache.memoryImage(id: id, bucket: bucket) { return cached }
        if let cached = await ThumbnailCache.diskImageInBackground(id: id, bucket: bucket) { return cached }
        return await Self.makeThumbnail(for: id, bucket: bucket, in: context.container)
    }

    @concurrent
    nonisolated private static func makeThumbnail(for id: UUID, bucket: Int, in container: ModelContainer) async -> UIImage? {
        guard let data = photoData(for: id, in: container) else { return nil }
        return ThumbnailCache.makeThumbnail(from: data, id: id, bucket: bucket)
    }

    /// Safe on any thread: reads through a context of its own.
    nonisolated static func photoData(for id: UUID, in container: ModelContainer) -> Data? {
        fetchEntry(id, in: ModelContext(container))?.imageData
    }

    nonisolated private static func fetchEntry(_ id: UUID, in context: ModelContext) -> PolaroidEntry? {
        var descriptor = FetchDescriptor<PolaroidEntry>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    private func readRecords() -> [PrintRecord]? {
        guard let reader = reader ?? openReader() else { return nil }
        self.reader = reader
        let request = NSFetchRequest<NSDictionary>(entityName: String(describing: PolaroidEntry.self))
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = PrintRecord.columns
        request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
        return (try? reader.fetch(request))?.compactMap(PrintRecord.init(row:))
    }

    /// A second, read-only connection to SwiftData's own database.
    private func openReader() -> NSManagedObjectContext? {
        guard let url = context.container.configurations.first?.url,
              let model = NSManagedObjectModel.makeManagedObjectModel(for: [PolaroidEntry.self]) else { return nil }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let options: [AnyHashable: Any] = [NSReadOnlyPersistentStoreOption: true, NSPersistentHistoryTrackingKey: true]
        guard (try? coordinator.addPersistentStore(type: .sqlite, at: url, options: options)) != nil else { return nil }
        let reader = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        reader.persistentStoreCoordinator = coordinator
        return reader
    }

    /// Slow, but keeps the library working should the database refuse a second connection.
    private func readRecordsThroughSwiftData() -> [PrintRecord] {
        var records: [PrintRecord] = []
        while true {
            var descriptor = FetchDescriptor<PolaroidEntry>(sortBy: [SortDescriptor(\.timestamp, order: .reverse)])
            descriptor.fetchOffset = records.count
            descriptor.fetchLimit = 50
            let batch = autoreleasepool { ((try? ModelContext(context.container).fetch(descriptor)) ?? []).map(PrintRecord.init) }
            records += batch
            if batch.count < 50 { return records }
        }
    }

    // MARK: - Changing

    /// Changes one print and saves it.
    func update(_ id: UUID, _ change: (PolaroidEntry) -> Void) {
        guard let entry = entry(for: id) else { return }
        change(entry)
        reload()
    }

    func delete(_ ids: Set<UUID>) {
        for (index, id) in ids.enumerated() {
            if let entry = entry(for: id) { context.delete(entry) }
            // Deleted prints keep their photo in memory until they are saved.
            if index % 25 == 24 { try? context.save() }
        }
        reload()
    }

    private func observeChanges() {
        let center = NotificationCenter.default
        Task { [weak self] in
            for await _ in center.notifications(named: ModelContext.didSave).map({ _ in }) {
                self?.reloadIfNeeded()
            }
        }
        Task { [weak self] in
            // SwiftData syncs through this container, which reports when prints arrive from iCloud.
            let imports = center.notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
                .map { note -> Bool in
                    let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                        as? NSPersistentCloudKitContainer.Event
                    return event?.type == .import && event?.endDate != nil
                }
            for await isFinished in imports where isFinished {
                self?.reloadIfNeeded()
            }
        }
    }

    /// Until the library is opened there is no list to keep current.
    private func reloadIfNeeded() {
        if hasLoaded { reload() }
    }
}
