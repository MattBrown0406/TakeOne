import AVFoundation
import CoreImage
import Vision
import UIKit
import ImageIO

/// The camera monitor and the timeline use the same color and portrait treatment.
final class FrameRenderer {
    static let context = CIContext(options: [.cacheIntermediates: false])
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()

    func apply(_ grade: Grade, to input: CIImage) -> CIImage {
        let bounds = input.extent
        var image = input
        if grade.blur > 0.01 {
            let scale = min(1, 512 / max(bounds.width, bounds.height))
            let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if (try? VNImageRequestHandler(ciImage: small, options: [:]).perform([segmentation])) != nil,
               let pixel = segmentation.results?.first?.pixelBuffer {
                let mask = CIImage(cvPixelBuffer: pixel)
                let fitted = mask.transformed(by: CGAffineTransform(scaleX: bounds.width / mask.extent.width, y: bounds.height / mask.extent.height))
                    .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
                let background = input.clampedToExtent().applyingGaussianBlur(sigma: CGFloat(grade.blur) * min(bounds.width, bounds.height) * 0.018).cropped(to: bounds)
                image = input.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: background, kCIInputMaskImageKey: fitted])
            }
        }
        switch grade.look {
        case .natural: break
        case .monochrome: image = image.applyingFilter("CIPhotoEffectNoir")
        case .cinema:
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.82, kCIInputContrastKey: 1.11])
        case .warm, .cool:
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: grade.look == .warm ? 5200 : 8350, y: 3)
            ])
        case .faded:
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 0.87, kCIInputSaturationKey: 0.78, kCIInputBrightnessKey: 0.025])
        }
        if abs(grade.exposure) > 0.001 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: grade.exposure])
        }
        return image.cropped(to: bounds)
    }
}

struct RollFrame {
    let range: CMTimeRange
    let still: URL?
    let transform: CGAffineTransform
}

struct FrameLayer {
    let track: CMPersistentTrackID
    let transform: CGAffineTransform
    let grade: Grade
    let framing: Framing
    let title: CIImage?
    let clip: Segment
    let timelineStart: Double
    let shape: FrameShape
    let subtitleTrack: SubtitleTrack
    var rolls: [RollFrame] = []
    var logo: CIImage?
    var card: CIImage?


    func sourceTime(_ timeline: Double) -> Double { clip.start + (timeline - timelineStart) * clip.rate }

    static func crop(_ input: CIImage, to bounds: CGRect, framing: Framing) -> CIImage {
        let scale = max(bounds.width / input.extent.width, bounds.height / input.extent.height) * CGFloat(framing.zoom)
        let image = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (image.extent.width - bounds.width) * CGFloat(framing.horizontal) / 2
        let dy = (image.extent.height - bounds.height) * CGFloat(framing.vertical) / 2
        return image.transformed(by: CGAffineTransform(translationX: bounds.midX - image.extent.midX - dx, y: bounds.midY - image.extent.midY + dy)).cropped(to: bounds)
    }

    static func logo(_ brand: BrandKit?, shape: FrameShape, size: CGSize) -> CIImage? {
        guard let data = brand?.logo, let image = CIImage(data: data), !image.extent.isEmpty else { return nil }
        let scale = min(size.width * 0.20 / image.extent.width, size.height * 0.12 / image.extent.height)
        let resized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let corner = brand?.placement(shape).corner ?? .topRight
        let left = corner == .topLeft || corner == .bottomLeft
        let top = corner == .topLeft || corner == .topRight
        let x = left ? size.width * 0.05 : size.width * 0.95 - resized.extent.width
        let y = top ? size.height * 0.92 - resized.extent.height : size.height * 0.08
        return resized.transformed(by: CGAffineTransform(translationX: x - resized.extent.minX, y: y - resized.extent.minY))
    }

    static func caption(_ text: String, size: CGSize, styling: SubtitleStyle? = nil, highlight: NSRange? = nil) -> CIImage? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let width = size.width * 0.86, unit = min(size.width, size.height)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byWordWrapping
        let selected = styling ?? SubtitleStyle()
        let point = unit * 0.047 * selected.scale
        let base = UIFont.systemFont(ofSize: point, weight: .bold)
        let design: UIFontDescriptor.SystemDesign
        switch selected.font { case .modern: design = .default; case .editorial: design = .serif; case .rounded: design = .rounded; case .mono: design = .monospaced }
        let font = UIFont(descriptor: base.fontDescriptor.withDesign(design) ?? base.fontDescriptor, size: point)
        let color = UIColor(red: CGFloat((selected.rgb >> 16) & 255) / 255, green: CGFloat((selected.rgb >> 8) & 255) / 255, blue: CGFloat(selected.rgb & 255) / 255, alpha: 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .paragraphStyle: style, .foregroundColor: color
        ]
        let label = NSMutableAttributedString(string: text, attributes: attributes)
        if let highlight {
            let accent: UIColor = selected.rgb == 0xffdc30 ? .cyan : UIColor(red: 1, green: 0.86, blue: 0.19, alpha: 1)
            label.addAttribute(.foregroundColor, value: accent, range: highlight)
            label.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: highlight)
        }
        let inset = unit * 0.018
        let h = min(size.height * 0.55, ceil(label.boundingRect(with: CGSize(width: width - 2 * inset, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height) + 2 * inset)
        let labelSize = CGSize(width: width, height: max(h, 1))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: labelSize, format: format).image { _ in
            UIColor.black.withAlphaComponent(0.65).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: labelSize), cornerRadius: inset).fill()
            label.draw(with: CGRect(origin: .zero, size: labelSize).insetBy(dx: inset, dy: inset), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        }
        guard let cg = image.cgImage else { return nil }
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: (size.width - width) / 2, y: min(size.height - labelSize.height, size.height * (styling?.baseline ?? 0.12))))
    }
}

/// One cached raster per active layer keeps subtitle memory independent of movie length.
final class SubtitleTrack {
    let cues: [Subtitle]
    let style: SubtitleStyle
    private let lock = NSLock()
    private var cached: (UUID, CGSize, NSRange?, CIImage)?
    init(_ clip: Segment, brand: BrandKit? = nil, shape: FrameShape = .vertical) {
        cues = clip.visibleSubtitles
        style = clip.subtitleAppearance(brand: brand, shape: shape)
    }
    func raster(at time: Double, size: CGSize) -> CIImage? {
        guard let cue = Subtitle.active(in: cues, at: time) else { return nil }
        lock.lock(); defer { lock.unlock() }
        let highlight = style.highlightWords == true ? cue.highlightedRange(at: time) : nil
        if let cached, cached.0 == cue.id, cached.1 == size, cached.2 == highlight { return cached.3 }
        guard let image = FrameLayer.caption(cue.displayText, size: size, styling: style, highlight: highlight) else { return nil }
        cached = (cue.id, size, highlight, image)
        return image
    }
}

final class MontageInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let layers: [FrameLayer]
    let style: TransitionStyle
    let enablePostProcessing = false
    var containsTweening: Bool { layers.count > 1 || layers.contains { !$0.rolls.isEmpty || !$0.subtitleTrack.cues.isEmpty || $0.clip.facePaths?[$0.shape.rawValue]?.isEmpty == false } }
    var requiredSourceTrackIDs: [NSValue]? { layers.map { NSNumber(value: $0.track) } }
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    init(_ range: CMTimeRange, _ layers: [FrameLayer], _ style: TransitionStyle = .cut) {
        timeRange = range; self.layers = layers; self.style = style
    }
}

final class MontageCompositor: NSObject, AVVideoCompositing {
    private let renderQueue = DispatchQueue(label: "studio.takeone.composition")
    private let renderer = FrameRenderer()
    // All cached rasters are created and consumed on renderQueue.
    nonisolated(unsafe) private let stills: NSCache<NSString, CIImage> = {
        let cache = NSCache<NSString, CIImage>()
        cache.countLimit = 3
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private func still(_ url: URL, size: CGSize) -> CIImage? {
        let limit = Int(max(size.width, size.height))
        let key = (url.path + "-\(limit)") as NSString
        if let cached = stills.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
              ] as CFDictionary) else { return nil }
        let image = CIImage(cgImage: cg)
        stills.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }
    private let generationLock = NSLock()
    private var generation = 0
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}
    func cancelAllPendingVideoCompositionRequests() {
        generationLock.lock(); generation += 1; generationLock.unlock()
    }
    private func currentGeneration() -> Int {
        generationLock.lock(); defer { generationLock.unlock() }; return generation
    }
    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let token = currentGeneration()
        renderQueue.async {
            autoreleasepool {
                guard token == self.currentGeneration() else { request.finishCancelledRequest(); return }
                guard let instruction = request.videoCompositionInstruction as? MontageInstruction,
                      let dest = request.renderContext.newPixelBuffer() else {
                    request.finish(with: StudioError("Unable to allocate a video frame.")); return
                }
                let size = request.renderContext.size
                let bounds = CGRect(origin: .zero, size: size)
                let frames = instruction.layers.compactMap { layer -> CIImage? in
                    guard let buffer = request.sourceFrame(byTrackID: layer.track) else { return nil }
                    if let card = layer.card { return card }
                    let time = layer.sourceTime(request.compositionTime.seconds)
                    let roll = layer.rolls.first { CMTimeRangeContainsTime($0.range, time: request.compositionTime) }
                    let flip = CGAffineTransform(scaleX: 1, y: -1)
                    let transform = roll?.transform ?? layer.transform
                    let source: CIImage
                    if let url = roll?.still {
                        guard let image = self.still(url, size: size) else { return nil }
                        source = image
                    } else { source = CIImage(cvPixelBuffer: buffer).transformed(by: flip.concatenating(transform).concatenating(flip)) }
                    let framing = roll == nil ? Framing.tracked(layer.framing, path: layer.clip.facePaths?[layer.shape.rawValue], time: time, image: source.extent.size, canvas: size) : Framing()
                    var image = FrameLayer.crop(source, to: bounds, framing: framing)
                    if roll == nil { image = self.renderer.apply(layer.grade, to: image) }
                    image = layer.logo?.composited(over: image) ?? image
                    image = layer.title?.composited(over: image) ?? image
                    return layer.subtitleTrack.raster(at: time, size: size)?.composited(over: image) ?? image
                }
                guard frames.count == instruction.layers.count, var output = frames.first else {
                    request.finish(with: StudioError("A source frame is missing.")); return
                }
                if frames.count == 2 {
                    let next = frames[1]
                    let t = max(0, min(1, CMTimeSubtract(request.compositionTime, instruction.timeRange.start).seconds / instruction.timeRange.duration.seconds))
                    switch instruction.style {
                    case .cut: output = next
                    case .dissolve:
                        output = output.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: next, kCIInputTimeKey: t])
                    case .dip:
                        let black = CIImage(color: .black).cropped(to: bounds)
                        output = t < 0.5
                            ? output.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: black, kCIInputTimeKey: t * 2])
                            : black.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: next, kCIInputTimeKey: (t - 0.5) * 2])
                    case .wipe:
                        output = next.cropped(to: CGRect(x: 0, y: 0, width: size.width * CGFloat(t), height: size.height)).composited(over: output)
                    }
                }
                FrameRenderer.context.render(output.cropped(to: bounds), to: dest, bounds: bounds, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                request.finish(withComposedVideoFrame: dest)
            }
        }
    }
}
