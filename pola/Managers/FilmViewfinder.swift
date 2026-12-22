import AVFoundation
import CoreImage
import Metal
import Observation
import QuartzCore
import UIKit
import os

/// What the viewfinder is developing live. `nil` in its place means a plain camera preview.
nonisolated struct ViewfinderLook: Equatable {
    var film: FilmFilterEffect?
    var lens: Lens?
    /// Double exposures are developed after blending, so the live view blends first too.
    var isDoubleExposure = false
    var balance: Double = 0
    /// Reduce Motion: grain and glitches hold still.
    var isStill = false
}

/// Runs the viewfinder through the same film and lens chain as the print, so what is framed is
/// what comes out. The plain preview layer stays underneath, and the camera screen falls back to
/// its colour hints whenever `isShowingFilm` is false.
@Observable
final class FilmViewfinder {
    /// The live film layer should be on screen; it may still be waiting for its first frame.
    private(set) var isActive = false
    /// A developed frame has reached the screen.
    private(set) var isShowingFilm = false

    @ObservationIgnored let renderer = FilmViewfinderRenderer()
    /// Called when frames should start or stop flowing.
    @ObservationIgnored var onActiveChange: ((Bool) -> Void)?
    @ObservationIgnored private var look: ViewfinderLook?
    @ObservationIgnored private var attachedLayer: CAMetalLayer?
    @ObservationIgnored private var firstExposureTask: Task<Void, Never>?
    /// This phone couldn't keep up with the current film and lens; hints until another is picked.
    @ObservationIgnored private var gaveUp = false

    init() {
        renderer.onFirstFrame = { [weak self] layer in
            Task { @MainActor in
                guard let self, self.isActive, layer === self.attachedLayer else { return }
                self.isShowingFilm = true
            }
        }
        renderer.onGiveUp = { [weak self] in
            Task { @MainActor in
                self?.gaveUp = true
                self?.refresh()
            }
        }
    }

    func setLook(_ newLook: ViewfinderLook?) {
        guard newLook != look else { return }
        if newLook?.film != look?.film || newLook?.lens != look?.lens { gaveUp = false }
        look = newLook
        refresh()
    }

    /// The first half of a double exposure, shown blended with the live image.
    func setFirstExposure(_ image: UIImage?) {
        firstExposureTask?.cancel()
        guard let image else {
            renderer.setFirstExposure(nil)
            return
        }
        firstExposureTask = Task {
            // A 12 MP photo would be scaled down again for every frame.
            let scale = 1080 / max(min(image.size.width, image.size.height), 1)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let small = await image.byPreparingThumbnail(ofSize: size) ?? image
            guard !Task.isCancelled else { return }
            renderer.setFirstExposure(small)
        }
    }

    func attach(_ layer: CAMetalLayer) {
        attachedLayer = layer
        renderer.attach(layer)
    }

    func detach(_ layer: CAMetalLayer) {
        guard layer === attachedLayer else { return }
        attachedLayer = nil
        renderer.attach(nil)
    }

    private func refresh() {
        let active = look != nil && !gaveUp && renderer.isSupported
        renderer.setLook(active ? look : nil)
        guard active != isActive else { return }
        isActive = active
        if !active { isShowingFilm = false }
        onActiveChange?(active)
        #if targetEnvironment(simulator)
        runSimulatorFeed(active)
        #endif
    }

    #if targetEnvironment(simulator)
    @ObservationIgnored private var feedTask: Task<Void, Never>?

    /// No camera here, so the still in the viewfinder is developed over and over instead.
    private func runSimulatorFeed(_ active: Bool) {
        feedTask?.cancel()
        guard active else { return }
        feedTask = Task { [renderer] in
            while !Task.isCancelled {
                if UIApplication.shared.applicationState == .active, let still = SimulatorFeed.shared.current {
                    renderer.renderStill(still)
                }
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
    }
    #endif
}

/// Picks the live view's resolution from how long frames take, and gives up when even the smallest
/// is too slow. Judged on a window of frames so a single hiccup doesn't change anything.
nonisolated struct ViewfinderQuality {
    static let shortSides: [CGFloat] = [1080, 810, 540]
    enum Verdict { case keep, stepDown, giveUp }

    private(set) var level = 0
    private var framesToSkip = 10
    private var times: [Double] = []

    var shortSide: CGFloat { Self.shortSides[level] }

    /// A new look compiles its shaders on the first frames, which says nothing about its speed.
    mutating func reset() {
        self = ViewfinderQuality()
    }

    mutating func record(seconds: Double, thermalState: ProcessInfo.ThermalState) -> Verdict {
        if framesToSkip > 0 {
            framesToSkip -= 1
            return .keep
        }
        times.append(seconds)
        guard times.count >= 30 else { return .keep }
        let average = times.reduce(0, +) / Double(times.count)
        times.removeAll(keepingCapacity: true)
        let isSmallest = level == Self.shortSides.count - 1
        if thermalState == .critical || (isSmallest && average > 0.05) { return .giveUp }
        // 30 fps leaves 33 ms a frame, shared with the camera and the rest of the screen.
        guard !isSmallest, average > 0.022 || thermalState == .serious else { return .keep }
        level += 1
        framesToSkip = 10
        return .stepDown
    }
}

/// Develops camera frames on its own queue and draws them into a Metal layer. Frames that arrive
/// while two are still being drawn are dropped, never queued.
nonisolated final class FilmViewfinderRenderer: NSObject, @unchecked Sendable {
    /// Camera frames are delivered here, and all drawing happens on it.
    let queue = DispatchQueue(label: "com.pola.filmViewfinder", qos: .userInteractive)
    var onFirstFrame: ((CAMetalLayer) -> Void)?
    var onGiveUp: (() -> Void)?

    private struct State {
        var look: ViewfinderLook?
        var firstExposure: CIImage?
        var layer: CAMetalLayer?
        var hasDrawnFrame = false
        var quality = ViewfinderQuality()
        var frameRequest: FrameRequest?
    }

    /// Someone waiting for a camera frame.
    private struct FrameRequest {
        let id = UUID()
        /// `nil` accepts either camera.
        var position: AVCaptureDevice.Position?
        var framesToSkip: Int
        let continuation: CheckedContinuation<CIImage?, Never>
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let context: CIContext?
    private let inFlight = DispatchSemaphore(value: 2)
    /// Same as the finished print's JPEG.
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    var isSupported: Bool { context != nil }

    override init() {
        let device = MTLCreateSystemDefaultDevice()
        let commandQueue = device?.makeCommandQueue()
        self.device = device
        self.commandQueue = commandQueue
        // Every frame is different, so keeping intermediates would only cost memory.
        context = commandQueue.map { CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false]) }
        super.init()
    }

    func setLook(_ look: ViewfinderLook?) {
        state.withLockUnchecked { state in
            if state.look?.film != look?.film || state.look?.lens != look?.lens { state.quality.reset() }
            state.look = look
        }
    }

    func setFirstExposure(_ image: UIImage?) {
        let upright = image.flatMap(DoubleExposure.upright)
        state.withLockUnchecked { $0.firstExposure = upright }
    }

    func attach(_ layer: CAMetalLayer?) {
        layer?.device = device
        layer?.pixelFormat = .bgra8Unorm
        layer?.colorspace = colorSpace
        // Core Image writes to the drawable from a compute shader.
        layer?.framebufferOnly = false
        state.withLockUnchecked { state in
            state.layer = layer
            state.hasDrawnFrame = false
        }
    }

    /// The next frame from the camera at `position`, or `nil` when none arrives in time.
    func nextFrame(from position: AVCaptureDevice.Position? = nil, skipping framesToSkip: Int = 0,
                   timeout: TimeInterval) async -> CIImage? {
        await withCheckedContinuation { continuation in
            let request = FrameRequest(position: position, framesToSkip: framesToSkip, continuation: continuation)
            let replaced = state.withLockUnchecked { state in
                defer { state.frameRequest = request }
                return state.frameRequest
            }
            replaced?.continuation.resume(returning: nil)
            queue.asyncAfter(deadline: .now() + timeout) { [self] in
                let expired = state.withLockUnchecked { state -> FrameRequest? in
                    guard state.frameRequest?.id == request.id else { return nil }
                    defer { state.frameRequest = nil }
                    return state.frameRequest
                }
                expired?.continuation.resume(returning: nil)
            }
        }
    }

    private func answerFrameRequest(with frame: CIImage, from position: AVCaptureDevice.Position?) {
        let answered = state.withLockUnchecked { state -> FrameRequest? in
            guard var request = state.frameRequest,
                  request.position == nil || request.position == position else { return nil }
            if request.framesToSkip > 0 {
                request.framesToSkip -= 1
                state.frameRequest = request
                return nil
            }
            state.frameRequest = nil
            return request
        }
        answered?.continuation.resume(returning: frame)
    }

    /// A small, blurred version of `frame` with the current film and lens.
    @concurrent
    func blurredStill(of frame: CIImage) async -> UIImage? {
        let (look, firstExposure) = state.withLockUnchecked { ($0.look, $0.firstExposure) }
        let size = CGSize(width: 180, height: 240)
        let still = Self.develop(frame, look: look ?? ViewfinderLook(), firstExposure: firstExposure, size: size,
                                 photoOrientation: .up)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 7)
        guard let image = FilmPipeline.context.createCGImage(still, from: CGRect(origin: .zero, size: size)) else { return nil }
        return UIImage(cgImage: image)
    }

    #if targetEnvironment(simulator)
    @concurrent
    func blurredStill(of image: UIImage) async -> UIImage? {
        guard let upright = DoubleExposure.upright(image) else { return nil }
        return await blurredStill(of: upright)
    }

    func renderStill(_ image: UIImage) {
        queue.async { [self] in
            guard let upright = DoubleExposure.upright(image) else { return }
            render(upright, photoOrientation: CGImagePropertyOrientation(image.imageOrientation))
        }
    }
    #endif

    /// `photoOrientation` is the orientation a photo taken now would carry. Films are applied to the
    /// photo's stored pixels, so tears, streaks and light leaks only line up if it's done the same way.
    private func render(_ upright: CIImage, photoOrientation: CGImagePropertyOrientation) {
        let (look, firstExposure, layer, shortSide) = state.withLockUnchecked {
            ($0.look, $0.firstExposure, $0.layer, $0.quality.shortSide)
        }
        guard let look, let layer, let context, let commandQueue,
              layer.bounds.width > 0, layer.bounds.height > 0,
              inFlight.wait(timeout: .now()) == .success else { return }

        let scale = layer.contentsScale
        let pixels = CGSize(width: layer.bounds.width * scale, height: layer.bounds.height * scale)
        let fit = min(1, shortSide / min(pixels.width, pixels.height))
        let size = CGSize(width: (pixels.width * fit).rounded(), height: (pixels.height * fit).rounded())
        if layer.drawableSize != size { layer.drawableSize = size }

        guard let commandBuffer = commandQueue.makeCommandBuffer(), let drawable = layer.nextDrawable() else {
            inFlight.signal()
            return
        }
        let developed = Self.develop(upright, look: look, firstExposure: firstExposure, size: size,
                                     photoOrientation: photoOrientation)
        let destination = CIRenderDestination(mtlTexture: drawable.texture, commandBuffer: commandBuffer)
        destination.colorSpace = colorSpace
        do {
            try context.startTask(toRender: developed, from: CGRect(origin: .zero, size: size),
                                  to: destination, at: .zero)
        } catch {
            inFlight.signal()
            return
        }
        commandBuffer.present(drawable)
        // Only compared by identity from here on.
        nonisolated(unsafe) let drawnLayer = layer
        commandBuffer.addCompletedHandler { [weak self] buffer in
            guard let self else { return }
            inFlight.signal()
            finished(buffer, on: drawnLayer)
        }
        commandBuffer.commit()
    }

    private func finished(_ buffer: MTLCommandBuffer, on layer: CAMetalLayer) {
        guard buffer.status == .completed else { return }
        let seconds = buffer.gpuEndTime - buffer.gpuStartTime
        let thermalState = ProcessInfo.processInfo.thermalState
        let (isFirst, verdict) = state.withLockUnchecked { state -> (Bool, ViewfinderQuality.Verdict) in
            guard state.layer === layer else { return (false, .keep) }
            let isFirst = !state.hasDrawnFrame
            state.hasDrawnFrame = true
            #if targetEnvironment(simulator)
            // The Mac's timings say nothing about a phone.
            return (isFirst, .keep)
            #else
            return (isFirst, state.quality.record(seconds: seconds, thermalState: thermalState))
            #endif
        }
        if isFirst { onFirstFrame?(layer) }
        if case .giveUp = verdict { onGiveUp?() }
    }

    // MARK: Developing

    static func develop(_ upright: CIImage, look: ViewfinderLook, firstExposure: CIImage?, size: CGSize,
                        photoOrientation: CGImagePropertyOrientation) -> CIImage {
        let frame = filled(upright, size: size)
        let rendering = FilmRendering.live(shortSide: min(size.width, size.height), isStill: look.isStill)
        guard !look.isDoubleExposure else {
            // The blended photo is stored upright.
            let blended = firstExposure.map {
                DoubleExposure.blend(filled($0, size: size), frame, balance: look.balance)
            } ?? frame
            return FilmPipeline.apply(to: blended, film: look.film, lens: look.lens, orientation: .up,
                                      rendering: rendering)
        }
        let stored = atOrigin(frame.oriented(photoOrientation.inverse))
        let developed = FilmPipeline.apply(to: stored, film: look.film, lens: look.lens,
                                           orientation: photoOrientation, rendering: rendering)
        return atOrigin(developed.oriented(photoOrientation))
    }

    private static func filled(_ image: CIImage, size: CGSize) -> CIImage {
        let extent = image.extent
        let scale = max(size.width / extent.width, size.height / extent.height)
        return image
            .transformed(by: CGAffineTransform(translationX: -extent.midX, y: -extent.midY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    private static func atOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}

extension FilmViewfinderRenderer: AVCaptureVideoDataOutputSampleBufferDelegate {
    /// The connection turns frames upright (see `CameraManager.configureViewfinderConnection`).
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let frame = CIImage(cvPixelBuffer: pixelBuffer)
        answerFrameRequest(with: frame, from: connection.inputPorts.first?.sourceDevicePosition)
        render(frame,
               photoOrientation: connection.isVideoMirrored ? .leftMirrored : .right)
    }
}

nonisolated extension CGImagePropertyOrientation {
    /// The orientation that undoes this one. Mirrored orientations undo themselves.
    var inverse: CGImagePropertyOrientation {
        switch self {
        case .right: .left
        case .left: .right
        default: self
        }
    }
}

nonisolated extension FilmRendering {
    /// Short side of the camera's 12 MP photos.
    private static let photoShortSide: CGFloat = 3024

    static func live(shortSide: CGFloat, isStill: Bool) -> FilmRendering {
        let time = isStill ? 0 : CACurrentMediaTime()
        // Grain changes 12 times a second. Glitches move twice a second: faster would strobe.
        let grain = Int(time * 12)
        return FilmRendering(
            detailScale: min(1, shortSide / photoShortSide),
            grainShift: isStill ? .zero : CGPoint(x: -(grain &* 997 % 512), y: -(grain &* 631 % 512)),
            glitchSeed: Double(Int(time * 2) % 1000)
        )
    }
}
