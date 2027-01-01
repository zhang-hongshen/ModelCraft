//
//  CreationRenderer.swift
//  Cedar
//

import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

// MARK: - Unified Creation Renderer

nonisolated enum CreationRenderer {
    nonisolated(unsafe) private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    @concurrent
    static func renderImage(
        project: CreationProject,
        assets: [String: URL],
        at time: Double = 0,
        scale: Double = 1.0
    ) async -> CGImage? {
        switch project.content {
        case .image(let doc):
            return renderImageDocument(doc, assets: assets, scale: scale)
        case .animation(let doc):
            return renderAnimationFrame(doc, at: time, assets: assets, scale: scale)
        case .video(let doc):
            return await renderVideoFrame(doc, at: time, assets: assets, scale: scale)
        }
    }

    @concurrent
    static func renderThumbnail(
        project: CreationProject,
        assets: [String: URL],
        maxEdge: Double = 480
    ) async -> CGImage? {
        let canvas = project.content.canvas
        let longest = max(1, max(canvas.width, canvas.height))
        let scale = min(1.0, maxEdge / longest)
        return await renderImage(project: project, assets: assets, at: 0, scale: scale)
    }

    // MARK: - Image Document Rendering

    static func renderImageDocument(
        _ document: ImageDocument,
        assets: [String: URL],
        scale: Double = 1.0
    ) -> CGImage? {
        let pixelWidth = max(1, Int(round(document.canvas.width * scale)))
        let pixelHeight = max(1, Int(round(document.canvas.height * scale)))

        guard let context = makeTopLeftContext(width: pixelWidth, height: pixelHeight, scale: scale) else {
            return nil
        }

        if let bg = document.canvas.background {
            context.setFillColor(bg.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: document.canvas.width, height: document.canvas.height))
        }

        for layer in document.layers where layer.isVisible && layer.opacity > 0.001 {
            drawImageLayer(layer, assets: assets, in: context)
        }
        return context.makeImage()
    }

    private static func drawImageLayer(
        _ layer: ImageLayer,
        assets: [String: URL],
        in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }

        context.setAlpha(layer.opacity)
        context.setBlendMode(layer.blendMode.cgBlendMode)

        let centerX = layer.x + layer.width * 0.5
        let centerY = layer.y + layer.height * 0.5
        context.translateBy(x: centerX, y: centerY)
        if abs(layer.rotation) > 0.0001 {
            context.rotate(by: layer.rotation * .pi / 180.0)
        }
        let localRect = CGRect(
            x: -layer.width * 0.5,
            y: -layer.height * 0.5,
            width: layer.width,
            height: layer.height
        )

        switch layer.kind {
        case .image(let content):
            if let url = assets[content.assetID], let cgImage = loadCGImage(from: url) {
                let processed = applyCropAndAdjustments(
                    cgImage,
                    crop: layer.crop,
                    adjustments: layer.adjustments
                )
                drawCGImage(processed, contentMode: content.contentMode, in: localRect, context: context)
            }
        case .text(let content):
            drawText(content, in: localRect, context: context)
        case .shape(let content):
            drawShape(content, in: localRect, context: context)
        }
    }

    // MARK: - Animation Evaluation & Frame Rendering

    static func evaluateElement(
        _ element: AnimationElement,
        at time: Double
    ) -> AnimationTransformState {
        var state = element.base
        if case .shape(let shape) = element.kind {
            if state.fillColor == nil { state.fillColor = shape.fillColor }
            if state.strokeColor == nil { state.strokeColor = shape.strokeColor }
        } else if case .text(let text) = element.kind {
            if state.fillColor == nil { state.fillColor = text.color }
        }

        let grouped = Dictionary(grouping: element.keyframes, by: \.property)
        for (property, frames) in grouped {
            let sorted = frames.sorted { $0.time < $1.time }
            guard !sorted.isEmpty else { continue }
            let value = interpolate(property: property, keyframes: sorted, at: time)
            apply(value: value, to: property, state: &state)
        }
        return state
    }

    static func renderAnimationFrame(
        _ document: AnimationDocument,
        at rawTime: Double,
        assets: [String: URL],
        scale: Double = 1.0
    ) -> CGImage? {
        let time = max(0, min(document.duration, rawTime))
        let pixelWidth = max(1, Int(round(document.canvas.width * scale)))
        let pixelHeight = max(1, Int(round(document.canvas.height * scale)))

        guard let context = makeTopLeftContext(width: pixelWidth, height: pixelHeight, scale: scale) else {
            return nil
        }

        if let bg = document.canvas.background {
            context.setFillColor(bg.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: document.canvas.width, height: document.canvas.height))
        }

        let byID = Dictionary(uniqueKeysWithValues: document.elements.map { ($0.id, $0) })
        let childrenByParent = Dictionary(grouping: document.elements, by: \.parentID)

        func drawSubtree(parentID: UUID?) {
            for element in childrenByParent[parentID] ?? [] {
                guard element.isVisible else { continue }
                let state = evaluateElement(element, at: time)
                guard state.opacity > 0.001 else { continue }

                context.saveGState()
                context.setAlpha(state.opacity)
                context.translateBy(x: state.x, y: state.y)
                if abs(state.rotation) > 0.0001 {
                    context.rotate(by: state.rotation * .pi / 180.0)
                }
                if abs(state.scaleX - 1) > 0.0001 || abs(state.scaleY - 1) > 0.0001 {
                    context.scaleBy(x: state.scaleX, y: state.scaleY)
                }

                let localRect = CGRect(
                    x: -state.width * 0.5,
                    y: -state.height * 0.5,
                    width: state.width,
                    height: state.height
                )

                switch element.kind {
                case .image(let content):
                    if let url = assets[content.assetID], let cgImage = loadCGImage(from: url) {
                        drawCGImage(cgImage, contentMode: content.contentMode, in: localRect, context: context)
                    }
                case .text(var content):
                    if let fill = state.fillColor { content.color = fill }
                    if let stroke = state.strokeColor { content.strokeColor = stroke }
                    drawText(content, in: localRect, context: context)
                case .shape(var content):
                    if let fill = state.fillColor { content.fillColor = fill }
                    if let stroke = state.strokeColor { content.strokeColor = stroke }
                    content.cornerRadius = state.cornerRadius
                    drawShape(content, in: localRect, context: context)
                case .group:
                    drawSubtree(parentID: element.id)
                }

                if case .group = element.kind {
                    // Already traversed children inside transform
                } else if childrenByParent[element.id] != nil {
                    drawSubtree(parentID: element.id)
                }

                context.restoreGState()
            }
        }

        // Render top-level elements (and any orphaned elements whose parent no longer exists)
        drawSubtree(parentID: nil)
        for element in document.elements where element.parentID != nil && byID[element.parentID!] == nil {
            guard element.isVisible else { continue }
            let state = evaluateElement(element, at: time)
            guard state.opacity > 0.001 else { continue }
            context.saveGState()
            context.setAlpha(state.opacity)
            context.translateBy(x: state.x, y: state.y)
            context.rotate(by: state.rotation * .pi / 180.0)
            context.scaleBy(x: state.scaleX, y: state.scaleY)
            let rect = CGRect(x: -state.width * 0.5, y: -state.height * 0.5, width: state.width, height: state.height)
            switch element.kind {
            case .image(let content):
                if let url = assets[content.assetID], let cgImage = loadCGImage(from: url) {
                    drawCGImage(cgImage, contentMode: content.contentMode, in: rect, context: context)
                }
            case .text(var content):
                if let fill = state.fillColor { content.color = fill }
                drawText(content, in: rect, context: context)
            case .shape(var content):
                if let fill = state.fillColor { content.fillColor = fill }
                content.cornerRadius = state.cornerRadius
                drawShape(content, in: rect, context: context)
            case .group:
                break
            }
            context.restoreGState()
        }

        return context.makeImage()
    }

    // MARK: - Video Frame Rendering & Composition

    @concurrent
    static func renderVideoFrame(
        _ document: VideoDocument,
        at rawTime: Double,
        assets: [String: URL],
        scale: Double = 1.0
    ) async -> CGImage? {
        await renderVideoFrameUsingGenerators(
            document,
            at: rawTime,
            assets: assets,
            scale: scale,
            generators: nil
        )
    }

    @concurrent
    static func renderVideoFrameUsingGenerators(
        _ document: VideoDocument,
        at rawTime: Double,
        assets: [String: URL],
        scale: Double = 1.0,
        generators: [String: AVAssetImageGenerator]?
    ) async -> CGImage? {
        let time = max(0, min(document.totalDuration, rawTime))
        let pixelWidth = max(1, Int(round(document.canvas.width * scale)))
        let pixelHeight = max(1, Int(round(document.canvas.height * scale)))

        // Gather active visual clips in render order (video tracks first, then overlay tracks)
        let visualTracks = document.tracks.filter { $0.isVisible && ($0.kind == .video || $0.kind == .overlay) }
        var resolvedImages: [UUID: CGImage] = [:]

        for track in visualTracks {
            for clip in track.clips where time >= clip.startTime && time <= clip.endTime {
                switch clip.kind {
                case .video(let assetID):
                    guard let url = assets[assetID] else { continue }
                    let localTime = max(0, clip.sourceIn + (time - clip.startTime))
                    let cmTime = CMTime(seconds: localTime, preferredTimescale: 600)
                    let generator: AVAssetImageGenerator
                    if let cached = generators?[assetID] {
                        generator = cached
                    } else {
                        let asset = AVURLAsset(url: url)
                        let gen = AVAssetImageGenerator(asset: asset)
                        gen.appliesPreferredTrackTransform = true
                        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
                        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
                        generator = gen
                    }
                    if let result = try? await generator.image(at: cmTime) {
                        resolvedImages[clip.id] = result.image
                    }
                case .image(let assetID):
                    if let url = assets[assetID], let img = loadCGImage(from: url) {
                        resolvedImages[clip.id] = img
                    }
                case .text, .audio:
                    break
                }
            }
        }

        guard let context = makeTopLeftContext(width: pixelWidth, height: pixelHeight, scale: scale) else {
            return nil
        }

        if let bg = document.canvas.background {
            context.setFillColor(bg.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: document.canvas.width, height: document.canvas.height))
        }

        for track in visualTracks {
            for clip in track.clips where time >= clip.startTime && time <= clip.endTime {
                let alpha = clipOpacity(clip, at: time)
                guard alpha > 0.001 else { continue }
                let rect = CGRect(
                    x: clip.x ?? 0,
                    y: clip.y ?? 0,
                    width: clip.width ?? document.canvas.width,
                    height: clip.height ?? document.canvas.height
                )

                context.saveGState()
                context.setAlpha(alpha)
                switch clip.kind {
                case .video, .image:
                    if let cgImage = resolvedImages[clip.id] {
                        drawCGImage(cgImage, contentMode: .fit, in: rect, context: context)
                    }
                case .text(let content):
                    let textRect = CGRect(
                        x: clip.x ?? document.canvas.width * 0.1,
                        y: clip.y ?? document.canvas.height * 0.72,
                        width: clip.width ?? document.canvas.width * 0.8,
                        height: clip.height ?? document.canvas.height * 0.2
                    )
                    drawText(content, in: textRect, context: context)
                case .audio:
                    break
                }
                context.restoreGState()
            }
        }

        return context.makeImage()
    }

    static func clipOpacity(_ clip: VideoClip, at time: Double) -> Double {
        var factor = 1.0
        if clip.transitionIn.kind != .none, clip.transitionIn.duration > 0 {
            let elapsed = time - clip.startTime
            if elapsed < clip.transitionIn.duration {
                factor *= max(0, min(1, elapsed / clip.transitionIn.duration))
            }
        }
        if clip.transitionOut.kind != .none, clip.transitionOut.duration > 0 {
            let remaining = clip.endTime - time
            if remaining < clip.transitionOut.duration {
                factor *= max(0, min(1, remaining / clip.transitionOut.duration))
            }
        }
        return clip.opacity * factor
    }

    static func buildAudioComposition(
        for document: VideoDocument,
        assets: [String: URL]
    ) async -> (composition: AVMutableComposition, audioMix: AVMutableAudioMix)? {
        let composition = AVMutableComposition()
        var inputParams: [AVMutableAudioMixInputParameters] = []
        var hasAudio = false

        for track in document.tracks where !track.isMuted {
            for clip in track.clips where clip.volume > 0.001 {
                let assetID: String?
                switch clip.kind {
                case .audio(let id), .video(let id):
                    assetID = id
                case .image, .text:
                    assetID = nil
                }
                guard let assetID, let url = assets[assetID] else { continue }
                let avAsset = AVURLAsset(url: url)
                guard let sourceTracks = try? await avAsset.loadTracks(withMediaType: .audio),
                      let sourceTrack = sourceTracks.first,
                      let assetDuration = try? await avAsset.load(.duration) else { continue }

                let sourceIn = CMTime(seconds: clip.sourceIn, preferredTimescale: 600)
                let maxAvailable = max(0, CMTimeGetSeconds(assetDuration) - clip.sourceIn)
                let clipDur = min(clip.duration, maxAvailable)
                guard clipDur > 0.05 else { continue }

                guard let compTrack = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) else { continue }

                let range = CMTimeRange(
                    start: sourceIn,
                    duration: CMTime(seconds: clipDur, preferredTimescale: 600)
                )
                let atTime = CMTime(seconds: clip.startTime, preferredTimescale: 600)
                do {
                    try compTrack.insertTimeRange(range, of: sourceTrack, at: atTime)
                    let params = AVMutableAudioMixInputParameters(track: compTrack)
                    params.setVolume(Float(clip.volume), at: atTime)
                    inputParams.append(params)
                    hasAudio = true
                } catch {
                    continue
                }
            }
        }

        guard hasAudio else { return nil }
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = inputParams
        return (composition, audioMix)
    }

    // MARK: - Keyframe Interpolation & Easing

    private static func interpolate(
        property: AnimationProperty,
        keyframes: [AnimationKeyframe],
        at time: Double
    ) -> AnimationKeyframeValue {
        guard let first = keyframes.first else { return .number(0) }
        if time <= first.time { return first.value }
        guard let last = keyframes.last else { return first.value }
        if time >= last.time { return last.value }

        for index in 0..<(keyframes.count - 1) {
            let a = keyframes[index]
            let b = keyframes[index + 1]
            if time >= a.time && time <= b.time {
                let span = max(0.00001, b.time - a.time)
                let rawT = (time - a.time) / span
                let easedT = evaluateEasing(b.easing, t: rawT)
                switch (a.value, b.value) {
                case (.number(let va), .number(let vb)):
                    return .number(va + (vb - va) * easedT)
                case (.color(let ca), .color(let cb)):
                    return .color(.interpolated(from: ca, to: cb, t: easedT))
                default:
                    return rawT < 0.5 ? a.value : b.value
                }
            }
        }
        return last.value
    }

    static func evaluateEasing(_ easing: AnimationEasing, t rawT: Double) -> Double {
        let t = max(0, min(1, rawT))
        switch easing {
        case .linear:
            return t
        case .easeIn:
            return t * t * t
        case .easeOut:
            let u = 1 - t
            return 1 - u * u * u
        case .easeInOut:
            return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        case .spring:
            if t == 0 || t == 1 { return t }
            let decay = exp(-6.0 * t)
            return 1.0 - decay * cos(12.0 * t)
        case .cubicBezier(let x1, let y1, let x2, let y2):
            return solveCubicBezier(x: t, x1: x1, y1: y1, x2: x2, y2: y2)
        }
    }

    private static func solveCubicBezier(
        x targetX: Double,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double
    ) -> Double {
        func sampleCurve(_ a: Double, _ b: Double, _ t: Double) -> Double {
            let c = 3.0 * a
            let bCoeff = 3.0 * (b - a) - c
            let aCoeff = 1.0 - c - bCoeff
            return ((aCoeff * t + bCoeff) * t + c) * t
        }
        func sampleDerivative(_ a: Double, _ b: Double, _ t: Double) -> Double {
            let c = 3.0 * a
            let bCoeff = 3.0 * (b - a) - c
            let aCoeff = 1.0 - c - bCoeff
            return (3.0 * aCoeff * t + 2.0 * bCoeff) * t + c
        }

        var u = targetX
        for _ in 0..<8 {
            let dx = sampleCurve(x1, x2, u) - targetX
            if abs(dx) < 1e-6 { break }
            let deriv = sampleDerivative(x1, x2, u)
            if abs(deriv) < 1e-6 { break }
            u = max(0, min(1, u - dx / deriv))
        }
        return sampleCurve(y1, y2, u)
    }

    private static func apply(
        value: AnimationKeyframeValue,
        to property: AnimationProperty,
        state: inout AnimationTransformState
    ) {
        switch (property, value) {
        case (.x, .number(let v)): state.x = v
        case (.y, .number(let v)): state.y = v
        case (.width, .number(let v)): state.width = max(1, v)
        case (.height, .number(let v)): state.height = max(1, v)
        case (.scaleX, .number(let v)): state.scaleX = v
        case (.scaleY, .number(let v)): state.scaleY = v
        case (.rotation, .number(let v)): state.rotation = v
        case (.opacity, .number(let v)): state.opacity = max(0, min(1, v))
        case (.cornerRadius, .number(let v)): state.cornerRadius = max(0, v)
        case (.fillColor, .color(let c)): state.fillColor = c
        case (.strokeColor, .color(let c)): state.strokeColor = c
        default: break
        }
    }

    // MARK: - Low-level CoreGraphics / CoreImage Primitives

    private static func makeTopLeftContext(width: Int, height: Int, scale: Double) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        // Flip to top-left origin and apply scale
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        return context
    }

    static func loadCGImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func applyCropAndAdjustments(
        _ image: CGImage,
        crop: NormalizedCropRect?,
        adjustments: ImageAdjustments
    ) -> CGImage {
        var result = image
        if let crop, !crop.isFull {
            let cropRect = CGRect(
                x: crop.x * Double(result.width),
                y: crop.y * Double(result.height),
                width: crop.width * Double(result.width),
                height: crop.height * Double(result.height)
            ).integral
            if let cropped = result.cropping(to: cropRect) {
                result = cropped
            }
        }
        guard !adjustments.isIdentity else { return result }

        var ciImage = CIImage(cgImage: result)
        let extent = ciImage.extent

        if abs(adjustments.brightness) > 0.001
            || abs(adjustments.contrast - 1) > 0.001
            || abs(adjustments.saturation - 1) > 0.001 {
            if let filter = CIFilter(name: "CIColorControls") {
                filter.setValue(ciImage, forKey: kCIInputImageKey)
                filter.setValue(adjustments.brightness, forKey: kCIInputBrightnessKey)
                filter.setValue(adjustments.contrast, forKey: kCIInputContrastKey)
                filter.setValue(adjustments.saturation, forKey: kCIInputSaturationKey)
                if let output = filter.outputImage {
                    ciImage = output
                }
            }
        }

        if adjustments.blur > 0.01 {
            let clamped = ciImage.clampedToExtent()
            if let filter = CIFilter(name: "CIGaussianBlur") {
                filter.setValue(clamped, forKey: kCIInputImageKey)
                filter.setValue(adjustments.blur, forKey: kCIInputRadiusKey)
                if let output = filter.outputImage {
                    ciImage = output.cropped(to: extent)
                }
            }
        }

        return ciContext.createCGImage(ciImage, from: extent) ?? result
    }

    private static func drawCGImage(
        _ image: CGImage,
        contentMode: MediaFillMode,
        in rect: CGRect,
        context: CGContext
    ) {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0, rect.width > 0, rect.height > 0 else { return }

        let targetRect: CGRect
        switch contentMode {
        case .stretch:
            targetRect = rect
        case .fit:
            let scale = min(rect.width / imgW, rect.height / imgH)
            let w = imgW * scale
            let h = imgH * scale
            targetRect = CGRect(
                x: rect.midX - w * 0.5,
                y: rect.midY - h * 0.5,
                width: w,
                height: h
            )
        case .fill:
            let scale = max(rect.width / imgW, rect.height / imgH)
            let w = imgW * scale
            let h = imgH * scale
            targetRect = CGRect(
                x: rect.midX - w * 0.5,
                y: rect.midY - h * 0.5,
                width: w,
                height: h
            )
        }

        context.saveGState()
        context.clip(to: rect)
        // Context is flipped top-left; flip locally so CGImage draws right-side up
        context.translateBy(x: targetRect.minX, y: targetRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: targetRect.size))
        context.restoreGState()
    }

    private static func drawShape(
        _ content: ShapeLayerContent,
        in rect: CGRect,
        context: CGContext
    ) {
        let path: CGPath
        switch content.shape {
        case .rectangle:
            path = CGPath(rect: rect, transform: nil)
        case .roundedRectangle:
            let radius = min(content.cornerRadius, min(rect.width, rect.height) * 0.5)
            path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        case .ellipse:
            path = CGPath(ellipseIn: rect, transform: nil)
        case .line:
            let mutable = CGMutablePath()
            mutable.move(to: CGPoint(x: rect.minX, y: rect.midY))
            mutable.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path = mutable
        case .arrow:
            let mutable = CGMutablePath()
            let headSize = min(rect.height * 0.6, min(rect.width * 0.35, 36))
            mutable.move(to: CGPoint(x: rect.minX, y: rect.midY))
            mutable.addLine(to: CGPoint(x: rect.maxX - headSize * 0.4, y: rect.midY))
            mutable.move(to: CGPoint(x: rect.maxX - headSize, y: rect.midY - headSize * 0.5))
            mutable.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            mutable.addLine(to: CGPoint(x: rect.maxX - headSize, y: rect.midY + headSize * 0.5))
            path = mutable
        }

        if content.shape != .line && content.shape != .arrow, let fill = content.fillColor {
            context.addPath(path)
            context.setFillColor(fill.cgColor)
            context.fillPath()
        }

        if let stroke = content.strokeColor, content.strokeWidth > 0 {
            context.addPath(path)
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(content.strokeWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        } else if content.shape == .line || content.shape == .arrow {
            let stroke = content.strokeColor ?? content.fillColor ?? .white
            context.addPath(path)
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(max(2, content.strokeWidth))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    private static func drawText(
        _ content: TextLayerContent,
        in rect: CGRect,
        context: CGContext
    ) {
        if let bg = content.backgroundColor, bg.a > 0.001 {
            let bgPath = CGPath(roundedRect: rect, cornerWidth: 10, cornerHeight: 10, transform: nil)
            context.addPath(bgPath)
            context.setFillColor(bg.cgColor)
            context.fillPath()
        }

        let font: NSFont
        if content.fontName == "System" || content.fontName.isEmpty {
            font = NSFont.systemFont(ofSize: content.fontSize, weight: content.fontWeight.nsWeight)
        } else {
            font = NSFont(name: content.fontName, size: content.fontSize)
                ?? NSFont.systemFont(ofSize: content.fontSize, weight: content.fontWeight.nsWeight)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = content.alignment.nsAlignment
        paragraph.lineBreakMode = .byWordWrapping

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(cgColor: content.color.cgColor) ?? NSColor.white,
            .paragraphStyle: paragraph,
        ]
        if let stroke = content.strokeColor, content.strokeWidth > 0 {
            attributes[.strokeColor] = NSColor(cgColor: stroke.cgColor) ?? NSColor.black
            attributes[.strokeWidth] = -content.strokeWidth
        }
        if let shadowColor = content.shadowColor, content.shadowBlur > 0 {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(cgColor: shadowColor.cgColor)
            shadow.shadowBlurRadius = content.shadowBlur
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            attributes[.shadow] = shadow
        }

        let attributed = NSAttributedString(string: content.text, attributes: attributes)
        let insetRect = rect.insetBy(dx: 8, dy: 6)
        guard insetRect.width > 2, insetRect.height > 2 else { return }

        let bounding = attributed.boundingRect(
            with: CGSize(width: insetRect.width, height: insetRect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let drawY = insetRect.minY + max(0, (insetRect.height - bounding.height) * 0.5)
        let drawRect = CGRect(
            x: insetRect.minX,
            y: drawY,
            width: insetRect.width,
            height: min(insetRect.height, ceil(bounding.height) + 4)
        )

        context.saveGState()
        NSGraphicsContext.saveGraphicsState()
        let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.current = nsContext
        attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        context.restoreGState()
    }
}
