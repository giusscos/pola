import CoreLocation
import UIKit

/// Everything the library shows about a print except the photo itself. Reading a `PolaroidEntry`
/// always loads its full-size photo into memory, so lists use these and only fetch the entry of a
/// print that is opened, edited or exported.
nonisolated struct PrintRecord: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    var caption = ""
    var captionFontRaw: String?
    var captionWeightRaw: String?
    var captionScale: Double = 1
    var backText = ""
    var showMap = true
    var latitude: Double?
    var longitude: Double?
    var videoFilename: String?
    var isTimelapse = false
    var isDoubleExposure = false
    var developmentProgress: Double = 0
    var filterName: String?
    var lensName: String?
    var packName: String?
    var packColorHex: String?
    var frameFormatRaw = ""
    var isFavorite = false

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    func videoURL(in directory: URL) -> URL? {
        videoFilename.map { directory.appendingPathComponent($0) }
    }

    /// The thumbnail if it is already in memory; never touches the disk or the photo.
    func cachedThumbnail(maxPixelSize: CGFloat) -> UIImage? {
        ThumbnailCache.memoryImage(id: id, bucket: ThumbnailCache.bucket(for: maxPixelSize))
    }

    /// The most recent thumbnail made for this print, whatever its size, if one is still in memory.
    var latestThumbnail: UIImage? {
        ThumbnailCache.latestImage(id: id)
    }
}

extension PrintRecord {
    var frameFormat: FrameFormat { FrameFormat(rawValue: frameFormatRaw) ?? .classic }

    var captionStyle: CaptionStyle {
        CaptionStyle(font: captionFontRaw.flatMap(PolaroidFont.init), weight: captionWeightRaw.flatMap(PolaroidFontWeight.init),
                     scale: captionScale)
    }
}

nonisolated extension PrintRecord {
    init(_ entry: PolaroidEntry) {
        self.init(id: entry.id, timestamp: entry.timestamp, caption: entry.caption,
                  captionFontRaw: entry.captionFontRaw, captionWeightRaw: entry.captionWeightRaw,
                  captionScale: entry.captionScale, backText: entry.backText, showMap: entry.showMap,
                  latitude: entry.latitude, longitude: entry.longitude, videoFilename: entry.videoFilename,
                  isTimelapse: entry.isTimelapse, isDoubleExposure: entry.isDoubleExposure,
                  developmentProgress: entry.developmentProgress, filterName: entry.filterName,
                  lensName: entry.lensName, packName: entry.packName, packColorHex: entry.packColorHex,
                  frameFormatRaw: entry.frameFormatRaw, isFavorite: entry.isFavorite)
    }

    /// The columns to read for `init(row:)`: all but `imageData`.
    static let columns = [
        "id", "timestamp", "caption", "captionFontRaw", "captionWeightRaw", "captionScale", "backText", "showMap",
        "latitude", "longitude", "videoFilename", "isTimelapse", "isDoubleExposure", "developmentProgress",
        "filterName", "lensName", "packName", "packColorHex", "frameFormatRaw", "isFavorite",
    ]

    init?(row: NSDictionary) {
        guard let id = row["id"] as? UUID, let timestamp = row["timestamp"] as? Date else { return nil }
        self.init(id: id, timestamp: timestamp,
                  caption: row["caption"] as? String ?? "",
                  captionFontRaw: row["captionFontRaw"] as? String,
                  captionWeightRaw: row["captionWeightRaw"] as? String,
                  captionScale: row["captionScale"] as? Double ?? 1,
                  backText: row["backText"] as? String ?? "",
                  showMap: row["showMap"] as? Bool ?? true,
                  latitude: row["latitude"] as? Double,
                  longitude: row["longitude"] as? Double,
                  videoFilename: row["videoFilename"] as? String,
                  isTimelapse: row["isTimelapse"] as? Bool ?? false,
                  isDoubleExposure: row["isDoubleExposure"] as? Bool ?? false,
                  developmentProgress: row["developmentProgress"] as? Double ?? 0,
                  filterName: row["filterName"] as? String,
                  lensName: row["lensName"] as? String,
                  packName: row["packName"] as? String,
                  packColorHex: row["packColorHex"] as? String,
                  frameFormatRaw: row["frameFormatRaw"] as? String ?? "",
                  isFavorite: row["isFavorite"] as? Bool ?? false)
    }
}
