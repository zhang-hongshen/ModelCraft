//
//  CreationExporter.swift
//  Cedar
//

import AppKit
import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum CreationExportError: LocalizedError {
    case unsupportedFormat(CreationKind, CreationExportFormat)
    case renderFailed
    case writerFailed(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let kind, let format):
            "Format \(format.displayName) is not supported for \(kind.rawValue) projects."
        case .renderFailed:
            "Failed to render creation output."
        case .writerFailed(let detail):
            "Export encoder failed: \(detail)"
        case .ioFailed(let detail):
            "Could not write exported file: \(detail)"
        }
    }
}

nonisolated enum CreationExporter {

    @concurrent
    static func export(
        project: CreationProject,
        assets: [String: URL],
        options: CreationExportOptions,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard project.kind.supportedExportFormats.contains(options.format) else {
            throw CreationExportError.unsupportedFormat(project.kind, options.format)
        }

        let dir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        switch (project.content, options.format) {
        case (.image(let doc), .png):
            progress?(0.1)
            let scale = resolvedScale(canvas: doc.canvas, options: options)
            guard let cgImage = CreationRenderer.renderImageDocument(doc, assets: assets, scale: scale) else {
                throw CreationExportError.renderFailed
            }
            try writeRaster(cgImage, format: .png, jpegQuality: 1.0, to: destinationURL)
            progress?(1.0)

        case (.image(let doc), .jpeg):
            progress?(0.1)
            let scale = resolvedScale(canvas: doc.canvas, options: options)
            guard let cgImage = CreationRenderer.renderImageDocument(doc, assets: assets, scale: scale) else {
                throw CreationExportError.renderFailed
            }
            try writeRaster(cgImage, format: .jpeg, jpegQuality: options.jpegQuality, to: destinationURL)
            progress?(1.0)

        case (.image(let doc), .svg):
            progress?(0.2)
            let svg = buildImageSVG(doc, assets: assets)
            guard let data = svg.data(using: .utf8) else {
                throw CreationExportError.ioFailed("UTF-8 encoding failed")
            }
            try data.write(to: destinationURL, options: .atomic)
            progress?(1.0)

        case (.video(let doc), .mp4):
            try await exportVideoMP4(doc, assets: assets, options: options, to: destinationURL, progress: progress)

        case (.video(let doc), .gif):
            try await exportVideoGIF(doc, assets: assets, options: options, to: destinationURL, progress: progress)

        case (.animation(let doc), .mp4):
            try await exportAnimationMP4(doc, assets: assets, options: options, to: destinationURL, progress: progress)

        case (.animation(let doc), .gif):
            try await exportAnimationGIF(doc, assets: assets, options: options, to: destinationURL, progress: progress)

        case (.animation(let doc), .svg):
            progress?(0.2)
            let svg = buildAnimationSVG(doc, assets: assets)
            guard let data = svg.data(using: .utf8) else {
                throw CreationExportError.ioFailed("UTF-8 encoding failed")
            }
            try data.write(to: destinationURL, options: .atomic)
            progress?(1.0)

        default:
            throw CreationExportError.unsupportedFormat(project.kind, options.format)
        }
    }

    // MARK: - Raster (PNG / JPEG)

    private static func resolvedScale(canvas: CreationCanvas, options: CreationExportOptions) -> Double {
        if let targetW = options.width, targetW > 0, canvas.width > 0 {
            return Double(targetW) / canvas.width
        }
        return max(0.25, min(4.0, options.scale))
    }

    private static func writeRaster(
        _ image: CGImage,
        format: CreationExportFormat,
        jpegQuality: Double,
        to url: URL
    ) throws {
        let utType: UTType = format == .jpeg ? .jpeg : .png
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil) else {
            throw CreationExportError.ioFailed("Unable to create image destination")
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = max(0.1, min(1.0, jpegQuality))
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw CreationExportError.ioFailed("Failed to finalize image file")
        }
    }

    // MARK: - MP4 Export (Video & Animation)

    private static func exportAnimationMP4(
        _ document: AnimationDocument,
        assets: [String: URL],
        options: CreationExportOptions,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let fps = max(1, min(60, options.fps > 0 ? options.fps : document.fps))
        let scale = resolvedScale(canvas: document.canvas, options: options)
        let width = evenDimension(Int(round(document.canvas.width * scale)))
        let height = evenDimension(Int(round(document.canvas.height * scale)))
        let totalFrames = max(1, Int(ceil(document.duration * fps)))

        try await writeFramesToMP4(
            width: width,
            height: height,
            fps: fps,
            totalFrames: totalFrames,
            destinationURL: destinationURL,
            progress: progress
        ) { frameIndex in
            let time = Double(frameIndex) / fps
            return CreationRenderer.renderAnimationFrame(document, at: time, assets: assets, scale: scale)
        }
    }

    @concurrent
    private static func exportVideoMP4(
        _ document: VideoDocument,
        assets: [String: URL],
        options: CreationExportOptions,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let fps = max(1, min(60, options.fps > 0 ? options.fps : document.fps))
        let scale = resolvedScale(canvas: document.canvas, options: options)
        let width = evenDimension(Int(round(document.canvas.width * scale)))
        let height = evenDimension(Int(round(document.canvas.height * scale)))
        let duration = document.totalDuration
        let totalFrames = max(1, Int(ceil(duration * fps)))

        var generators: [String: AVAssetImageGenerator] = [:]
        for (assetID, url) in assets {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.03, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.03, preferredTimescale: 600)
            generators[assetID] = gen
        }

        let audioMixResult = await CreationRenderer.buildAudioComposition(for: document, assets: assets)
        let hasAudio = audioMixResult != nil
        let videoOnlyURL = hasAudio
            ? FileManager.default.temporaryDirectory
                .appending(path: "cedar-video-\(UUID().uuidString).mp4")
            : destinationURL

        defer {
            if hasAudio {
                try? FileManager.default.removeItem(at: videoOnlyURL)
            }
        }

        try await writeFramesToMP4(
            width: width,
            height: height,
            fps: fps,
            totalFrames: totalFrames,
            destinationURL: videoOnlyURL,
            progress: { value in
                progress?(hasAudio ? value * 0.85 : value)
            }
        ) { frameIndex in
            let time = Double(frameIndex) / fps
            return await CreationRenderer.renderVideoFrameUsingGenerators(
                document,
                at: time,
                assets: assets,
                scale: scale,
                generators: generators
            )
        }

        guard let audio = audioMixResult else {
            progress?(1.0)
            return
        }

        try await muxVideoAndAudio(
            videoURL: videoOnlyURL,
            audioComposition: audio.composition,
            audioMix: audio.audioMix,
            duration: duration,
            to: destinationURL
        )
        progress?(1.0)
    }

    private static func writeFramesToMP4(
        width: Int,
        height: Int,
        fps: Double,
        totalFrames: Int,
        destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?,
        frameProvider: (Int) async -> CGImage?
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)

        let writer = try AVAssetWriter(outputURL: destinationURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )
        guard writer.canAdd(input) else {
            throw CreationExportError.writerFailed("Cannot attach video writer input")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw CreationExportError.writerFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let timescale: CMTimeScale = 600
        let frameDuration = CMTime(value: CMTimeValue(round(Double(timescale) / fps)), timescale: timescale)

        for frameIndex in 0..<totalFrames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            guard let cgImage = await frameProvider(frameIndex),
                  let pool = adaptor.pixelBufferPool,
                  let pixelBuffer = makePixelBuffer(from: cgImage, width: width, height: height, pool: pool) else {
                throw CreationExportError.renderFailed
            }
            let presentationTime = CMTimeMultiply(frameDuration, multiplier: Int32(frameIndex))
            if !adaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
                throw CreationExportError.writerFailed(writer.error?.localizedDescription ?? "append frame failed")
            }
            progress?(Double(frameIndex + 1) / Double(totalFrames))
        }

        input.markAsFinished()
        await writer.finishWriting()
        if writer.status == .failed {
            throw CreationExportError.writerFailed(writer.error?.localizedDescription ?? "finishWriting failed")
        }
    }

    private static func muxVideoAndAudio(
        videoURL: URL,
        audioComposition: AVMutableComposition,
        audioMix: AVMutableAudioMix,
        duration: Double,
        to destinationURL: URL
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        let videoAsset = AVURLAsset(url: videoURL)
        let maxDuration = CMTime(seconds: duration, preferredTimescale: 600)

        if let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first {
            let videoDur = try await videoAsset.load(.duration)
            if let compVideoTrack = audioComposition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) {
                let range = CMTimeRange(start: .zero, duration: min(videoDur, maxDuration))
                try compVideoTrack.insertTimeRange(range, of: videoTrack, at: .zero)
            }
        }

        guard let exportAsset = audioComposition.copy() as? AVComposition,
              let exportSession = AVAssetExportSession(asset: exportAsset, presetName: AVAssetExportPresetHighestQuality) else {
            throw CreationExportError.writerFailed("Could not create AVAssetExportSession")
        }
        exportSession.timeRange = CMTimeRange(start: .zero, duration: maxDuration)
        exportSession.audioMix = audioMix.copy() as? AVAudioMix
        try await exportSession.export(to: destinationURL, as: .mp4)
    }

    private static func makePixelBuffer(
        from cgImage: CGImage,
        width: Int,
        height: Int,
        pool: CVPixelBufferPool
    ) -> CVPixelBuffer? {
        var pixelBufferOut: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut) == kCVReturnSuccess,
              let pixelBuffer = pixelBufferOut else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }

        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixelBuffer
    }

    private static func evenDimension(_ value: Int) -> Int {
        let clamped = max(16, value)
        return clamped % 2 == 0 ? clamped : clamped + 1
    }

    // MARK: - GIF Export (Video & Animation)

    private static func exportAnimationGIF(
        _ document: AnimationDocument,
        assets: [String: URL],
        options: CreationExportOptions,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let fps = max(2, min(24, options.fps > 0 ? min(options.fps, 20) : 15))
        let scale = min(resolvedScale(canvas: document.canvas, options: options), 720.0 / max(1, max(document.canvas.width, document.canvas.height)))
        let totalFrames = max(1, Int(ceil(document.duration * fps)))

        try await writeFramesToGIF(
            fps: fps,
            totalFrames: totalFrames,
            destinationURL: destinationURL,
            progress: progress
        ) { frameIndex in
            let time = Double(frameIndex) / fps
            return CreationRenderer.renderAnimationFrame(document, at: time, assets: assets, scale: scale)
        }
    }

    @concurrent
    private static func exportVideoGIF(
        _ document: VideoDocument,
        assets: [String: URL],
        options: CreationExportOptions,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        let fps = max(2, min(20, options.fps > 0 ? min(options.fps, 15) : 12))
        let scale = min(resolvedScale(canvas: document.canvas, options: options), 640.0 / max(1, max(document.canvas.width, document.canvas.height)))
        let totalFrames = max(1, Int(ceil(document.totalDuration * fps)))

        var generators: [String: AVAssetImageGenerator] = [:]
        for (assetID, url) in assets {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
            gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
            generators[assetID] = gen
        }

        try await writeFramesToGIF(
            fps: fps,
            totalFrames: totalFrames,
            destinationURL: destinationURL,
            progress: progress
        ) { frameIndex in
            let time = Double(frameIndex) / fps
            return await CreationRenderer.renderVideoFrameUsingGenerators(
                document,
                at: time,
                assets: assets,
                scale: scale,
                generators: generators
            )
        }
    }

    private static func writeFramesToGIF(
        fps: Double,
        totalFrames: Int,
        destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?,
        frameProvider: (Int) async -> CGImage?
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        guard let dest = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.gif.identifier as CFString,
            totalFrames,
            nil
        ) else {
            throw CreationExportError.ioFailed("Unable to create GIF destination")
        }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProperties as CFDictionary)

        let delay = 1.0 / fps
        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ]
        ]

        for frameIndex in 0..<totalFrames {
            try Task.checkCancellation()
            guard let cgImage = await frameProvider(frameIndex) else {
                throw CreationExportError.renderFailed
            }
            CGImageDestinationAddImage(dest, cgImage, frameProperties as CFDictionary)
            progress?(Double(frameIndex + 1) / Double(totalFrames))
        }

        guard CGImageDestinationFinalize(dest) else {
            throw CreationExportError.ioFailed("Failed to finalize GIF")
        }
    }

    // MARK: - SVG Export (Image & Animation)

    private static func buildImageSVG(_ document: ImageDocument, assets: [String: URL]) -> String {
        let w = formatNum(document.canvas.width)
        let h = formatNum(document.canvas.height)
        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(w)" height="\#(h)" viewBox="0 0 \#(w) \#(h)">"#,
        ]

        if let bg = document.canvas.background {
            lines.append(#"  <rect width="100%" height="100%" fill="\#(svgColor(bg))" fill-opacity="\#(formatNum(bg.a))" />"#)
        }

        for layer in document.layers where layer.isVisible && layer.opacity > 0.001 {
            let cx = formatNum(layer.x + layer.width * 0.5)
            let cy = formatNum(layer.y + layer.height * 0.5)
            let transform = abs(layer.rotation) > 0.001 ? #" transform="rotate(\#(formatNum(layer.rotation)) \#(cx) \#(cy))""# : ""
            lines.append(#"  <g opacity="\#(formatNum(layer.opacity))"\#(transform)>"#)
            lines.append(contentsOf: svgNodes(
                for: layer.kind,
                x: layer.x,
                y: layer.y,
                width: layer.width,
                height: layer.height,
                assets: assets,
                indent: "    "
            ))
            lines.append("  </g>")
        }

        lines.append("</svg>")
        return lines.joined(separator: "\n")
    }

    private static func buildAnimationSVG(_ document: AnimationDocument, assets: [String: URL]) -> String {
        let w = formatNum(document.canvas.width)
        let h = formatNum(document.canvas.height)
        let dur = formatNum(document.duration)
        let repeatCount = document.isLooping ? "indefinite" : "1"
        var lines: [String] = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(w)" height="\#(h)" viewBox="0 0 \#(w) \#(h)">"#,
        ]

        if let bg = document.canvas.background {
            lines.append(#"  <rect width="100%" height="100%" fill="\#(svgColor(bg))" fill-opacity="\#(formatNum(bg.a))" />"#)
        }

        for element in document.elements where element.isVisible {
            let state = CreationRenderer.evaluateElement(element, at: 0)
            let halfW = state.width * 0.5
            let halfH = state.height * 0.5
            lines.append(#"  <g transform="translate(\#(formatNum(state.x)), \#(formatNum(state.y))) rotate(\#(formatNum(state.rotation))) scale(\#(formatNum(state.scaleX)), \#(formatNum(state.scaleY)))" opacity="\#(formatNum(state.opacity))">"#)

            // Emit SMIL animations for animated opacity / position / rotation
            let opacityFrames = element.keyframes.filter { $0.property == .opacity }.sorted { $0.time < $1.time }
            if opacityFrames.count >= 2 {
                let values = opacityFrames.compactMap { kf -> String? in
                    if case .number(let v) = kf.value { return formatNum(v) }
                    return nil
                }.joined(separator: ";")
                let keyTimes = opacityFrames.map { formatNum(min(1, max(0, $0.time / max(0.01, document.duration)))) }.joined(separator: ";")
                lines.append(#"    <animate attributeName="opacity" values="\#(values)" keyTimes="\#(keyTimes)" dur="\#(dur)s" repeatCount="\#(repeatCount)" />"#)
            }

            let sampleCount = min(30, max(2, Int(ceil(document.duration * 6))))
            if !element.keyframes.isEmpty {
                var translates: [String] = []
                var keyTimes: [String] = []
                for idx in 0...sampleCount {
                    let t = document.duration * Double(idx) / Double(sampleCount)
                    let s = CreationRenderer.evaluateElement(element, at: t)
                    translates.append("\(formatNum(s.x)) \(formatNum(s.y))")
                    keyTimes.append(formatNum(Double(idx) / Double(sampleCount)))
                }
                lines.append(#"    <animateTransform attributeName="transform" type="translate" values="\#(translates.joined(separator: ";"))" keyTimes="\#(keyTimes.joined(separator: ";"))" dur="\#(dur)s" repeatCount="\#(repeatCount)" />"#)
            }

            switch element.kind {
            case .image(let content):
                lines.append(contentsOf: svgNodes(
                    for: .image(content),
                    x: -halfW,
                    y: -halfH,
                    width: state.width,
                    height: state.height,
                    assets: assets,
                    indent: "    "
                ))
            case .text(var content):
                if let fill = state.fillColor { content.color = fill }
                lines.append(contentsOf: svgNodes(
                    for: .text(content),
                    x: -halfW,
                    y: -halfH,
                    width: state.width,
                    height: state.height,
                    assets: assets,
                    indent: "    "
                ))
            case .shape(var content):
                if let fill = state.fillColor { content.fillColor = fill }
                if let stroke = state.strokeColor { content.strokeColor = stroke }
                content.cornerRadius = state.cornerRadius
                lines.append(contentsOf: svgNodes(
                    for: .shape(content),
                    x: -halfW,
                    y: -halfH,
                    width: state.width,
                    height: state.height,
                    assets: assets,
                    indent: "    "
                ))
            case .group:
                break
            }

            lines.append("  </g>")
        }

        lines.append("</svg>")
        return lines.joined(separator: "\n")
    }

    private static func svgNodes(
        for kind: ImageLayerKind,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        assets: [String: URL],
        indent: String
    ) -> [String] {
        switch kind {
        case .image(let content):
            guard let url = assets[content.assetID],
                  let data = try? Data(contentsOf: url) else {
                return []
            }
            let mime = url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg"
                ? "image/jpeg" : "image/png"
            let base64 = data.base64EncodedString()
            let preserve = content.contentMode == .stretch ? "none" : (content.contentMode == .fill ? "xMidYMid slice" : "xMidYMid meet")
            return [
                #"\#(indent)<image x="\#(formatNum(x))" y="\#(formatNum(y))" width="\#(formatNum(width))" height="\#(formatNum(height))" preserveAspectRatio="\#(preserve)" href="data:\#(mime);base64,\#(base64)" />"#
            ]

        case .text(let content):
            var out: [String] = []
            if let bg = content.backgroundColor, bg.a > 0.001 {
                out.append(#"\#(indent)<rect x="\#(formatNum(x))" y="\#(formatNum(y))" width="\#(formatNum(width))" height="\#(formatNum(height))" rx="10" fill="\#(svgColor(bg))" fill-opacity="\#(formatNum(bg.a))" />"#)
            }
            let tx: Double
            switch content.alignment {
            case .leading: tx = x + 8
            case .center: tx = x + width * 0.5
            case .trailing: tx = x + width - 8
            }
            let ty = y + height * 0.5 + content.fontSize * 0.35
            let escaped = escapeXML(content.text)
            let family = content.fontName == "System" ? "-apple-system, BlinkMacSystemFont, sans-serif" : escapeXML(content.fontName)
            let strokeAttr: String
            if let stroke = content.strokeColor, content.strokeWidth > 0 {
                strokeAttr = #" stroke="\#(svgColor(stroke))" stroke-width="\#(formatNum(content.strokeWidth))""#
            } else {
                strokeAttr = ""
            }
            out.append(#"\#(indent)<text x="\#(formatNum(tx))" y="\#(formatNum(ty))" fill="\#(svgColor(content.color))" fill-opacity="\#(formatNum(content.color.a))" font-family="\#(family)" font-size="\#(formatNum(content.fontSize))" font-weight="\#(content.fontWeight.cssWeight)" text-anchor="\#(content.alignment.svgAnchor)"\#(strokeAttr)>\#(escaped)</text>"#)
            return out

        case .shape(let content):
            let fill = content.fillColor.map { #"fill="\#(svgColor($0))" fill-opacity="\#(formatNum($0.a))""# } ?? #"fill="none""#
            let stroke: String
            if let s = content.strokeColor, content.strokeWidth > 0 {
                stroke = #" stroke="\#(svgColor(s))" stroke-opacity="\#(formatNum(s.a))" stroke-width="\#(formatNum(content.strokeWidth))""#
            } else {
                stroke = ""
            }
            switch content.shape {
            case .rectangle:
                return [#"\#(indent)<rect x="\#(formatNum(x))" y="\#(formatNum(y))" width="\#(formatNum(width))" height="\#(formatNum(height))" \#(fill)\#(stroke) />"#]
            case .roundedRectangle:
                let rx = formatNum(min(content.cornerRadius, min(width, height) * 0.5))
                return [#"\#(indent)<rect x="\#(formatNum(x))" y="\#(formatNum(y))" width="\#(formatNum(width))" height="\#(formatNum(height))" rx="\#(rx)" \#(fill)\#(stroke) />"#]
            case .ellipse:
                return [#"\#(indent)<ellipse cx="\#(formatNum(x + width * 0.5))" cy="\#(formatNum(y + height * 0.5))" rx="\#(formatNum(width * 0.5))" ry="\#(formatNum(height * 0.5))" \#(fill)\#(stroke) />"#]
            case .line:
                let color = content.strokeColor ?? content.fillColor ?? .white
                let sw = max(2, content.strokeWidth)
                return [#"\#(indent)<line x1="\#(formatNum(x))" y1="\#(formatNum(y + height * 0.5))" x2="\#(formatNum(x + width))" y2="\#(formatNum(y + height * 0.5))" stroke="\#(svgColor(color))" stroke-width="\#(formatNum(sw))" stroke-linecap="round" />"#]
            case .arrow:
                let color = content.strokeColor ?? content.fillColor ?? .white
                let sw = max(2, content.strokeWidth)
                let midY = y + height * 0.5
                let head = min(height * 0.6, min(width * 0.35, 36))
                let d = "M \(formatNum(x)) \(formatNum(midY)) L \(formatNum(x + width - head * 0.4)) \(formatNum(midY)) M \(formatNum(x + width - head)) \(formatNum(midY - head * 0.5)) L \(formatNum(x + width)) \(formatNum(midY)) L \(formatNum(x + width - head)) \(formatNum(midY + head * 0.5))"
                return [#"\#(indent)<path d="\#(d)" fill="none" stroke="\#(svgColor(color))" stroke-width="\#(formatNum(sw))" stroke-linecap="round" stroke-linejoin="round" />"#]
            }
        }
    }

    private static func svgColor(_ color: CreationColor) -> String {
        let r = Int(round(color.r * 255))
        let g = Int(round(color.g * 255))
        let b = Int(round(color.b * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    private static func formatNum(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.2f", value)
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
