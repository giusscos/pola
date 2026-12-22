#if DEBUG
import OSLog
import UIKit

/// Debug builds only. Launch with `-FilmStockSnapshots YES` to render `filter_reference` through
/// every film stock into Documents/FilmStockSnapshots (to judge looks by eye) and to time a 12 MP
/// render of each stock (median of three after a warm-up), written to timings.txt and the log.
nonisolated enum FilmStockSnapshots {
    private static let logger = Logger(subsystem: "com.giusscos.pola", category: "FilmStockSnapshots")

    @MainActor
    static func runIfRequested() {
        if UserDefaults.standard.bool(forKey: "ViewfinderSnapshots"), let reference = UIImage(named: "filter_reference") {
            let stocks = allFilters.compactMap { filter in filter.effect.map { (name: filter.name, effect: $0) } }
            Task.detached(priority: .userInitiated) { await compareViewfinder(stocks: stocks, reference: reference) }
        }
        guard UserDefaults.standard.bool(forKey: "FilmStockSnapshots"),
              let reference = UIImage(named: "filter_reference") else { return }
        let stocks = allFilters.compactMap { filter in filter.effect.map { (name: filter.name, effect: $0) } }
        Task.detached(priority: .userInitiated) {
            await run(stocks: stocks, reference: reference)
        }
    }

    /// `-ViewfinderSnapshots YES`: every film and lens as a 12 MP print shown at viewfinder size (left)
    /// next to the live viewfinder (right), in Documents/ViewfinderSnapshots, with how far apart they are.
    @concurrent
    private static func compareViewfinder(stocks: [(name: String, effect: FilmFilterEffect)], reference: UIImage) async {
        let folder = URL.documentsDirectory.appending(path: "ViewfinderSnapshots")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let context = FilmPipeline.context
        let photoSize = CGSize(width: 3024, height: 4032), size = CGSize(width: 810, height: 1080)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func redraw(_ image: UIImage, _ size: CGSize) -> UIImage {
            UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        }
        let photo = redraw(reference, photoSize)
        guard let upright = CIImage(image: photo) else { return }

        var looks = stocks.map { (name: $0.name, look: ViewfinderLook(film: $0.effect)) }
        looks += Lens.allCases.map { (name: $0.name, look: ViewfinderLook(lens: $0)) }
        var report = "Mean difference between print and viewfinder, 0-255 per channel (red, green, blue)\n"
        // The two ways a photo is stored: from the back camera, and mirrored from the front one.
        for (side, orientation, display) in [("back", CGImagePropertyOrientation.right, UIImage.Orientation.right),
                                             ("front", .leftMirrored, .leftMirrored)] {
            let stored = upright.oriented(orientation.inverse)
            guard let pixels = context.createCGImage(stored, from: stored.extent) else { return }
            let capture = UIImage(cgImage: pixels, scale: 1, orientation: display)
            for (name, look) in looks {
                let printed = redraw(FilmPipeline.apply(to: capture, film: look.film, lens: look.lens), size)
                let developed = FilmViewfinderRenderer.develop(upright, look: look, firstExposure: nil, size: size,
                                                               photoOrientation: orientation)
                guard let liveImage = context.createCGImage(developed, from: CGRect(origin: .zero, size: size)),
                      let printedImage = CIImage(image: printed) else { continue }
                let difference = CIImage(cgImage: liveImage).applyingFilter("CIDifferenceBlendMode", parameters: [
                    kCIInputBackgroundImageKey: printedImage,
                ]).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: CGRect(origin: .zero, size: size))])
                var average = [UInt8](repeating: 0, count: 4)
                context.render(difference, toBitmap: &average, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                report += "\(side) \(name): \(average[0]) \(average[1]) \(average[2])\n"
                let pair = UIGraphicsImageRenderer(size: CGSize(width: size.width * 2, height: size.height), format: format).image { _ in
                    printed.draw(at: .zero)
                    UIImage(cgImage: liveImage).draw(at: CGPoint(x: size.width, y: 0))
                }
                try? pair.jpegData(compressionQuality: 0.85)?.write(to: folder.appending(path: "\(side)-\(name).jpg"))
            }
        }
        try? report.write(to: folder.appending(path: "report.txt"), atomically: true, encoding: .utf8)
        logger.info("Viewfinder snapshots written to \(folder.path, privacy: .public)")
    }

    @concurrent
    private static func run(stocks: [(name: String, effect: FilmFilterEffect)], reference: UIImage) async {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let folder = documents.appendingPathComponent("FilmStockSnapshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for stock in stocks {
            let look = FilmPipeline.apply(to: reference, film: stock.effect, lens: nil)
            try? look.jpegData(compressionQuality: 0.9)?.write(to: folder.appendingPathComponent("\(stock.name).jpg"))
        }

        // The camera's 12 MP, 4:3 portrait.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let fullSize = UIGraphicsImageRenderer(size: CGSize(width: 3024, height: 4032), format: format).image { _ in
            reference.draw(in: CGRect(x: 0, y: 0, width: 3024, height: 4032))
        }
        var report = "Film stock render time, 3024 x 4032, median of 3 after one warm-up\n"
        for stock in stocks {
            _ = FilmPipeline.apply(to: fullSize, film: stock.effect, lens: nil)
            var times: [Double] = []
            for _ in 0..<3 {
                let start = ContinuousClock.now
                _ = FilmPipeline.apply(to: fullSize, film: stock.effect, lens: nil)
                let elapsed = ContinuousClock.now - start
                times.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            }
            let median = times.sorted()[1]
            let line = "\(stock.name): \(String(format: "%.0f", median)) ms"
            logger.info("\(line, privacy: .public)")
            report += line + "\n"
        }
        try? report.write(to: folder.appendingPathComponent("timings.txt"), atomically: true, encoding: .utf8)
        logger.info("Film stock snapshots written to \(folder.path, privacy: .public)")
    }
}
#endif
