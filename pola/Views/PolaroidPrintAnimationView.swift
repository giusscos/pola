import CoreMotion
import SwiftUI
import UIKit

// MARK: - SwiftUI wrapper

struct PolaroidPrintAnimationView: UIViewControllerRepresentable {
    let entry: PolaroidEntry
    let captionEnabled: Bool
    /// Narrower polaroids fit shorter hosts, like the control pane of an unfolded iPhone Duo.
    var polaroidWidth: CGFloat = 220
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> PolaroidPrintAnimationVC {
        PolaroidPrintAnimationVC(entry: entry, captionEnabled: captionEnabled,
                                 polaroidWidth: polaroidWidth, onComplete: onComplete)
    }
    func updateUIViewController(_ uiViewController: PolaroidPrintAnimationVC, context: Context) {}
}

private extension UIButton.Configuration {
    /// Solid, because it sits over the dimmed mode picker and plain text would mix with its label.
    static var printDone: UIButton.Configuration {
        var config = filled()
        config.attributedTitle = AttributedString(NSLocalizedString("Done", comment: ""),
                                                  attributes: AttributeContainer([.font: UIFont.boldSystemFont(ofSize: 17)]))
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .white
        config.baseForegroundColor = .black
        config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 30, bottom: 11, trailing: 30)
        return config
    }
}

// MARK: - UIKit view controller

final class PolaroidPrintAnimationVC: UIViewController {

    // MARK: Subviews
    private let dimView          = UIView()
    private let polaroidView     = UIView()
    private let photoImageView   = UIImageView()
    private let developOverlay   = UIView()
    private let captionLabel     = UILabel()
    private let captionCard      = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let captionField     = UITextField()
    private let doneBtn          = UIButton(type: .system)
    private var shakeHint: UIVisualEffectView!

    // MARK: Data & callbacks
    private let entry: PolaroidEntry
    private let captionEnabled: Bool
    private let onComplete: () -> Void

    // MARK: Motion / timing
    private let motionManager           = CMMotionManager()
    private var displayLink: CADisplayLink?
    private var developStart: CFTimeInterval = 0
    private let developDuration: CFTimeInterval = 30
    private let impactLight  = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)

    // MARK: Geometry
    private let polaroidWidth:    CGFloat
    private let imagePadding:     CGFloat = 8
    private let captionStripH:    CGFloat = 48
    private var imageAreaW:    CGFloat { polaroidWidth - imagePadding * 2 }
    private var imageAreaH:    CGFloat { imageAreaW / entry.frameFormat.imageAspect }
    private var polaroidHeight:   CGFloat { imagePadding + imageAreaH + captionStripH }
    /// Enough pixels for the photo to fill the print at any frame format, without decoding all 12 MP.
    private var printPixelSize:   CGFloat { max(imageAreaW, imageAreaH) * 4 / 3 * max(traitCollection.displayScale, 2) }

    private var printEndCenter = CGPoint.zero
    private var screenCenter   = CGPoint.zero

    // MARK: State
    private var animationStarted  = false
    private var isDone            = false
    private var cardBottomConstraint: NSLayoutConstraint?

    // MARK: Init

    init(entry: PolaroidEntry, captionEnabled: Bool, polaroidWidth: CGFloat, onComplete: @escaping () -> Void) {
        self.entry = entry
        self.captionEnabled = captionEnabled
        self.polaroidWidth = polaroidWidth
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildHierarchy()
        listenForKeyboard()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !animationStarted else { return }
        animationStarted = true
        prepareGeometry()
        impactLight.prepare()
        impactMedium.prepare()
        startPrint()
    }

    deinit {
        displayLink?.invalidate()
        motionManager.stopAccelerometerUpdates()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: Build views

    private func buildHierarchy() {
        // Dim backdrop
        dimView.backgroundColor = .black
        dimView.alpha = 0
        dimView.frame = view.bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(dimView)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(resignCaption)))

        // Polaroid outer frame
        polaroidView.backgroundColor = resolvedPackColor
        polaroidView.bounds = CGRect(origin: .zero, size: CGSize(width: polaroidWidth, height: polaroidHeight))
        polaroidView.layer.shadowColor  = UIColor.black.cgColor
        polaroidView.layer.shadowOpacity = 0.45
        polaroidView.layer.shadowRadius  = 14
        polaroidView.layer.shadowOffset  = CGSize(width: 0, height: 6)
        polaroidView.layer.shadowPath    = UIBezierPath(rect: polaroidView.bounds).cgPath
        view.addSubview(polaroidView)

        // Photo
        photoImageView.contentMode = .scaleAspectFill
        photoImageView.clipsToBounds = true
        photoImageView.image = entry.thumbnail(maxPixelSize: printPixelSize)
        photoImageView.frame = CGRect(x: imagePadding, y: imagePadding,
                                      width: imageAreaW, height: imageAreaH)
        polaroidView.addSubview(photoImageView)

        // Development veil — driven by CADisplayLink
        developOverlay.backgroundColor = .black
        developOverlay.alpha = 0.93
        developOverlay.frame = photoImageView.frame
        polaroidView.addSubview(developOverlay)

        // Caption strip label
        captionLabel.font = UIFont(name: "Bradley Hand", size: 13) ?? .systemFont(ofSize: 13)
        captionLabel.textColor = UIColor.black.withAlphaComponent(0.7)
        captionLabel.textAlignment = .center
        captionLabel.frame = CGRect(x: imagePadding,
                                    y: imagePadding + imageAreaH,
                                    width: imageAreaW,
                                    height: captionStripH)
        polaroidView.addSubview(captionLabel)

        buildShakeHint()
        buildCaptionCard()
    }

    private func buildShakeHint() {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.layer.cornerRadius = 18
        blur.clipsToBounds = true
        blur.alpha = 0
        blur.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blur)
        shakeHint = blur

        let icon = UIImageView(image: UIImage(systemName: "waveform"))
        icon.tintColor = UIColor.white.withAlphaComponent(0.82)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let lbl = UILabel()
        lbl.text = NSLocalizedString("Shake to develop faster", comment: "")
        lbl.font = .preferredFont(forTextStyle: .footnote)
        lbl.adjustsFontForContentSizeCategory = true
        lbl.textColor = UIColor.white.withAlphaComponent(0.9)
        icon.isAccessibilityElement = false

        // Tapping the hint does what a shake does, for anyone who can't shake the phone.
        blur.isAccessibilityElement = true
        blur.accessibilityLabel = NSLocalizedString("Develop faster", comment: "")
        blur.accessibilityHint = NSLocalizedString("Shake to develop faster", comment: "")
        blur.accessibilityTraits = .button
        blur.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(developFaster)))

        let stack = UIStackView(arrangedSubviews: [icon, lbl])
        stack.axis = .horizontal
        stack.spacing = 6
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -9),
            blur.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
        ])
    }

    private func buildCaptionCard() {
        doneBtn.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)
        doneBtn.translatesAutoresizingMaskIntoConstraints = false

        if captionEnabled {
            // Blurred card: text field and a round checkmark button side by side
            captionCard.layer.cornerRadius = 16
            captionCard.clipsToBounds = true
            captionCard.alpha = 0
            captionCard.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(captionCard)

            let cv = captionCard.contentView

            captionField.placeholder = NSLocalizedString("Add a caption...", comment: "")
            captionField.font = .preferredFont(forTextStyle: .body)
            captionField.adjustsFontForContentSizeCategory = true
            captionField.backgroundColor = .systemGray6
            captionField.layer.cornerRadius = 10
            captionField.clipsToBounds = true
            captionField.leftView  = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
            captionField.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
            captionField.leftViewMode  = .always
            captionField.rightViewMode = .always
            captionField.returnKeyType = .done
            captionField.addTarget(self, action: #selector(returnTapped), for: .editingDidEndOnExit)

            var config = UIButton.Configuration.filled()
            config.image = UIImage(systemName: "checkmark",
                                   withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .bold))
            config.cornerStyle = .capsule
            config.baseBackgroundColor = .tintColor
            config.baseForegroundColor = .black
            doneBtn.configuration = config
            doneBtn.accessibilityLabel = NSLocalizedString("Done", comment: "")

            let row = UIStackView(arrangedSubviews: [captionField, doneBtn])
            row.axis = .horizontal
            row.spacing = 10
            row.alignment = .center
            row.translatesAutoresizingMaskIntoConstraints = false
            cv.addSubview(row)

            let bottom = captionCard.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20)
            cardBottomConstraint = bottom

            // Full width minus margins on phones, capped on wide windows like an unfolded iPhone Duo.
            let fillWidth = captionCard.widthAnchor.constraint(equalTo: view.safeAreaLayoutGuide.widthAnchor, constant: -40)
            fillWidth.priority = .defaultHigh

            NSLayoutConstraint.activate([
                captionCard.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                captionCard.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
                captionCard.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
                fillWidth,
                bottom,
                row.topAnchor.constraint(equalTo: cv.topAnchor, constant: 12),
                row.leadingAnchor.constraint(equalTo: cv.leadingAnchor, constant: 12),
                row.trailingAnchor.constraint(equalTo: cv.trailingAnchor, constant: -12),
                row.bottomAnchor.constraint(equalTo: cv.bottomAnchor, constant: -12),
                captionField.heightAnchor.constraint(equalToConstant: 44),
                doneBtn.widthAnchor.constraint(equalToConstant: 44),
                doneBtn.heightAnchor.constraint(equalToConstant: 44),
                shakeHint.bottomAnchor.constraint(equalTo: captionCard.topAnchor, constant: -12),
            ])
        } else {
            // Standalone "Done" button — no card
            doneBtn.configuration = .printDone
            doneBtn.alpha = 0
            view.addSubview(doneBtn)

            NSLayoutConstraint.activate([
                doneBtn.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
                doneBtn.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
                shakeHint.bottomAnchor.constraint(equalTo: doneBtn.topAnchor, constant: -20),
            ])
        }
    }

    // MARK: Geometry

    private func prepareGeometry() {
        let safeTop  = view.safeAreaInsets.top
        let diBottom = max(10, safeTop - 20)
        // The folded iPhone Duo keeps a status column on the right: centre on the camera, not the screen.
        let midX = view.safeAreaLayoutGuide.layoutFrame.midX
        let h = view.bounds.height

        // Start: bottom edge of polaroid at the DI slot (rest is hidden above screen)
        polaroidView.center = CGPoint(x: midX, y: diBottom - polaroidHeight / 2)
        polaroidView.transform = .identity

        printEndCenter = CGPoint(x: midX, y: safeTop + polaroidHeight / 2 + 15)
        screenCenter   = CGPoint(x: midX, y: h / 2 - 60)
    }

    // MARK: Animation sequence

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    private func startPrint() {
        polaroidView.isAccessibilityElement = true
        polaroidView.accessibilityLabel = NSLocalizedString("New print", comment: "")
        polaroidView.accessibilityValue = NSLocalizedString("Still developing", comment: "")
        polaroidView.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("Develop faster", comment: "")) { [weak self] _ in
                self?.developFaster()
                return true
            }
        ]
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("Printing", comment: ""))
        // Reduce Motion: the print fades in where it will develop instead of sliding and springing.
        if reduceMotion {
            polaroidView.center = screenCenter
            polaroidView.alpha = 0
            UIView.animate(withDuration: 0.35) {
                self.polaroidView.alpha = 1
                self.dimView.alpha = 0.55
            } completion: { _ in
                self.didReachCenter()
            }
            return
        }
        UIView.animate(
            withDuration: 1.8,
            delay: 0,
            usingSpringWithDamping: 0.80,
            initialSpringVelocity: 0,
            options: .curveEaseOut
        ) {
            self.polaroidView.center = self.printEndCenter
        } completion: { _ in
            self.impactLight.impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.expandToCenter() }
        }
    }

    private func expandToCenter() {
        UIView.animate(
            withDuration: 0.55,
            delay: 0,
            usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0.3,
            options: []
        ) {
            self.polaroidView.center = self.screenCenter
            self.dimView.alpha = 0.55
        } completion: { _ in
            self.didReachCenter()
        }
    }

    private func didReachCenter() {
        impactMedium.impactOccurred()
        showCaptionCard()
        startDevelopment()
        startShakeDetection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.revealShakeHint() }
        // VoiceOver lands on the caption field (or Done) once it's on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            UIAccessibility.post(notification: .screenChanged,
                                 argument: self.captionEnabled ? self.captionField : self.doneBtn)
        }
    }

    @objc private func developFaster() {
        developStart -= 6
        impactLight.impactOccurred()
    }

    private func showCaptionCard() {
        let target: UIView = captionEnabled ? captionCard : doneBtn
        if reduceMotion {
            UIView.animate(withDuration: 0.25) { target.alpha = 1 }
            return
        }
        target.transform = CGAffineTransform(translationX: 0, y: 50)
        UIView.animate(
            withDuration: 0.45,
            delay: 0,
            usingSpringWithDamping: 0.78,
            initialSpringVelocity: 0.2,
            options: []
        ) {
            target.alpha = 1
            target.transform = .identity
        }
    }

    private func revealShakeHint() {
        guard !isDone else { return }
        if reduceMotion {
            UIView.animate(withDuration: 0.25) { self.shakeHint.alpha = 1 }
            return
        }
        shakeHint.transform = CGAffineTransform(scaleX: 0.88, y: 0.88)
        UIView.animate(
            withDuration: 0.38,
            delay: 0,
            usingSpringWithDamping: 0.68,
            initialSpringVelocity: 0.2,
            options: []
        ) {
            self.shakeHint.alpha = 1
            self.shakeHint.transform = .identity
        }
    }

    // MARK: Commit & fly

    private func commit() {
        guard !isDone else { return }
        isDone = true
        captionField.resignFirstResponder()
        impactLight.impactOccurred()

        if captionEnabled {
            let text = captionField.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if !text.isEmpty {
                entry.caption = text
                captionLabel.text = text
            }
        }

        let elapsed = CACurrentMediaTime() - developStart
        entry.developmentProgress = max(entry.developmentProgress, min(1.0, elapsed / developDuration))
        displayLink?.invalidate()
        displayLink = nil
        motionManager.stopAccelerometerUpdates()

        UIView.animate(withDuration: 0.18) {
            self.captionCard.alpha = 0
            self.doneBtn.alpha     = 0
            self.shakeHint.alpha   = 0
            self.dimView.alpha     = 0
        } completion: { _ in
            self.flyToBottom()
        }
    }

    private func flyToBottom() {
        if reduceMotion {
            UIView.animate(withDuration: 0.3) {
                self.polaroidView.alpha = 0
            } completion: { _ in
                self.onComplete()
            }
            return
        }
        let h = view.bounds.height
        let currentX = polaroidView.center.x
        UIView.animate(
            withDuration: 0.45,
            delay: 0,
            options: .curveEaseIn
        ) {
            self.polaroidView.center = CGPoint(x: currentX, y: h + self.polaroidHeight / 2)
            self.polaroidView.transform = CGAffineTransform(scaleX: 0.25, y: 0.25)
            self.polaroidView.alpha = 0
        } completion: { _ in
            self.onComplete()
        }
    }

    // MARK: Actions

    @objc private func doneTapped()   { commit() }
    @objc private func returnTapped() { commit() }
    @objc private func resignCaption() { captionField.resignFirstResponder() }

    // MARK: Development (60 fps via CADisplayLink)

    private func startDevelopment() {
        developStart = CACurrentMediaTime()
        displayLink = CADisplayLink(target: self, selector: #selector(tickDevelopment))
        displayLink?.add(to: .main, forMode: .common)
    }

    @objc private func tickDevelopment() {
        let elapsed   = CACurrentMediaTime() - developStart
        let progress  = min(1.0, elapsed / developDuration)
        // Disable implicit layer animation so the alpha update is instantaneous each frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        developOverlay.alpha = CGFloat(max(0, 0.93 * (1.0 - progress)))
        entry.developmentProgress = max(entry.developmentProgress, progress)
        CATransaction.commit()
        if progress >= 1.0 {
            displayLink?.invalidate()
            displayLink = nil
            // The haptic also marks the moment when Reduce Motion has shortened the animation.
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            polaroidView.accessibilityValue = NSLocalizedString("Developed", comment: "")
            UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("Developed", comment: ""))
        }
    }

    // MARK: Shake detection

    private func startShakeDetection() {
        guard motionManager.isAccelerometerAvailable else { return }
        motionManager.accelerometerUpdateInterval = 0.1
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let data, let self else { return }
            let a = data.acceleration
            if sqrt(a.x*a.x + a.y*a.y + a.z*a.z) > 2.5 {
                // Wind the clock forward — each shake jumps ~6 s of development
                self.developStart -= 6
                self.impactLight.impactOccurred()
            }
        }
    }

    // MARK: Keyboard avoidance

    private func listenForKeyboard() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillShow(_:)),
            name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    @objc private func keyboardWillShow(_ n: Notification) {
        guard let info = n.userInfo,
              let frame    = info[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        else { return }
        let overlap = frame.height - view.safeAreaInsets.bottom
        cardBottomConstraint?.constant = -(overlap + 12)
        UIView.animate(withDuration: duration) { self.view.layoutIfNeeded() }
    }

    @objc private func keyboardWillHide(_ n: Notification) {
        guard let duration = n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
        else { return }
        cardBottomConstraint?.constant = -20
        UIView.animate(withDuration: duration) { self.view.layoutIfNeeded() }
    }

    // MARK: Helpers

    private var resolvedPackColor: UIColor {
        if let hex = entry.packColorHex, let c = Color(hex: hex) { return UIColor(c) }
        if let pack = polaPackColors.first(where: { $0.name == entry.packName }) { return UIColor(pack.color) }
        return .white
    }
}

// MARK: - Multi-polaroid print animation (time-lapse burst)

struct MultiPolaroidPrintAnimationView: UIViewControllerRepresentable {
    let entries: [PolaroidEntry]
    let onComplete: () -> Void

    func makeUIViewController(context: Context) -> MultiPolaroidPrintAnimationVC {
        MultiPolaroidPrintAnimationVC(entries: entries, onComplete: onComplete)
    }
    func updateUIViewController(_ vc: MultiPolaroidPrintAnimationVC, context: Context) {}
}

final class MultiPolaroidPrintAnimationVC: UIViewController {

    // MARK: Data
    private let entries: [PolaroidEntry]
    private let onComplete: () -> Void

    // MARK: Subviews
    private let dimView     = UIView()
    private var cardViews   = [UIView]()
    private let doneBtn     = UIButton(type: .system)
    private var countBadge: UIVisualEffectView?

    // MARK: Geometry
    private let maxVisible      = 5
    private let polaroidWidth:  CGFloat = 196
    private let imagePadding:   CGFloat = 7
    private let captionStripH:  CGFloat = 38
    private var imageAreaW:     CGFloat { polaroidWidth - imagePadding * 2 }
    // A time lapse batch is always shot in one format
    private var imageAreaH:     CGFloat { imageAreaW / (entries.first?.frameFormat.imageAspect ?? FrameFormat.classic.imageAspect) }
    private var polaroidHeight: CGFloat { imagePadding + imageAreaH + captionStripH }
    private var printPixelSize: CGFloat { max(imageAreaW, imageAreaH) * 4 / 3 * max(traitCollection.displayScale, 2) }

    // Rotations / offsets for each card in the stack (index 0 = printed first = back)
    private let stackRotations: [CGFloat] = [-7, 5, -3, 9, -2]
    private let stackOffsets: [(CGFloat, CGFloat)] = [(2, 4), (-3, 7), (4, 10), (-5, 3), (1, 8)]

    // MARK: Haptics / state
    private let impactLight  = UIImpactFeedbackGenerator(style: .light)
    private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private var animationStarted = false
    private var isDone = false

    // MARK: Init
    init(entries: [PolaroidEntry], onComplete: @escaping () -> Void) {
        self.entries = entries
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Lifecycle
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildHierarchy()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !animationStarted else { return }
        animationStarted = true
        impactLight.prepare()
        impactMedium.prepare()
        startPrinting()
    }

    // MARK: Build views
    private func buildHierarchy() {
        dimView.backgroundColor = .black
        dimView.alpha = 0
        dimView.frame = view.bounds
        dimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(dimView)

        // Cards added in order so card[0] = back, card[last] = front
        let visible = Array(entries.prefix(maxVisible))
        for entry in visible {
            let card = buildCard(for: entry)
            view.addSubview(card)
            cardViews.append(card)
        }

        // Done button
        doneBtn.configuration = .printDone
        doneBtn.alpha = 0
        doneBtn.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(doneBtn)
        doneBtn.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

        // Count badge
        if entries.count > 1 {
            buildCountBadge(count: entries.count)
        }

        NSLayoutConstraint.activate([
            doneBtn.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            doneBtn.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
        ])
    }

    private func buildCard(for entry: PolaroidEntry) -> UIView {
        let card = UIView()
        let packColor: UIColor = {
            if let hex = entry.packColorHex, let c = Color(hex: hex) { return UIColor(c) }
            if let pack = polaPackColors.first(where: { $0.name == entry.packName }) { return UIColor(pack.color) }
            return .white
        }()
        card.backgroundColor = packColor
        card.bounds = CGRect(origin: .zero, size: CGSize(width: polaroidWidth, height: polaroidHeight))
        card.layer.shadowColor   = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.40
        card.layer.shadowRadius  = 9
        card.layer.shadowOffset  = CGSize(width: 0, height: 5)
        card.layer.shadowPath    = UIBezierPath(rect: card.bounds).cgPath

        let imgView = UIImageView(image: entry.thumbnail(maxPixelSize: printPixelSize))
        imgView.contentMode = .scaleAspectFill
        imgView.clipsToBounds = true
        imgView.frame = CGRect(x: imagePadding, y: imagePadding, width: imageAreaW, height: imageAreaH)
        card.addSubview(imgView)

        if !entry.caption.isEmpty {
            let lbl = UILabel()
            lbl.text  = entry.caption
            lbl.font  = UIFont(name: "Bradley Hand", size: 11) ?? .systemFont(ofSize: 11)
            lbl.textColor = UIColor.black.withAlphaComponent(0.7)
            lbl.textAlignment = .center
            lbl.frame = CGRect(x: imagePadding, y: imagePadding + imageAreaH,
                               width: imageAreaW, height: captionStripH)
            card.addSubview(lbl)
        }
        return card
    }

    private func buildCountBadge(count: Int) {
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterialDark))
        blur.layer.cornerRadius = 14
        blur.clipsToBounds = true
        blur.alpha = 0
        blur.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blur)
        countBadge = blur

        let lbl = UILabel()
        lbl.text  = String(format: NSLocalizedString("%d prints", comment: "Count of prints from a time lapse"), count)
        lbl.font  = .systemFont(ofSize: 13, weight: .semibold)
        lbl.textColor = .white
        lbl.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(lbl)

        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            lbl.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -14),
            lbl.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 8),
            lbl.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -8),
            blur.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            blur.bottomAnchor.constraint(equalTo: doneBtn.topAnchor, constant: -16),
        ])
    }

    // MARK: Animation

    private func startPrinting() {
        let midX     = view.safeAreaLayoutGuide.layoutFrame.midX
        let h        = view.bounds.height
        let safeTop  = view.safeAreaInsets.top
        let diY      = max(10, safeTop - 20)
        let startY   = diY - polaroidHeight / 2
        let printEnd = CGPoint(x: midX, y: safeTop + polaroidHeight / 2 + 10)
        let stackCenter = CGPoint(x: midX, y: h / 2 - 50)

        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("Printing", comment: ""))
        // Reduce Motion: the stack fades in where it ends up instead of printing card by card.
        if UIAccessibility.isReduceMotionEnabled {
            for (i, card) in cardViews.enumerated() {
                let offset = stackOffsets[i % stackOffsets.count]
                card.center = CGPoint(x: stackCenter.x + offset.0, y: stackCenter.y + offset.1)
                card.transform = CGAffineTransform(rotationAngle: stackRotations[i % stackRotations.count] * .pi / 180)
                card.alpha = 0
            }
            UIView.animate(withDuration: 0.35) {
                self.cardViews.forEach { $0.alpha = 1 }
                self.dimView.alpha = 0.50
            } completion: { _ in
                self.impactMedium.impactOccurred()
                self.showControls()
            }
            return
        }

        for card in cardViews {
            card.center    = CGPoint(x: midX, y: startY)
            card.transform = .identity
            card.alpha     = 1
        }

        let count = cardViews.count
        for (i, card) in cardViews.enumerated() {
            let delay    = Double(i) * 0.25
            let rotation = stackRotations[i % stackRotations.count]
            let offset   = stackOffsets[i % stackOffsets.count]

            UIView.animate(
                withDuration: 0.60,
                delay: delay,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: 0,
                options: .curveEaseOut
            ) {
                card.center = printEnd
            } completion: { [weak self] _ in
                guard let self else { return }
                self.impactLight.impactOccurred()
                UIView.animate(
                    withDuration: 0.42,
                    delay: 0.04,
                    usingSpringWithDamping: 0.72,
                    initialSpringVelocity: 0.2,
                    options: []
                ) {
                    card.center    = CGPoint(x: stackCenter.x + offset.0, y: stackCenter.y + offset.1)
                    card.transform = CGAffineTransform(rotationAngle: rotation * .pi / 180)
                    if i == 0 { self.dimView.alpha = 0.50 }
                } completion: { [weak self] _ in
                    guard let self else { return }
                    if i == count - 1 {
                        self.impactMedium.impactOccurred()
                        self.showControls()
                    } else {
                        self.impactLight.impactOccurred()
                    }
                }
            }
        }
    }

    private func showControls() {
        let targets: [UIView?] = [countBadge, doneBtn]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            UIAccessibility.post(notification: .screenChanged, argument: self.countBadge ?? self.doneBtn)
        }
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.25) { targets.compactMap { $0 }.forEach { $0.alpha = 1 } }
            return
        }
        for target in targets.compactMap({ $0 }) {
            target.transform = CGAffineTransform(translationX: 0, y: 40)
            UIView.animate(
                withDuration: 0.42,
                delay: 0,
                usingSpringWithDamping: 0.76,
                initialSpringVelocity: 0.2,
                options: []
            ) {
                target.alpha     = 1
                target.transform = .identity
            }
        }
    }

    // MARK: Actions

    @objc private func doneTapped() {
        guard !isDone else { return }
        isDone = true
        impactLight.impactOccurred()
        let h = view.bounds.height

        UIView.animate(withDuration: 0.15) {
            self.doneBtn.alpha    = 0
            self.countBadge?.alpha = 0
            self.dimView.alpha    = 0
        } completion: { _ in
            if UIAccessibility.isReduceMotionEnabled {
                UIView.animate(withDuration: 0.25) {
                    self.cardViews.forEach { $0.alpha = 0 }
                } completion: { _ in
                    self.onComplete()
                }
                return
            }
            UIView.animate(
                withDuration: 0.38,
                delay: 0,
                options: .curveEaseIn
            ) {
                for card in self.cardViews {
                    card.center    = CGPoint(x: 44, y: h)
                    card.transform = CGAffineTransform(scaleX: 0.12, y: 0.12)
                    card.alpha     = 0
                }
            } completion: { _ in
                self.onComplete()
            }
        }
    }
}
