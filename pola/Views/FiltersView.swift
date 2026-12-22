import CoreImage
import SwiftUI

// MARK: - Filter Effect

/// How a film is rendered: at the photo's own size by default, or small and moving for the viewfinder.
nonisolated struct FilmRendering {
    /// Image size relative to a full photo. A few effects are sized in photo pixels (grain, VHS
    /// lines), and average out when a print is shown on screen; this gives a small image that look.
    var detailScale: CGFloat = 1
    /// Offset into the noise, so grain moves from frame to frame.
    var grainShift: CGPoint = .zero
    /// Fixes where glitches fall; `nil` picks a new place for every photo.
    var glitchSeed: Double? = nil
}

nonisolated enum FilmFilterEffect {
    case chrome   // FLÄRN — Kodachrome-inspired pushed contrast
    case warm     // SOLVA — warm analog, Ektar-like
    case sepia    // BRÖKK — old Polaroid SX-70, heavy fade
    case cool     // VYLUR — cross-processed, cyan/purple cast
    case noir     // GRÅLT — silver-gelatin B&W, heavy grain
    case lomur    // LÖMUR — false-color thermal imaging
    case dreki    // DREKI — infrared film
    case skrim    // SKRÍM — horror VHS
    case frosinn  // FROSINN — cyanotype / blueprint
    case nott     // NÓTT — lo-fi night vision
    case roda     // RÖDA — overexposed warm instant print with colour fringing
    case lilja    // LILJA — modern Polaroid colour film, lavender shadows
    case skift    // SKIFT — RGB split glitch
    // Film drop 3. Names and swatches are proposals awaiting Giuseppe's confirmation.
    case glod     // GLÖD — tungsten night film with red-orange halation
    case forn     // FÖRN — expired colour film
    case tinn     // TINN — wet-plate tintype
    case prikk    // PRIKK — newsprint CMYK halftone

    private static let instantWarmKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "instantWarmKernel", fromMetalLibraryData: data)
    }()

    private static let instantLavenderKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "instantLavenderKernel", fromMetalLibraryData: data)
    }()

    private static let rgbSplitKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "rgbSplitKernel", fromMetalLibraryData: data)
    }()

    private static let fringeKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "vintageLensKernel", fromMetalLibraryData: data)
    }()

    private static let thermalKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "thermalKernel", fromMetalLibraryData: data)
    }()

    private static let cyanotypeKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "cyanotypeKernel", fromMetalLibraryData: data)
    }()

    private static let nightVisionKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "nightVisionKernel", fromMetalLibraryData: data)
    }()

    private static let tungstenNightKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "tungstenNightKernel", fromMetalLibraryData: data)
    }()

    private static let halationSourceKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "halationSourceKernel", fromMetalLibraryData: data)
    }()

    private static let expiredFilmKernel: CIColorKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIColorKernel(functionName: "expiredFilmKernel", fromMetalLibraryData: data)
    }()

    private static let wetPlateKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "wetPlateKernel", fromMetalLibraryData: data)
    }()

    private static let halftoneKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "halftoneKernel", fromMetalLibraryData: data)
    }()

    private static let vhsKernel: CIKernel? = {
        guard let data = PolaroidKernels.data else { return nil }
        return try? CIKernel(functionName: "vhsKernel", fromMetalLibraryData: data)
    }()

    func apply(to image: UIImage) -> UIImage {
        FilmPipeline.apply(to: image, film: self, lens: nil)
    }

    func apply(to input: CIImage, rendering: FilmRendering = FilmRendering()) -> CIImage {
        guard let graded = colorGraded(input, rendering: rendering) else { return input }
        var result = graded
        if let lift = shadowLift {
            result = fadeFilm(result, lift: lift) ?? result
        }
        if let grain = grainContrast {
            result = addFilmGrain(result, contrast: grain, rendering: rendering) ?? result
        }
        if let strength = vignetteStrength {
            result = addVignette(result, strength: strength, radius: vignetteRadius) ?? result
        }
        if appliesGloom {
            result = addGloom(result, radius: 5 * rendering.detailScale) ?? result
        }
        // Never let an effect change the photo's size.
        return result.cropped(to: input.extent)
    }

    private var shadowLift: CGFloat? {
        switch self {
        case .chrome: return 0.04
        case .warm:   return 0.04
        case .sepia:  return 0.07
        case .cool:   return 0.03
        case .noir:   return 0.0
        case .lomur, .dreki, .skrim, .frosinn, .nott, .roda, .lilja, .skift: return nil
        // The new kernels do their own fade and grain.
        case .glod, .forn, .tinn, .prikk: return nil
        }
    }

    private var grainContrast: CGFloat? {
        switch self {
        case .chrome:  return 0.75
        case .warm:    return 0.65
        case .sepia:   return 0.80
        case .cool:    return 0.72
        case .noir:    return 1.10
        case .skrim:   return 1.40
        case .nott:    return 1.60
        case .roda:    return 0.70
        case .lilja:   return 0.60
        case .skift:   return 0.90
        case .glod:    return 0.7
        case .lomur, .dreki, .frosinn, .forn, .tinn, .prikk: return nil
        }
    }

    private var vignetteStrength: CGFloat? {
        switch self {
        case .chrome:  return 1.2
        case .warm:    return 0.9
        case .sepia:   return 1.4
        case .cool:    return 1.2
        case .noir:    return 1.8
        case .lomur:   return 0.8
        case .nott:    return 2.0
        case .roda:    return 0.6
        // LILJA's kernel does its own lavender falloff.
        case .glod:    return 0.7
        case .forn:    return 0.5
        case .dreki, .skrim, .frosinn, .lilja, .skift, .tinn, .prikk: return nil
        }
    }

    private var vignetteRadius: CGFloat {
        switch self {
        case .nott: return 1.5
        default:    return 1.75
        }
    }

    private var appliesGloom: Bool {
        if case .skrim = self { return true }
        return false
    }

    private func fadeFilm(_ input: CIImage, lift: CGFloat) -> CIImage? {
        guard lift > 0,
              let matrix = CIFilter(name: "CIColorMatrix") else { return input }
        let scale = 1.0 - lift
        matrix.setValue(input, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: scale, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: scale, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: scale, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0,     w: 1), forKey: "inputAVector")
        matrix.setValue(CIVector(x: lift, y: lift, z: lift, w: 0), forKey: "inputBiasVector")
        return matrix.outputImage
    }

    /// One noise sample per pixel of a full photo. Shown on screen, several of those pixels average
    /// into one, which softens the grain but keeps the slight brightening it adds, so a small image
    /// averages as many samples instead of just weakening the grain.
    private func addFilmGrain(_ input: CIImage, contrast: CGFloat, rendering: FilmRendering) -> CIImage? {
        let scale = max(rendering.detailScale, 0.1)
        let samples = min(8, max(1, Int((1 / (scale * scale)).rounded())))
        guard var result = blendGrain(input, contrast: contrast, shift: rendering.grainShift) else { return input }
        for index in 1..<samples {
            let shift = CGPoint(x: rendering.grainShift.x - CGFloat(index * 61), y: rendering.grainShift.y - CGFloat(index * 37))
            guard let next = blendGrain(input, contrast: contrast, shift: shift) else { return result }
            result = next.applyingFilter("CIMix", parameters: [
                kCIInputBackgroundImageKey: result,
                kCIInputAmountKey: 1 / CGFloat(index + 1),
            ])
        }
        return result
    }

    private func blendGrain(_ input: CIImage, contrast: CGFloat, shift: CGPoint) -> CIImage? {
        guard let noiseFilter = CIFilter(name: "CIRandomGenerator"),
              let rawNoise = noiseFilter.outputImage else { return nil }
        let cropped = rawNoise
            .transformed(by: CGAffineTransform(translationX: shift.x, y: shift.y))
            .cropped(to: input.extent)
        guard let controls = CIFilter(name: "CIColorControls") else { return nil }
        controls.setValue(cropped, forKey: kCIInputImageKey)
        controls.setValue(0.0,      forKey: kCIInputSaturationKey)
        controls.setValue(contrast, forKey: kCIInputContrastKey)
        guard let grain = controls.outputImage else { return nil }
        guard let blend = CIFilter(name: "CISoftLightBlendMode") else { return nil }
        blend.setValue(grain, forKey: kCIInputImageKey)
        blend.setValue(input, forKey: kCIInputBackgroundImageKey)
        return blend.outputImage
    }

    private func addVignette(_ input: CIImage, strength: CGFloat, radius: CGFloat) -> CIImage? {
        guard let vignette = CIFilter(name: "CIVignette") else { return input }
        vignette.setValue(input,    forKey: kCIInputImageKey)
        vignette.setValue(strength, forKey: kCIInputIntensityKey)
        vignette.setValue(radius,   forKey: kCIInputRadiusKey)
        return vignette.outputImage
    }

    // CIGloom blurs, so it samples past the edges and grows the extent: clamp first so the
    // borders don't fade to transparent, then crop back to the original frame.
    private func addGloom(_ input: CIImage, radius: CGFloat) -> CIImage? {
        guard let gloom = CIFilter(name: "CIGloom") else { return input }
        gloom.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        gloom.setValue(radius, forKey: kCIInputRadiusKey)
        gloom.setValue(0.4,   forKey: kCIInputIntensityKey)
        return gloom.outputImage?.cropped(to: input.extent)
    }

    private func applyColorKernel(_ kernel: CIColorKernel?, to input: CIImage) -> CIImage {
        guard let kernel else { return input }
        return kernel.apply(extent: input.extent, roiCallback: { _, rect in rect }, arguments: [input]) ?? input
    }

    private func applyVHS(to input: CIImage, detailScale: CGFloat) -> CIImage {
        guard let kernel = Self.vhsKernel else { return input }
        let bleed: CGFloat = 4
        return kernel.apply(
            extent: input.extent,
            roiCallback: { _, rect in rect.insetBy(dx: -bleed, dy: 0) },
            arguments: [input, detailScale]
        ) ?? input
    }

    private func liftBlacks(_ input: CIImage, by lift: CGFloat) -> CIImage? {
        guard let matrix = CIFilter(name: "CIColorMatrix") else { return input }
        let scale = 1.0 - lift
        matrix.setValue(input, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(x: scale, y: 0, z: 0, w: 0), forKey: "inputRVector")
        matrix.setValue(CIVector(x: 0, y: scale, z: 0, w: 0), forKey: "inputGVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: scale, w: 0), forKey: "inputBVector")
        matrix.setValue(CIVector(x: 0, y: 0, z: 0,     w: 1), forKey: "inputAVector")
        matrix.setValue(CIVector(x: lift, y: lift, z: lift, w: 0), forKey: "inputBiasVector")
        return matrix.outputImage
    }

    private func colorGraded(_ input: CIImage, rendering: FilmRendering) -> CIImage? {
        switch self {
        case .chrome:
            guard let chrome   = CIFilter(name: "CIPhotoEffectChrome"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            chrome.setValue(input, forKey: kCIInputImageKey)
            guard let out = chrome.outputImage else { return input }
            controls.setValue(out, forKey: kCIInputImageKey)
            controls.setValue(1.08, forKey: kCIInputContrastKey)
            controls.setValue(1.06, forKey: kCIInputSaturationKey)
            return controls.outputImage ?? out

        case .warm:
            guard let temp     = CIFilter(name: "CITemperatureAndTint"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            temp.setValue(input, forKey: kCIInputImageKey)
            temp.setValue(CIVector(x: 6500, y: 0),  forKey: "inputNeutral")
            temp.setValue(CIVector(x: 5000, y: 20), forKey: "inputTargetNeutral")
            guard let out = temp.outputImage else { return input }
            controls.setValue(out, forKey: kCIInputImageKey)
            controls.setValue(0.92, forKey: kCIInputSaturationKey)
            controls.setValue(0.03, forKey: kCIInputBrightnessKey)
            return controls.outputImage ?? out

        case .sepia:
            guard let f        = CIFilter(name: "CISepiaTone"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            f.setValue(input, forKey: kCIInputImageKey)
            f.setValue(0.88,  forKey: kCIInputIntensityKey)
            guard let out = f.outputImage else { return input }
            controls.setValue(out, forKey: kCIInputImageKey)
            controls.setValue(0.90, forKey: kCIInputContrastKey)
            return controls.outputImage ?? out

        case .cool:
            guard let matrix   = CIFilter(name: "CIColorMatrix"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            matrix.setValue(input, forKey: kCIInputImageKey)
            matrix.setValue(CIVector(x: 0.82, y: 0, z: 0, w: 0), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0, y: 0.94, z: 0, w: 0), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 1.28, w: 0), forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 0,    w: 1), forKey: "inputAVector")
            guard let out = matrix.outputImage else { return input }
            controls.setValue(out, forKey: kCIInputImageKey)
            controls.setValue(1.12, forKey: kCIInputSaturationKey)
            return controls.outputImage ?? out

        case .noir:
            guard let noir     = CIFilter(name: "CIPhotoEffectNoir"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            noir.setValue(input, forKey: kCIInputImageKey)
            guard let out = noir.outputImage else { return input }
            controls.setValue(out, forKey: kCIInputImageKey)
            controls.setValue(1.18, forKey: kCIInputContrastKey)
            return controls.outputImage ?? out

        case .lomur:
            guard let mono = CIFilter(name: "CIPhotoEffectMono") else { return input }
            mono.setValue(input, forKey: kCIInputImageKey)
            guard let monoOut = mono.outputImage else { return input }
            return applyColorKernel(Self.thermalKernel, to: monoOut)

        case .dreki:
            guard let matrix = CIFilter(name: "CIColorMatrix") else { return input }
            matrix.setValue(input, forKey: kCIInputImageKey)
            matrix.setValue(CIVector(x: 0.1, y: 1.2, z: 0.3, w: 0), forKey: "inputRVector")
            matrix.setValue(CIVector(x: 0,   y: 0.4, z: 0,   w: 0), forKey: "inputGVector")
            matrix.setValue(CIVector(x: 0,   y: 0,   z: 0.5, w: 0), forKey: "inputBVector")
            matrix.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
            guard let matrixOut = matrix.outputImage else { return input }

            guard let controls = CIFilter(name: "CIColorControls") else { return matrixOut }
            controls.setValue(matrixOut, forKey: kCIInputImageKey)
            controls.setValue(0.3,   forKey: kCIInputSaturationKey)
            controls.setValue(1.15, forKey: kCIInputContrastKey)
            guard let controlsOut = controls.outputImage else { return matrixOut }

            guard let fade = CIFilter(name: "CIPhotoEffectFade") else { return controlsOut }
            fade.setValue(controlsOut, forKey: kCIInputImageKey)
            guard let faded = fade.outputImage else { return controlsOut }

            guard let dissolve = CIFilter(name: "CIDissolveTransition") else { return controlsOut }
            dissolve.setValue(controlsOut, forKey: kCIInputImageKey)
            dissolve.setValue(faded,       forKey: kCIInputTargetImageKey)
            dissolve.setValue(0.5,         forKey: kCIInputTimeKey)
            guard let blended = dissolve.outputImage else { return controlsOut }

            guard let vignette = CIFilter(name: "CIVignette") else { return blended }
            vignette.setValue(blended, forKey: kCIInputImageKey)
            vignette.setValue(1.1,     forKey: kCIInputIntensityKey)
            vignette.setValue(2.0,     forKey: kCIInputRadiusKey)
            guard let vignetted = vignette.outputImage else { return blended }

            return liftBlacks(vignetted, by: 0.05) ?? vignetted

        case .skrim:
            guard let temp     = CIFilter(name: "CITemperatureAndTint"),
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            temp.setValue(input, forKey: kCIInputImageKey)
            temp.setValue(CIVector(x: 6500, y: 0),    forKey: "inputNeutral")
            temp.setValue(CIVector(x: 6500, y: -80),  forKey: "inputTargetNeutral")
            guard let tempOut = temp.outputImage else { return input }
            controls.setValue(tempOut, forKey: kCIInputImageKey)
            controls.setValue(1.3,    forKey: kCIInputSaturationKey)
            controls.setValue(0.95,   forKey: kCIInputContrastKey)
            controls.setValue(-0.05,  forKey: kCIInputBrightnessKey)
            guard let graded = controls.outputImage else { return tempOut }
            return applyVHS(to: graded, detailScale: rendering.detailScale)

        case .frosinn:
            guard let mono = CIFilter(name: "CIPhotoEffectMono") else { return input }
            mono.setValue(input, forKey: kCIInputImageKey)
            guard let monoOut = mono.outputImage else { return input }
            var result = applyColorKernel(Self.cyanotypeKernel, to: monoOut)
            guard let controls = CIFilter(name: "CIColorControls") else { return result }
            controls.setValue(result, forKey: kCIInputImageKey)
            controls.setValue(1.05, forKey: kCIInputContrastKey)
            result = controls.outputImage ?? result
            return result

        case .nott:
            return applyColorKernel(Self.nightVisionKernel, to: input)

        case .roda:
            let fringed = chromaticFringe(input, amount: 0.012)
            let graded = applyColorKernel(Self.instantWarmKernel, to: fringed)
            return softGlow(graded, blur: 0.0015, bloomRadius: 0.02, intensity: 0.35)

        case .lilja:
            guard let kernel = Self.instantLavenderKernel else { return input }
            let extent = input.extent
            let graded = kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect },
                arguments: [input, CIVector(x: extent.midX, y: extent.midY), hypot(extent.width, extent.height) / 2]
            ) ?? input
            return softGlow(graded, blur: 0.002, bloomRadius: 0.03, intensity: 0.25)

        case .skift:
            guard let kernel = Self.rgbSplitKernel,
                  let controls = CIFilter(name: "CIColorControls") else { return input }
            controls.setValue(input, forKey: kCIInputImageKey)
            controls.setValue(1.15, forKey: kCIInputSaturationKey)
            controls.setValue(1.08, forKey: kCIInputContrastKey)
            let punchy = controls.outputImage ?? input
            // Sized off the short side so the split looks the same on thumbnails and full photos.
            let extent = input.extent
            let shortSide = min(extent.width, extent.height)
            let split = shortSide * 0.009
            let tearWidth = shortSide * 0.05
            let pad = split * 3 + tearWidth + 2
            return kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect.insetBy(dx: -pad, dy: -pad) },
                arguments: [
                    punchy.clampedToExtent(),
                    CIVector(x: split, y: split * 0.35),
                    max(2, shortSide * 0.025),
                    tearWidth,
                    rendering.glitchSeed ?? Double.random(in: 0...1000),
                ]
            ) ?? punchy

        case .glod:
            return halation(input)

        case .forn:
            guard let kernel = Self.expiredFilmKernel else { return input }
            let extent = input.extent
            let shortSide = min(extent.width, extent.height)
            return kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect },
                arguments: [input, CIVector(cgRect: extent), max(1, shortSide / 450)]
            ) ?? input

        case .tinn:
            guard let kernel = Self.wetPlateKernel else { return input }
            let extent = input.extent
            let shortSide = min(extent.width, extent.height)
            let swirl = shortSide * 0.02
            let pad = ceil(swirl * 0.6) + 2
            return kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect.insetBy(dx: -pad, dy: -pad) },
                arguments: [
                    input.clampedToExtent(),
                    CIVector(x: extent.midX, y: extent.midY),
                    hypot(extent.width, extent.height) / 2,
                    swirl,
                    max(1, shortSide / 30),
                ]
            ) ?? input

        case .prikk:
            guard let kernel = Self.halftoneKernel else { return input }
            let extent = input.extent
            // About 110 dots across the short side, whatever the resolution.
            let cell = max(1, min(extent.width, extent.height) / 110)
            let pad = ceil(cell) + 2
            return kernel.apply(
                extent: extent,
                roiCallback: { _, rect in rect.insetBy(dx: -pad, dy: -pad) },
                arguments: [input.clampedToExtent(), cell]
            ) ?? input
        }
    }

    /// GLÖD: the cool night grade, then the brightest highlights blurred, tinted red-orange and
    /// screened back on, the way light bounces off the back of a film without an anti-halation layer.
    private func halation(_ input: CIImage) -> CIImage {
        let graded = applyColorKernel(Self.tungstenNightKernel, to: input)
        guard let source = Self.halationSourceKernel?.apply(
            extent: input.extent, roiCallback: { _, rect in rect }, arguments: [input, 0.66]
        ) else { return graded }
        let extent = input.extent
        let shortSide = min(extent.width, extent.height)
        let tight = source.clampedToExtent().applyingGaussianBlur(sigma: shortSide * 0.006)
        let wide = source.clampedToExtent().applyingGaussianBlur(sigma: shortSide * 0.025)
        let glow = tight.applyingFilter("CIAdditionCompositing", parameters: [
            kCIInputBackgroundImageKey: wide.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.9, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.9, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.9, w: 0),
            ]),
        ]).cropped(to: extent)
        return glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: graded])
            .cropped(to: extent)
    }

    /// Lateral colour fringing with no barrel bulge: red spreads outward, blue inward.
    private func chromaticFringe(_ input: CIImage, amount: CGFloat) -> CIImage {
        guard let kernel = Self.fringeKernel else { return input }
        let extent = input.extent
        let radius = hypot(extent.width, extent.height) / 2
        let pad = ceil(radius * amount) + 2
        return kernel.apply(
            extent: extent,
            roiCallback: { _, _ in extent.insetBy(dx: -pad, dy: -pad) },
            arguments: [input.clampedToExtent(), CIVector(x: extent.midX, y: extent.midY), radius, 0.0, amount]
        ) ?? input
    }

    /// Soft focus plus a highlight bloom, sized relative to the image's short side.
    private func softGlow(_ input: CIImage, blur: CGFloat, bloomRadius: CGFloat, intensity: CGFloat) -> CIImage {
        let extent = input.extent
        let shortSide = min(extent.width, extent.height)
        let softened = input.clampedToExtent().applyingGaussianBlur(sigma: shortSide * blur)
        guard let bloom = CIFilter(name: "CIBloom") else { return softened.cropped(to: extent) }
        bloom.setValue(softened,               forKey: kCIInputImageKey)
        bloom.setValue(shortSide * bloomRadius, forKey: kCIInputRadiusKey)
        bloom.setValue(intensity,              forKey: kCIInputIntensityKey)
        return (bloom.outputImage ?? softened).cropped(to: extent)
    }
}

// MARK: - Model

struct FilmFilter: Identifiable {
    let id = UUID()
    let name: String
    let color: Color
    let imageName: String?
    let effect: FilmFilterEffect?
    var isFree: Bool = false
    var isNew: Bool = false

    var previewSaturation: Double {
        guard let effect else { return 1.0 }
        switch effect {
        case .noir:    return 0.2
        case .cool:    return 1.1
        case .frosinn: return 0.4
        case .nott:    return 0.3
        case .lomur:   return 1.2
        case .roda:    return 1.2
        case .lilja:   return 0.85
        case .glod:    return 1.1
        case .forn:    return 0.75
        case .tinn:    return 0.0
        case .prikk:   return 1.15
        default:       return 1.0
        }
    }

    var previewTintColor: Color? {
        guard effect != nil else { return nil }
        return color
    }
}

let filmFilters: [FilmFilter] = [
    FilmFilter(name: "FLÄRN", color: Color(red: 0.95, green: 0.78, blue: 0.12), imageName: "filter_flarn", effect: .chrome),
    FilmFilter(name: "SOLVA", color: Color(red: 0.96, green: 0.72, blue: 0.54), imageName: "filter_solva", effect: .warm, isFree: true),
    FilmFilter(name: "BRÖKK", color: Color(red: 0.78, green: 0.43, blue: 0.22), imageName: "filter_brokk", effect: .sepia),
    FilmFilter(name: "VYLUR", color: Color(red: 0.68, green: 0.27, blue: 0.82), imageName: "filter_vylur", effect: .cool),
    FilmFilter(name: "GRÅLT", color: Color(red: 0.28, green: 0.28, blue: 0.28), imageName: "filter_gralt", effect: .noir),
    // Proposed name and swatch; awaiting confirmation.
    FilmFilter(name: "GLÖD", color: Color(red: 0.95, green: 0.36, blue: 0.16), imageName: nil, effect: .glod, isNew: true),
    // Proposed name and swatch; awaiting confirmation.
    FilmFilter(name: "FÖRN", color: Color(red: 0.80, green: 0.55, blue: 0.66), imageName: nil, effect: .forn, isNew: true),
]

let instantFilters: [FilmFilter] = [
    FilmFilter(name: "RÖDA",  color: Color(red: 0.88, green: 0.22, blue: 0.14), imageName: nil, effect: .roda),
    FilmFilter(name: "LILJA", color: Color(red: 0.74, green: 0.64, blue: 0.88), imageName: nil, effect: .lilja),
]

let weirdFilters: [FilmFilter] = [
    FilmFilter(name: "LÖMUR",  color: Color(red: 1.0,  green: 0.45, blue: 0.0),  imageName: nil, effect: .lomur),
    FilmFilter(name: "DREKI",  color: Color(red: 0.95, green: 0.85, blue: 0.90), imageName: nil, effect: .dreki),
    FilmFilter(name: "SKRÍM",  color: Color(red: 0.15, green: 0.75, blue: 0.35), imageName: nil, effect: .skrim),
    FilmFilter(name: "FROSINN", color: Color(red: 0.1, green: 0.35, blue: 0.75),  imageName: nil, effect: .frosinn),
    FilmFilter(name: "NÓTT",   color: Color(red: 0.18, green: 0.88, blue: 0.42), imageName: nil, effect: .nott),
    FilmFilter(name: "SKIFT",  color: Color(red: 0.95, green: 0.20, blue: 0.62), imageName: nil, effect: .skift),
    // Proposed names and swatches; awaiting confirmation.
    FilmFilter(name: "TINN",   color: Color(red: 0.45, green: 0.42, blue: 0.37), imageName: nil, effect: .tinn, isNew: true),
    FilmFilter(name: "PRIKK",  color: Color(red: 0.16, green: 0.60, blue: 0.86), imageName: nil, effect: .prikk, isNew: true),
]

let allFilters: [FilmFilter] = filmFilters + instantFilters + weirdFilters

/// Every film stock applied to `image`, keyed by stock name. Shared by the Filters sheet,
/// onboarding and the camera's film strip so all show the same previews. Renders off the main
/// actor, since these run during sheet and page transitions.
func renderFilmStockPreviews(from image: UIImage) async -> [String: UIImage] {
    let stocks = allFilters.compactMap { filter in filter.effect.map { (name: filter.name, effect: $0) } }
    return await FilmStockPreviews.render(stocks, from: image)
}

nonisolated enum FilmStockPreviews {
    @concurrent
    static func render(_ stocks: [(name: String, effect: FilmFilterEffect)], from image: UIImage) async -> [String: UIImage] {
        var previews: [String: UIImage] = [:]
        for stock in stocks {
            previews[stock.name] = stock.effect.apply(to: image)
        }
        return previews
    }

    /// `film` on a small photo, with grain and lines sized as they look on a full print.
    @concurrent
    static func renderPrint(_ film: FilmFilterEffect?, lens: Lens? = nil, from image: UIImage) async -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        let shortSide = min(input.extent.width, input.extent.height)
        let result = FilmPipeline.apply(to: input, film: film, lens: lens, orientation: .up,
                                        rendering: .live(shortSide: shortSide, isStill: true))
        guard let cgImage = FilmPipeline.context.createCGImage(result, from: input.extent) else { return image }
        return UIImage(cgImage: cgImage)
    }

    /// `film` seen through each lens, keyed by lens name.
    @concurrent
    static func renderLenses(film: FilmFilterEffect?, from image: UIImage) async -> [String: UIImage] {
        var previews: [String: UIImage] = [:]
        for lens in Lens.allCases {
            previews[lens.name] = FilmPipeline.apply(to: image, film: film, lens: lens)
        }
        return previews
    }
}

extension FilmFilter {
    func isLocked(for premium: PremiumManager) -> Bool {
        !isFree && !premium.isPremium
    }
}

/// Bump `latestDropID` whenever a new filter pack ships so the NEW badges and the FILM dot reappear.
enum FilmDrops {
    static let latestDropID = 3
    static let seenKey = "seenFilmDropID"
}

func filmFilter(named name: String?) -> FilmFilter? {
    guard let name else { return nil }
    return allFilters.first { $0.name == name }
}

// MARK: - Pack Model

struct PolaPackColor: Identifiable {
    let id = UUID()
    let name: String
    let color: Color
    var isFree: Bool = false

    func isLocked(for premium: PremiumManager) -> Bool {
        !isFree && !premium.isPremium
    }
}

let polaPackColors: [PolaPackColor] = [
    PolaPackColor(name: "FLÄRN", color: Color(red: 0.95, green: 0.78, blue: 0.12)),
    PolaPackColor(name: "SOLVA", color: Color(red: 0.96, green: 0.72, blue: 0.54), isFree: true),
    PolaPackColor(name: "BRÖKK", color: Color(red: 0.78, green: 0.43, blue: 0.22)),
    PolaPackColor(name: "VYLUR", color: Color(red: 0.68, green: 0.27, blue: 0.82)),
    PolaPackColor(name: "GRÅLT", color: Color(red: 0.28, green: 0.28, blue: 0.28)),
]

// MARK: - FiltersView

struct FiltersView: View {
    @Binding var selectedFilterName: String?
    @Binding var selectedLens: Lens?
    @Binding var selectedPackName: String?
    @Binding var selectedFrameFormatRaw: String
    var onPaywallRequested: ((PaywallContext) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(PremiumManager.self) private var premium
    @AppStorage(FilmDrops.seenKey) private var seenDropID = 0

    private let referenceImage: UIImage? = UIImage(named: "filter_reference")
    @State private var filterPreviews: [String: UIImage] = [:]
    // Keyed by lens name, with "" for no lens; each shows the selected film through that lens.
    @State private var lensPreviews: [String: UIImage] = [:]
    // Captured on open so NEW badges stay visible for this visit even though we mark the drop as seen.
    @State private var showNewBadges = false

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12), count: horizontalSizeClass == .regular ? 4 : 3)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(LocalizedStringKey(premium.isPremium
                         ? "Pick a stock to give your prints an analog film look."
                         : "Tap any stock to preview it in the viewfinder. SOLVA is on the house."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)

                    // Pack names are product names and stay in English, like the stock names.
                    Text(verbatim: "Classic Film")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)

                    filterGrid(for: filmFilters, includeOriginal: true)

                    sectionHeader("Instant Film", filters: instantFilters)

                    filterGrid(for: instantFilters, includeOriginal: false)

                    sectionHeader("Weird Film", filters: weirdFilters)

                    filterGrid(for: weirdFilters, includeOriginal: false)

                    HStack(spacing: 8) {
                        Text("Lens")
                            .font(.headline)
                        if showNewBadges && Lens.allCases.contains(where: \.isNew) {
                            NewBadge()
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)

                    Text("Grain and vintage optics, stacked on top of any film.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, -12)

                    lensGrid

                    Text("Frame")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)

                    frameRow

                    Text("Format")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 20)

                    formatRow
                }
                .padding(.bottom, 24)
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.large)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            showNewBadges = seenDropID < FilmDrops.latestDropID
            seenDropID = FilmDrops.latestDropID
        }
        .task {
            await generatePreviews()
        }
    }

    // Pack names are product names and stay in English, like the stock names.
    private func sectionHeader(_ title: String, filters: [FilmFilter]) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.headline)
            if showNewBadges && filters.contains(where: \.isNew) {
                NewBadge()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 20)
    }

    private func filterGrid(for filters: [FilmFilter], includeOriginal: Bool) -> some View {
        LazyVGrid(columns: columns, spacing: 16) {
            if includeOriginal {
                originalCell
            }

            ForEach(filters) { filter in
                let isSelected = selectedFilterName == filter.name
                let locked = filter.isLocked(for: premium)
                Button {
                    // Locked stocks can still be picked: the viewfinder previews them and the
                    // shutter asks to unlock, so people see the look before being asked to pay.
                    if locked && !isSelected {
                        Analytics.track(.lockedFilterPreviewed, ["filter": filter.name])
                    }
                    selectedFilterName = isSelected ? nil : filter.name
                    dismiss()
                } label: {
                    FilterItemCell(
                        name: filter.name,
                        color: filter.color,
                        imageName: filter.imageName,
                        isSelected: isSelected,
                        locked: locked,
                        showNewBadge: showNewBadges && filter.isNew,
                        showFreeBadge: filter.isFree && !premium.isPremium,
                        previewImage: filterPreviews[filter.name]
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
    }

    private var lensGrid: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            lensCell(nil)
            ForEach(Lens.allCases) { lens in
                lensCell(lens)
            }
        }
        .padding(.horizontal, 16)
    }

    // Unlike film stocks, picking a lens keeps the sheet open so it can be paired with a stock.
    private func lensCell(_ lens: Lens?) -> some View {
        let isSelected = selectedLens == lens
        let locked = lens?.isLocked(for: premium) ?? false
        return Button {
            if let lens, locked, !isSelected {
                Analytics.track(.lockedFilterPreviewed, ["filter": lens.name])
            }
            selectedLens = lens
        } label: {
            FilterItemCell(
                name: lens?.name ?? NSLocalizedString("No lens", comment: ""),
                color: lens?.color ?? .secondary,
                imageName: lens == nil ? "filter_reference" : nil,
                isSelected: isSelected,
                locked: locked,
                showNewBadge: showNewBadges && lens?.isNew == true,
                previewImage: lensPreviews[lens?.name ?? ""]
            )
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: selectedLens)
    }

    private var frameRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                frameSwatch(name: nil, color: .white, locked: false)
                ForEach(polaPackColors) { pack in
                    frameSwatch(name: pack.name, color: pack.color, locked: pack.isLocked(for: premium))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
        }
    }

    private var formatRow: some View {
        HStack(spacing: 10) {
            ForEach(FrameFormat.allCases) { format in
                formatChip(format)
            }
        }
        .padding(.horizontal, 20)
    }

    private func formatChip(_ format: FrameFormat) -> some View {
        let isSelected = selectedFrameFormatRaw == format.rawValue
        let locked = !format.isFree && !premium.isPremium
        return Button {
            if locked {
                onPaywallRequested?(.feature(.frameFormats))
            } else {
                selectedFrameFormatRaw = format.rawValue
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Miniature polaroid in the format's proportions
                    let height: CGFloat = 46
                    let width = min(56, height * format.frameAspect)
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color(.systemGray4))
                            .padding([.horizontal, .top], 3)
                        Color.clear.frame(height: 8)
                    }
                    .frame(width: width, height: width / format.frameAspect)
                    .background(.white)
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 2)

                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 58)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                )

                Text(LocalizedStringKey(format.displayName))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(locked ? .secondary : .primary)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected { SelectionCheckmark().offset(x: 4, y: -4) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LocalizedStringKey(format.displayName)))
        .accessibilityValue(Text(LocalizedStringKey(locked ? "Locked" : "")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selectedFrameFormatRaw)
    }

    private func frameSwatch(name: String?, color: Color, locked: Bool) -> some View {
        let isSelected = selectedPackName == name
        return Button {
            if locked {
                onPaywallRequested?(.feature(.frameColors))
            } else {
                selectedPackName = name
            }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(color)
                        .frame(width: 44, height: 54)
                        .overlay(alignment: .top) {
                            Rectangle()
                                .fill(Color(.systemGray4))
                                .frame(width: 36, height: 36)
                                .padding(.top, 4)
                        }
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                            .offset(y: -6)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
                        .padding(-4)
                )

                Text(name ?? NSLocalizedString("Classic", comment: ""))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(locked ? .secondary : .primary)
                    .lineLimit(1)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected { SelectionCheckmark().offset(x: 6, y: -6) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name ?? NSLocalizedString("Classic", comment: "")))
        .accessibilityValue(Text(LocalizedStringKey(locked ? "Locked" : "")))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: selectedPackName)
    }

    private var originalCell: some View {
        let isSelected = selectedFilterName == nil
        return Button {
            selectedFilterName = nil
            dismiss()
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    if let ref = referenceImage {
                        Image(uiImage: ref)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                    } else {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.systemGray5))
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }

                    if isSelected {
                        VStack {
                            HStack {
                                Spacer()
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                                    .background(.white, in: .circle)
                                    .padding(6)
                            }
                            Spacer()
                        }
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(isSelected ? Color.blue : .clear, lineWidth: 3)
                )

                Text("Original")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
    }

    private func generatePreviews() async {
        guard let ref = referenceImage else { return }
        let size = CGSize(width: 240, height: 240)
        let small = ref.preparingThumbnail(of: size) ?? ref
        let previews = await renderFilmStockPreviews(from: small)
        filterPreviews = previews

        let film = filmFilter(named: selectedFilterName)?.effect
        var lensed = await FilmStockPreviews.renderLenses(film: film, from: small)
        lensed[""] = previews[selectedFilterName ?? ""] ?? small
        lensPreviews = lensed
    }
}

/// Marks the selected item with a shape as well as a coloured border (Differentiate Without Colour).
struct SelectionCheckmark: View {
    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 16, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.black, .white)
            .padding(3)
            .accessibilityHidden(true)
    }
}

struct NewBadge: View {
    var body: some View {
        Text("NEW")
            .font(.system(size: 9, weight: .heavy).width(.expanded))
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(red: 1.0, green: 0.8, blue: 0.3), in: Capsule())
    }
}

#Preview {
    FiltersView(selectedFilterName: .constant(nil), selectedLens: .constant(nil), selectedPackName: .constant(nil), selectedFrameFormatRaw: .constant("classic"))
        .environment(PremiumManager.shared)
}
