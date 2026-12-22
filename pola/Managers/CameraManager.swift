import AVFoundation
import CoreLocation
import Observation
import UIKit

struct ZoomOption: Equatable, Identifiable {
    let factor: CGFloat
    let displayMultiplier: CGFloat
    let name: String
    var id: CGFloat { factor }
}

@Observable
final class CameraManager: NSObject {
    // Known at launch, so the viewfinder is there from the first frame.
    private(set) var isAuthorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    /// True once the user has said no to camera access (or it's restricted), as opposed to
    /// "not asked yet" while `configure()` is still running.
    private(set) var isAccessDenied = false
    private(set) var isTorchOn = false
    private(set) var currentPosition: AVCaptureDevice.Position = .back
    private(set) var lastCoordinate: CLLocationCoordinate2D? = nil
    private(set) var isRecording = false
    private(set) var isTimelapsing = false
    private(set) var isAudioEnabled: Bool = UserDefaults.standard.object(forKey: "videoAudioEnabled") as? Bool ?? true
    private(set) var frontCameraMirrored: Bool = UserDefaults.standard.object(forKey: "frontCameraMirrored") as? Bool ?? true
    private(set) var availableZoomOptions: [ZoomOption] = [ZoomOption(factor: 1.0, displayMultiplier: 1.0, name: "normal")]
    private(set) var currentZoomFactor: CGFloat = 1.0
    private(set) var timelapsePhaseStart: Date = .distantPast
    private(set) var timelapsePhotoCount = 0
    private(set) var timelapseMaxPhotos = 0
    private(set) var locationStatus: CLAuthorizationStatus = .notDetermined
    /// Flash for photos (off / auto / on); video uses the torch instead.
    private(set) var photoFlashMode: AVCaptureDevice.FlashMode =
        AVCaptureDevice.FlashMode(rawValue: UserDefaults.standard.integer(forKey: "photoFlashMode")) ?? .off
    /// False on cameras without a flash, such as the front camera.
    private(set) var isFlashAvailable = false
    /// Goes up by one each time a photo is taken, for the shutter haptic and viewfinder blink.
    private(set) var shutterCount = 0

    let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.pola.cameraSession", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    /// Feeds the live film viewfinder; its connection is off unless a film or lens is showing.
    private let viewfinderOutput = AVCaptureVideoDataOutput()
    /// Only touched on sessionQueue.
    private var isViewfinderOutputActive = false
    let viewfinder = FilmViewfinder()
    private let locationManager = CLLocationManager()

    var capturedImage: UIImage? = nil
    var capturedVideoURL: URL? = nil
    /// Set when a "save as video" time lapse has been written; the camera screen turns it into a print.
    var finishedTimelapseVideo: TimelapseVideo? = nil
    /// True between the last time-lapse frame and the video being ready.
    private(set) var isFinishingTimelapseVideo = false
    /// First half of a double exposure, held until the second shot is blended onto it.
    private(set) var doubleExposureFirstShot: UIImage? = nil {
        didSet { viewfinder.setFirstExposure(doubleExposureFirstShot) }
    }
    /// True while the two halves of a double exposure are being blended, off the main actor.
    private(set) var isBlendingDoubleExposure = false

    private var isCapturingDoubleExposure = false
    private var observesSubjectArea = false
    private var doubleExposureBalance: Double = 0
    // Set when the double exposure is discarded while one of its shots is still processing.
    private var dropsInFlightDoubleExposureShot = false

    private var timelapseTimer: Timer?
    private var timeLapseSaveAsVideo = false
    /// Frames go straight to the video writer instead of piling up in memory.
    private var timelapseVideoFrames: AsyncStream<UIImage>.Continuation?
    private var timelapseVideoTask: Task<TimelapseVideo?, Never>?
    private var pendingTimelapsePhotos = 0
    private var timelapseStopped = false

    // Microphone and location are requested in context (first video / after the first photo)
    // instead of up front, so the first launch only asks for the camera.
    func configure() async {
        viewfinder.onActiveChange = { [weak self] in self?.setViewfinderOutputActive($0) }
        setViewfinderOutputActive(viewfinder.isActive)
        let videoGranted = await AVCaptureDevice.requestAccess(for: .video)
        await MainActor.run {
            isAuthorized = videoGranted
            isAccessDenied = !videoGranted
            locationManager.delegate = self
            locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            locationStatus = locationManager.authorizationStatus
            if locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways {
                locationManager.startUpdatingLocation()
            }
        }
        guard videoGranted else { return }
        if !observesSubjectArea {
            observesSubjectArea = true
            NotificationCenter.default.addObserver(forName: AVCaptureDevice.subjectAreaDidChangeNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetFocusToContinuous() }
            }
        }
        await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                self?.setupSession(position: .back)
                self?.session.startRunning()
                continuation.resume()
            }
        }
    }

    func prepareMicrophone() async {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined else { return }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            session.beginConfiguration()
            addAudioInput()
            session.commitConfiguration()
        }
    }

    func requestLocationAccess() {
        locationManager.delegate = self
        locationManager.requestWhenInUseAuthorization()
    }

    // Must run inside a session configuration block on sessionQueue.
    private func addAudioInput() {
        let hasAudio = session.inputs.contains { ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.audio) == true }
        guard !hasAudio,
              let audioDevice = AVCaptureDevice.default(for: .audio),
              let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
              session.canAddInput(audioInput) else { return }
        session.addInput(audioInput)
    }

    // Returns the best available virtual device for the position, falling back to wide angle.
    // Virtual devices (triple/dual) let us switch lenses via videoZoomFactor with no session lag.
    private func bestVideoDevice(for position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .back {
            for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera] {
                if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                    return device
                }
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    private func select4to3Format(for device: AVCaptureDevice) {
        let target = 4.0 / 3.0
        let maxPixels = 4032 * 3024  // ~12 MP cap — avoids 48 MP modes on Pro sensors
        let candidates = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.height > 0 else { return false }
            return abs(Double(dims.width) / Double(dims.height) - target) < 0.05
        }
        let best = candidates
            .filter { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return Int(dims.width) * Int(dims.height) <= maxPixels
            }
            .max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
            ?? candidates.max { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            }
        guard let format = best else { return }
        try? device.lockForConfiguration()
        device.activeFormat = format
        device.unlockForConfiguration()
    }

    private func setupSession(position: AVCaptureDevice.Position) {
        // Stop AVCaptureSession from overriding our audio session — without this it ignores mixWithOthers.
        session.automaticallyConfiguresApplicationAudioSession = false

        // Allow background audio (e.g. music from another app) to keep playing.
        let audioSession = AVAudioSession.sharedInstance()
        try? audioSession.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
        try? audioSession.setActive(true)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .inputPriority
        guard
            let device = bestVideoDevice(for: position),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input)
        else { return }
        session.addInput(input)
        select4to3Format(for: device)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            addAudioInput()
        }
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        if session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }
        addViewfinderOutput()
        applyMirroring(for: position)
        configurePhotoOutputForSpeed()
        publishFlashAvailability()
        let zoomOpts = buildZoomOptions(for: device)
        let initialFactor = startingZoomFactor(for: device)
        try? device.lockForConfiguration()
        device.videoZoomFactor = min(max(initialFactor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        device.unlockForConfiguration()
        DispatchQueue.main.async { [weak self] in
            self?.availableZoomOptions = zoomOpts
            self?.currentZoomFactor = initialFactor
        }
    }

    /// Must run inside a session configuration block on sessionQueue.
    private func addViewfinderOutput() {
        guard session.canAddOutput(viewfinderOutput) else { return }
        viewfinderOutput.alwaysDiscardsLateVideoFrames = true
        // The session runs in a 12 MP format; the viewfinder needs about the size of the screen.
        viewfinderOutput.automaticallyConfiguresOutputBufferDimensions = false
        viewfinderOutput.deliversPreviewSizedOutputBuffers = true
        viewfinderOutput.setSampleBufferDelegate(viewfinder.renderer, queue: viewfinder.renderer.queue)
        session.addOutput(viewfinderOutput)
        configureViewfinderConnection()
    }

    /// Connections are replaced when the camera flips, so this runs again then.
    private func configureViewfinderConnection() {
        guard let connection = viewfinderOutput.connection(with: .video) else { return }
        // Poly is portrait only, like the preview layer.
        if connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
        connection.isEnabled = isViewfinderOutputActive
    }

    private func setViewfinderOutputActive(_ active: Bool) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            isViewfinderOutputActive = active
            viewfinderOutput.connection(with: .video)?.isEnabled = active
        }
    }

    /// Shortest shutter-to-capture time the device offers. Support depends on the active device and
    /// format, so this runs again after flipping. Each feature must be supported before it is enabled,
    /// and fast capture prioritization needs responsive capture on.
    /// Must run inside a session configuration block on sessionQueue, after the outputs are added.
    private func configurePhotoOutputForSpeed() {
        // A film-look print doesn't need the slowest, highest-quality processing.
        photoOutput.maxPhotoQualityPrioritization = .balanced
        if photoOutput.isZeroShutterLagSupported {
            photoOutput.isZeroShutterLagEnabled = true
        }
        if photoOutput.isResponsiveCaptureSupported {
            photoOutput.isResponsiveCaptureEnabled = true
            if photoOutput.isFastCapturePrioritizationSupported {
                photoOutput.isFastCapturePrioritizationEnabled = true
            }
        }
    }

    private func publishFlashAvailability() {
        let available = photoOutput.supportedFlashModes.contains(.on)
        DispatchQueue.main.async { [weak self] in
            self?.isFlashAvailable = available
        }
    }

    // Snap points: lens-switch factors + secondary native resolution factors (e.g. 2x crop on 14 Pro+).
    // Labels are formatted display multipliers: "0.5x", "1x", "2x", "3x".
    private func buildZoomOptions(for device: AVCaptureDevice) -> [ZoomOption] {
        let multiplier = device.displayVideoZoomFactorMultiplier
        let minFactor = device.minAvailableVideoZoomFactor
        let switchFactors = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }

        var allFactors = Set<CGFloat>([minFactor] + switchFactors)
        // 48 MP main sensor exposes a 2x native-resolution crop (and possibly others)
        for f in device.activeFormat.secondaryNativeResolutionZoomFactors {
            allFactors.insert(f)
        }

        return allFactors.sorted().map { factor in
            let display = factor * multiplier
            return ZoomOption(factor: factor, displayMultiplier: multiplier, name: formatDisplayZoom(display))
        }
    }

    private func formatDisplayZoom(_ value: CGFloat) -> String {
        let tenth = (value * 10).rounded() / 10
        if abs(tenth - tenth.rounded()) < 0.05 {
            return "\(Int(tenth.rounded()))x"
        }
        return String(format: "%.1fx", tenth)
    }

    // Wide-angle is at the first switchOver factor when an ultra-wide is present;
    // otherwise the device itself starts at 1.0.
    private func startingZoomFactor(for device: AVCaptureDevice) -> CGFloat {
        let hasUltraWide = device.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        if hasUltraWide, let firstSwitch = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            return CGFloat(firstSwitch.doubleValue)
        }
        return 1.0
    }

    func stop() {
        locationManager.stopUpdatingLocation()
        sessionQueue.async { [weak self] in
            self?.session.stopRunning()
        }
    }

    func resume() {
        if locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways {
            locationManager.startUpdatingLocation()
        }
        sessionQueue.async { [weak self] in
            guard let self, !session.isRunning else { return }
            session.startRunning()
        }
    }

    func toggleTorch() {
        guard let device = session.inputs
            .compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
            .first(where: { $0.hasMediaType(.video) }),
              device.hasTorch else { return }
        try? device.lockForConfiguration()
        isTorchOn.toggle()
        device.torchMode = isTorchOn ? .on : .off
        device.unlockForConfiguration()
    }

    /// Off → auto → on → off.
    func cycleFlashMode() {
        switch photoFlashMode {
        case .off: photoFlashMode = .auto
        case .auto: photoFlashMode = .on
        default: photoFlashMode = .off
        }
        UserDefaults.standard.set(photoFlashMode.rawValue, forKey: "photoFlashMode")
    }

    func turnTorchOff() {
        guard isTorchOn else { return }
        toggleTorch()
    }

    /// Focuses and meters at a point in device coordinates (0...1, from `captureDevicePointConverted`).
    /// Returns to continuous autofocus once the scene changes.
    func focus(at devicePoint: CGPoint) {
        sessionQueue.async { [weak self] in
            guard let self, let device = activeVideoDevice, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.autoExpose) {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .autoExpose
            }
            device.isSubjectAreaChangeMonitoringEnabled = true
        }
    }

    private func resetFocusToContinuous() {
        sessionQueue.async { [weak self] in
            guard let self, let device = activeVideoDevice, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let center = CGPoint(x: 0.5, y: 0.5)
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = center
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = center
                device.exposureMode = .continuousAutoExposure
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        }
    }

    /// Sets the zoom straight away, for pinching. Clamped to the device's range, up to 10× as displayed.
    func setZoom(factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = activeVideoDevice else { return }
            let displayCap = 10 / max(device.displayVideoZoomFactorMultiplier, 0.01)
            let upper = min(device.maxAvailableVideoZoomFactor, max(displayCap, device.minAvailableVideoZoomFactor))
            let clamped = min(max(factor, device.minAvailableVideoZoomFactor), upper)
            guard (try? device.lockForConfiguration()) != nil else { return }
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
            DispatchQueue.main.async { [weak self] in
                self?.currentZoomFactor = clamped
            }
        }
    }

    /// Must be called on sessionQueue.
    private var activeVideoDevice: AVCaptureDevice? {
        session.inputs
            .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
            .first { $0.hasMediaType(.video) }
    }

    func toggleAudio() {
        isAudioEnabled.toggle()
        UserDefaults.standard.set(isAudioEnabled, forKey: "videoAudioEnabled")
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let connection = movieOutput.connection(with: .audio) {
                connection.isEnabled = isAudioEnabled
            }
        }
    }

    func setFrontCameraMirrored(_ mirrored: Bool) {
        frontCameraMirrored = mirrored
        UserDefaults.standard.set(mirrored, forKey: "frontCameraMirrored")
        sessionQueue.async { [weak self] in
            guard let self else { return }
            applyMirroring(for: currentPosition)
        }
    }

    /// Switches between the back and front camera. Returns once the new camera's picture is on screen.
    func flipCamera() async {
        #if targetEnvironment(simulator)
        // A real camera takes about this long to switch.
        try? await Task.sleep(for: .milliseconds(350))
        currentPosition = currentPosition == .back ? .front : .back
        SimulatorFeed.shared.isFrontCamera = currentPosition == .front && frontCameraMirrored
        #else
        let target: AVCaptureDevice.Position = currentPosition == .back ? .front : .back
        let switched = await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                continuation.resume(returning: self?.switchDevice(to: target) ?? false)
            }
        }
        // The first frames are often too dark, while the camera measures the light.
        if switched {
            _ = await viewfinder.renderer.nextFrame(from: target, skipping: 3, timeout: 1.5)
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            viewfinderOutput.connection(with: .video)?.isEnabled = isViewfinderOutputActive
        }
        #endif
    }

    /// What the viewfinder shows now, small and blurred, to cover it while the cameras switch.
    func viewfinderStill() async -> UIImage? {
        #if targetEnvironment(simulator)
        guard let image = SimulatorFeed.shared.current else { return nil }
        return await viewfinder.renderer.blurredStill(of: image)
        #else
        sessionQueue.async { [weak self] in
            self?.viewfinderOutput.connection(with: .video)?.isEnabled = true
        }
        guard let frame = await viewfinder.renderer.nextFrame(timeout: 0.35) else { return nil }
        return await viewfinder.renderer.blurredStill(of: frame)
        #endif
    }

    /// Must be called on sessionQueue.
    private func switchDevice(to position: AVCaptureDevice.Position) -> Bool {
        guard let device = bestVideoDevice(for: position),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }

        session.beginConfiguration()
        let oldInputs = session.inputs.filter { ($0 as? AVCaptureDeviceInput)?.device.hasMediaType(.video) == true }
        oldInputs.forEach(session.removeInput)
        guard session.canAddInput(input) else {
            oldInputs.filter(session.canAddInput).forEach(session.addInput)
            applyMirroring(for: currentPosition)
            session.commitConfiguration()
            return false
        }
        session.addInput(input)
        select4to3Format(for: device)
        configurePhotoOutputForSpeed()
        publishFlashAvailability()
        let zoomOptions = buildZoomOptions(for: device)
        let initialFactor = startingZoomFactor(for: device)
        try? device.lockForConfiguration()
        device.videoZoomFactor = min(max(initialFactor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        device.unlockForConfiguration()
        configureViewfinderConnection()
        // On until the new camera's first frames have arrived.
        viewfinderOutput.connection(with: .video)?.isEnabled = true
        applyMirroring(for: position)
        session.commitConfiguration()

        DispatchQueue.main.async { [weak self] in
            self?.currentPosition = position
            self?.availableZoomOptions = zoomOptions
            self?.currentZoomFactor = initialFactor
        }
        return true
    }

    /// Mirrors the viewfinder and everything captured. While switching cameras this has to be part of
    /// the same session configuration: done from the view, it would flip the old camera's last frames.
    private func applyMirroring(for position: AVCaptureDevice.Position) {
        let shouldMirror = position == .front && frontCameraMirrored
        for connection in session.connections where connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = shouldMirror
        }
    }

    // Ramps videoZoomFactor on the active virtual device — animates the preview during lens transition.
    func switchZoom(to option: ZoomOption) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let device = session.inputs
                .compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
                .first(where: { $0.hasMediaType(.video) }) else { return }
            let clamped = min(max(option.factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            try? device.lockForConfiguration()
            device.ramp(toVideoZoomFactor: clamped, withRate: 10)
            device.unlockForConfiguration()
            DispatchQueue.main.async { [weak self] in
                self?.currentZoomFactor = option.factor
            }
        }
    }

    func capturePhoto() {
        shutterCount += 1
        // A flash every few seconds would spoil a time lapse.
        let flashMode = isTimelapsing ? .off : photoFlashMode
        #if targetEnvironment(simulator)
        if let shot = SimulatorFeed.shared.capture() {
            deliverPhoto(shot)
        }
        #else
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .balanced
            if photoOutput.supportedFlashModes.contains(flashMode) {
                settings.flashMode = flashMode
            }
            photoOutput.capturePhoto(with: settings, delegate: self)
        }
        #endif
    }

    /// Takes one half of a double exposure: the first shot is held in `doubleExposureFirstShot`,
    /// the second is blended onto it and delivered through `capturedImage` like a normal photo.
    func captureDoubleExposureShot(balance: Double) {
        doubleExposureBalance = balance
        isCapturingDoubleExposure = true
        capturePhoto()
    }

    func discardDoubleExposure() {
        doubleExposureFirstShot = nil
        dropsInFlightDoubleExposureShot = isCapturingDoubleExposure
        isCapturingDoubleExposure = false
    }

    private func deliverPhoto(_ image: UIImage) {
        if dropsInFlightDoubleExposureShot {
            dropsInFlightDoubleExposureShot = false
            return
        }
        guard isCapturingDoubleExposure else {
            capturedImage = image
            return
        }
        isCapturingDoubleExposure = false
        guard let first = doubleExposureFirstShot else {
            doubleExposureFirstShot = image
            return
        }
        doubleExposureFirstShot = nil
        isBlendingDoubleExposure = true
        let balance = doubleExposureBalance
        Task {
            let blended = await DoubleExposure.blendInBackground(first, image, balance: balance)
            isBlendingDoubleExposure = false
            capturedImage = blended ?? image
        }
    }

    func startVideoRecording() {
        sessionQueue.async { [weak self] in
            guard let self, !movieOutput.isRecording else { return }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + ".mov")
            movieOutput.startRecording(to: tempURL, recordingDelegate: self)
            DispatchQueue.main.async {
                self.isRecording = true
                UIApplication.shared.isIdleTimerDisabled = true
            }
        }
    }

    func stopVideoRecording() {
        sessionQueue.async { [weak self] in
            guard let self, movieOutput.isRecording else { return }
            movieOutput.stopRecording()
        }
    }

    /// `film` and `lens` are only used for "save as video", where frames are developed as they arrive.
    func startTimelapse(interval: Double, duration: Double, saveAsVideo: Bool,
                        film: FilmFilterEffect?, lens: Lens?) {
        guard !isTimelapsing, !isFinishingTimelapseVideo else { return }
        isTimelapsing = true
        UIApplication.shared.isIdleTimerDisabled = true
        timeLapseSaveAsVideo = saveAsVideo
        if saveAsVideo {
            let (frames, continuation) = AsyncStream.makeStream(of: UIImage.self)
            timelapseVideoFrames = continuation
            timelapseVideoTask = Task {
                await TimelapseVideoWriter.write(frames: frames, film: film, lens: lens)
            }
        }
        timelapseMaxPhotos = max(1, Int(duration / interval))
        timelapsePhotoCount = 0
        timelapsePhaseStart = Date()
        pendingTimelapsePhotos = 0
        timelapseStopped = false
        pendingTimelapsePhotos += 1
        capturePhoto()
        timelapsePhotoCount += 1
        guard timelapsePhotoCount < timelapseMaxPhotos else {
            stopTimelapse()
            return
        }
        timelapseTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            pendingTimelapsePhotos += 1
            capturePhoto()
            timelapsePhotoCount += 1
            if timelapsePhotoCount >= timelapseMaxPhotos {
                stopTimelapse()
            }
        }
    }

    func stopTimelapse() {
        timelapseTimer?.invalidate()
        timelapseTimer = nil
        timelapseStopped = true
        if pendingTimelapsePhotos == 0 {
            finalizeTimelapse()
        }
    }

    private func finalizeTimelapse() {
        isTimelapsing = false
        UIApplication.shared.isIdleTimerDisabled = false
        timelapseStopped = false
        guard let frames = timelapseVideoFrames, let task = timelapseVideoTask else { return }
        timelapseVideoFrames = nil
        timelapseVideoTask = nil
        frames.finish()
        isFinishingTimelapseVideo = true
        Task {
            let video = await task.value
            isFinishingTimelapseVideo = false
            finishedTimelapseVideo = video
        }
    }
}

extension CameraManager: CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        lastCoordinate = locations.last?.coordinate
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        locationStatus = manager.authorizationStatus
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }
}

extension CameraManager: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if pendingTimelapsePhotos > 0 {
                pendingTimelapsePhotos -= 1
                if timeLapseSaveAsVideo {
                    timelapseVideoFrames?.yield(image)
                } else {
                    capturedImage = image
                }
                timelapsePhaseStart = Date()
                if timelapseStopped && pendingTimelapsePhotos == 0 {
                    finalizeTimelapse()
                }
            } else {
                deliverPhoto(image)
            }
        }
    }
}

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        let finished = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isRecording = false
            UIApplication.shared.isIdleTimerDisabled = false
            if finished {
                capturedVideoURL = outputFileURL
            }
        }
    }
}
