//
//  CreationModels.swift
//  Cedar
//

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Core Kinds & Shared Value Types

nonisolated enum CreationKind: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case image
    case video
    case animation

    var id: String { rawValue }

    var displayName: LocalizedStringResource {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .animation: "Animation"
        }
    }

    var systemImage: String {
        switch self {
        case .image: "photo.artframe"
        case .video: "film.stack"
        case .animation: "sparkles.rectangle.stack"
        }
    }

    var supportedExportFormats: [CreationExportFormat] {
        switch self {
        case .image: [.png, .jpeg, .svg]
        case .video: [.mp4, .gif]
        case .animation: [.mp4, .gif, .svg]
        }
    }
}

nonisolated enum CreationExportFormat: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case png
    case jpeg
    case svg
    case mp4
    case gif

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .png: "png"
        case .jpeg: "jpg"
        case .svg: "svg"
        case .mp4: "mp4"
        case .gif: "gif"
        }
    }

    var displayName: String {
        rawValue.uppercased()
    }
}

nonisolated struct CreationColor: Codable, Sendable, Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    static let white = CreationColor(r: 1, g: 1, b: 1, a: 1)
    static let black = CreationColor(r: 0, g: 0, b: 0, a: 1)
    static let clear = CreationColor(r: 0, g: 0, b: 0, a: 0)
    static let accentBlue = CreationColor(r: 0.22, g: 0.52, b: 0.98, a: 1)
    static let coral = CreationColor(r: 0.95, g: 0.36, b: 0.32, a: 1)
    static let emerald = CreationColor(r: 0.16, g: 0.76, b: 0.50, a: 1)
    static let darkCanvas = CreationColor(r: 0.08, g: 0.09, b: 0.11, a: 1)

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
        self.a = min(1, max(0, a))
    }

    init?(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return nil
        }
        if cleaned.count == 6 {
            self.init(
                r: Double((value >> 16) & 0xFF) / 255.0,
                g: Double((value >> 8) & 0xFF) / 255.0,
                b: Double(value & 0xFF) / 255.0,
                a: 1.0
            )
        } else {
            self.init(
                r: Double((value >> 24) & 0xFF) / 255.0,
                g: Double((value >> 16) & 0xFF) / 255.0,
                b: Double((value >> 8) & 0xFF) / 255.0,
                a: Double(value & 0xFF) / 255.0
            )
        }
    }

    var hexString: String {
        let ri = Int(round(r * 255))
        let gi = Int(round(g * 255))
        let bi = Int(round(b * 255))
        let ai = Int(round(a * 255))
        if ai < 255 {
            return String(format: "#%02X%02X%02X%02X", ri, gi, bi, ai)
        }
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    var cgColor: CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    static func interpolated(from lhs: CreationColor, to rhs: CreationColor, t: Double) -> CreationColor {
        CreationColor(
            r: lhs.r + (rhs.r - lhs.r) * t,
            g: lhs.g + (rhs.g - lhs.g) * t,
            b: lhs.b + (rhs.b - lhs.b) * t,
            a: lhs.a + (rhs.a - lhs.a) * t
        )
    }
}

nonisolated struct CreationCanvas: Codable, Sendable, Equatable, Hashable {
    var width: Double
    var height: Double
    var background: CreationColor?

    init(width: Double = 1024, height: Double = 1024, background: CreationColor? = .white) {
        self.width = max(16, width)
        self.height = max(16, height)
        self.background = background
    }

    var size: CGSize {
        CGSize(width: width, height: height)
    }

    var aspectRatio: CGFloat {
        CGFloat(width / max(1, height))
    }
}

// MARK: - Independent Media Assets

nonisolated enum CreationAssetKind: String, Codable, CaseIterable, Sendable, Hashable {
    case image
    case video
    case audio

    var systemImage: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        }
    }

    var displayName: LocalizedStringResource {
        switch self {
        case .image: "Image"
        case .video: "Video"
        case .audio: "Audio"
        }
    }
}

nonisolated struct CreationAssetMetadata: Codable, Sendable, Equatable, Hashable {
    var prompt: String?
    var modelID: String?
    var seed: Int?
    var width: Int?
    var height: Int?
    var duration: Double?
    var sourceTool: String?
    var extraParameters: [String: String]?

    init(
        prompt: String? = nil,
        modelID: String? = nil,
        seed: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        duration: Double? = nil,
        sourceTool: String? = nil,
        extraParameters: [String: String]? = nil
    ) {
        self.prompt = prompt
        self.modelID = modelID
        self.seed = seed
        self.width = width
        self.height = height
        self.duration = duration
        self.sourceTool = sourceTool
        self.extraParameters = extraParameters
    }
}

nonisolated struct CreationAsset: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: String // SHA-256 content hash
    var filename: String
    var kind: CreationAssetKind
    var mimeType: String
    var byteSize: Int64
    var createdAt: Date
    var metadata: CreationAssetMetadata
    var threadID: UUID?
    var workspaceProjectID: UUID?
    var isPinned: Bool

    init(
        id: String,
        filename: String,
        kind: CreationAssetKind,
        mimeType: String,
        byteSize: Int64,
        createdAt: Date = .now,
        metadata: CreationAssetMetadata = .init(),
        threadID: UUID? = nil,
        workspaceProjectID: UUID? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.filename = filename
        self.kind = kind
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.metadata = metadata
        self.threadID = threadID
        self.workspaceProjectID = workspaceProjectID
        self.isPinned = isPinned
    }
}

// MARK: - Shared Layer Primitives (Image / Video Overlay / Animation)

nonisolated enum MediaFillMode: String, Codable, CaseIterable, Sendable, Hashable {
    case fit
    case fill
    case stretch
}

nonisolated enum LayerBlendMode: String, Codable, CaseIterable, Sendable, Hashable {
    case normal
    case multiply
    case screen
    case overlay
    case darken
    case lighten
    case softLight

    var cgBlendMode: CGBlendMode {
        switch self {
        case .normal: .normal
        case .multiply: .multiply
        case .screen: .screen
        case .overlay: .overlay
        case .darken: .darken
        case .lighten: .lighten
        case .softLight: .softLight
        }
    }
}

nonisolated enum LayerFontWeight: String, Codable, CaseIterable, Sendable, Hashable {
    case regular
    case medium
    case semibold
    case bold
    case heavy

    var nsWeight: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }

    var cssWeight: Int {
        switch self {
        case .regular: 400
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        case .heavy: 800
        }
    }
}

nonisolated enum TextLayerAlignment: String, Codable, CaseIterable, Sendable, Hashable {
    case leading
    case center
    case trailing

    var nsAlignment: NSTextAlignment {
        switch self {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
    }

    var svgAnchor: String {
        switch self {
        case .leading: "start"
        case .center: "middle"
        case .trailing: "end"
        }
    }
}

nonisolated enum VectorShapeKind: String, Codable, CaseIterable, Sendable, Hashable {
    case rectangle
    case roundedRectangle
    case ellipse
    case line
    case arrow
}

nonisolated struct NormalizedCropRect: Codable, Sendable, Equatable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = NormalizedCropRect(x: 0, y: 0, width: 1, height: 1)

    init(x: Double = 0, y: Double = 0, width: Double = 1, height: Double = 1) {
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
        self.width = min(1 - self.x, max(0.01, width))
        self.height = min(1 - self.y, max(0.01, height))
    }

    var isFull: Bool {
        x <= 0.0001 && y <= 0.0001 && width >= 0.9999 && height >= 0.9999
    }
}

nonisolated struct ImageAdjustments: Codable, Sendable, Equatable, Hashable {
    var brightness: Double // -1...1, default 0
    var contrast: Double   // 0...2, default 1
    var saturation: Double // 0...2, default 1
    var blur: Double       // 0...50, default 0

    static let identity = ImageAdjustments()

    init(brightness: Double = 0, contrast: Double = 1, saturation: Double = 1, blur: Double = 0) {
        self.brightness = min(1, max(-1, brightness))
        self.contrast = min(2, max(0, contrast))
        self.saturation = min(2, max(0, saturation))
        self.blur = min(50, max(0, blur))
    }

    var isIdentity: Bool {
        abs(brightness) < 0.001
            && abs(contrast - 1) < 0.001
            && abs(saturation - 1) < 0.001
            && blur < 0.001
    }
}

nonisolated struct ImageLayerContent: Codable, Sendable, Equatable, Hashable {
    var assetID: String
    var contentMode: MediaFillMode

    init(assetID: String, contentMode: MediaFillMode = .fill) {
        self.assetID = assetID
        self.contentMode = contentMode
    }
}

nonisolated struct TextLayerContent: Codable, Sendable, Equatable, Hashable {
    var text: String
    var fontName: String
    var fontSize: Double
    var fontWeight: LayerFontWeight
    var color: CreationColor
    var alignment: TextLayerAlignment
    var backgroundColor: CreationColor?
    var strokeColor: CreationColor?
    var strokeWidth: Double
    var shadowColor: CreationColor?
    var shadowBlur: Double

    init(
        text: String = "Text",
        fontName: String = "System",
        fontSize: Double = 48,
        fontWeight: LayerFontWeight = .semibold,
        color: CreationColor = .white,
        alignment: TextLayerAlignment = .center,
        backgroundColor: CreationColor? = nil,
        strokeColor: CreationColor? = nil,
        strokeWidth: Double = 0,
        shadowColor: CreationColor? = CreationColor(r: 0, g: 0, b: 0, a: 0.35),
        shadowBlur: Double = 4
    ) {
        self.text = text
        self.fontName = fontName
        self.fontSize = max(6, fontSize)
        self.fontWeight = fontWeight
        self.color = color
        self.alignment = alignment
        self.backgroundColor = backgroundColor
        self.strokeColor = strokeColor
        self.strokeWidth = max(0, strokeWidth)
        self.shadowColor = shadowColor
        self.shadowBlur = max(0, shadowBlur)
    }
}

nonisolated struct ShapeLayerContent: Codable, Sendable, Equatable, Hashable {
    var shape: VectorShapeKind
    var fillColor: CreationColor?
    var strokeColor: CreationColor?
    var strokeWidth: Double
    var cornerRadius: Double

    init(
        shape: VectorShapeKind = .roundedRectangle,
        fillColor: CreationColor? = .accentBlue,
        strokeColor: CreationColor? = nil,
        strokeWidth: Double = 0,
        cornerRadius: Double = 16
    ) {
        self.shape = shape
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = max(0, strokeWidth)
        self.cornerRadius = max(0, cornerRadius)
    }
}

// MARK: - 1. Image Document

nonisolated enum ImageLayerKind: Codable, Sendable, Equatable, Hashable {
    case image(ImageLayerContent)
    case text(TextLayerContent)
    case shape(ShapeLayerContent)

    var assetID: String? {
        if case .image(let content) = self { return content.assetID }
        return nil
    }

    var systemImage: String {
        switch self {
        case .image: "photo"
        case .text: "textformat"
        case .shape: "square.on.circle"
        }
    }
}

nonisolated struct ImageLayer: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var name: String
    var kind: ImageLayerKind
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var rotation: Double // degrees
    var opacity: Double
    var blendMode: LayerBlendMode
    var isVisible: Bool
    var isLocked: Bool
    var crop: NormalizedCropRect?
    var adjustments: ImageAdjustments

    init(
        id: UUID = UUID(),
        name: String,
        kind: ImageLayerKind,
        x: Double = 0,
        y: Double = 0,
        width: Double = 512,
        height: Double = 512,
        rotation: Double = 0,
        opacity: Double = 1,
        blendMode: LayerBlendMode = .normal,
        isVisible: Bool = true,
        isLocked: Bool = false,
        crop: NormalizedCropRect? = nil,
        adjustments: ImageAdjustments = .identity
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.x = x
        self.y = y
        self.width = max(1, width)
        self.height = max(1, height)
        self.rotation = rotation
        self.opacity = min(1, max(0, opacity))
        self.blendMode = blendMode
        self.isVisible = isVisible
        self.isLocked = isLocked
        self.crop = crop
        self.adjustments = adjustments
    }
}

nonisolated struct ImageDocument: Codable, Sendable, Equatable, Hashable {
    var canvas: CreationCanvas
    var layers: [ImageLayer]

    init(canvas: CreationCanvas = CreationCanvas(width: 1024, height: 1024, background: .white), layers: [ImageLayer] = []) {
        self.canvas = canvas
        self.layers = layers
    }

    var referencedAssetIDs: Set<String> {
        Set(layers.compactMap { $0.kind.assetID })
    }
}

// MARK: - 2. Video Document (Scene + Multi-Track Timeline Hybrid)

nonisolated enum VideoTransitionKind: String, Codable, CaseIterable, Sendable, Hashable {
    case none
    case fade
    case crossDissolve
}

nonisolated struct VideoTransition: Codable, Sendable, Equatable, Hashable {
    var kind: VideoTransitionKind
    var duration: Double

    static let none = VideoTransition(kind: .none, duration: 0)

    init(kind: VideoTransitionKind = .none, duration: Double = 0.5) {
        self.kind = kind
        self.duration = kind == .none ? 0 : max(0.05, min(5.0, duration))
    }
}

nonisolated struct VideoScene: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var name: String
    var notes: String?
    var duration: Double
    var transitionOut: VideoTransition

    init(
        id: UUID = UUID(),
        name: String,
        notes: String? = nil,
        duration: Double = 5.0,
        transitionOut: VideoTransition = .none
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.duration = max(0.1, duration)
        self.transitionOut = transitionOut
    }
}

nonisolated enum VideoTrackKind: String, Codable, CaseIterable, Sendable, Hashable {
    case video
    case overlay
    case audio

    var systemImage: String {
        switch self {
        case .video: "film"
        case .overlay: "textformat.alt"
        case .audio: "waveform"
        }
    }
}

nonisolated enum VideoClipKind: Codable, Sendable, Equatable, Hashable {
    case video(assetID: String)
    case image(assetID: String)
    case text(TextLayerContent)
    case audio(assetID: String)

    var assetID: String? {
        switch self {
        case .video(let id), .image(let id), .audio(let id): id
        case .text: nil
        }
    }
}

nonisolated struct VideoClip: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var sceneID: UUID?
    var name: String
    var kind: VideoClipKind
    var startTime: Double
    var duration: Double
    var sourceIn: Double
    var volume: Double
    var opacity: Double
    var x: Double?
    var y: Double?
    var width: Double?
    var height: Double?
    var transitionIn: VideoTransition
    var transitionOut: VideoTransition

    init(
        id: UUID = UUID(),
        sceneID: UUID? = nil,
        name: String,
        kind: VideoClipKind,
        startTime: Double = 0,
        duration: Double = 5.0,
        sourceIn: Double = 0,
        volume: Double = 1.0,
        opacity: Double = 1.0,
        x: Double? = nil,
        y: Double? = nil,
        width: Double? = nil,
        height: Double? = nil,
        transitionIn: VideoTransition = .none,
        transitionOut: VideoTransition = .none
    ) {
        self.id = id
        self.sceneID = sceneID
        self.name = name
        self.kind = kind
        self.startTime = max(0, startTime)
        self.duration = max(0.1, duration)
        self.sourceIn = max(0, sourceIn)
        self.volume = min(2, max(0, volume))
        self.opacity = min(1, max(0, opacity))
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.transitionIn = transitionIn
        self.transitionOut = transitionOut
    }

    var endTime: Double {
        startTime + duration
    }
}

nonisolated struct VideoTrack: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var name: String
    var kind: VideoTrackKind
    var isMuted: Bool
    var isLocked: Bool
    var isVisible: Bool
    var clips: [VideoClip]

    init(
        id: UUID = UUID(),
        name: String,
        kind: VideoTrackKind,
        isMuted: Bool = false,
        isLocked: Bool = false,
        isVisible: Bool = true,
        clips: [VideoClip] = []
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isMuted = isMuted
        self.isLocked = isLocked
        self.isVisible = isVisible
        self.clips = clips
    }
}

nonisolated struct VideoDocument: Codable, Sendable, Equatable, Hashable {
    var canvas: CreationCanvas
    var fps: Double
    var scenes: [VideoScene]
    var tracks: [VideoTrack]

    init(
        canvas: CreationCanvas = CreationCanvas(width: 1280, height: 720, background: .black),
        fps: Double = 30,
        scenes: [VideoScene] = [],
        tracks: [VideoTrack]? = nil
    ) {
        self.canvas = canvas
        self.fps = max(1, min(60, fps))
        self.scenes = scenes
        self.tracks = tracks ?? [
            VideoTrack(name: "Video", kind: .video),
            VideoTrack(name: "Overlay", kind: .overlay),
            VideoTrack(name: "Audio", kind: .audio),
        ]
    }

    var totalDuration: Double {
        let clipsMax = tracks.flatMap(\.clips).map(\.endTime).max() ?? 0
        let scenesTotal = scenes.reduce(0) { $0 + $1.duration }
        return max(0.5, max(clipsMax, scenesTotal))
    }

    var referencedAssetIDs: Set<String> {
        Set(tracks.flatMap(\.clips).compactMap { $0.kind.assetID })
    }

    func sceneStartTime(for sceneID: UUID) -> Double {
        var offset: Double = 0
        for scene in scenes {
            if scene.id == sceneID { return offset }
            offset += scene.duration
        }
        return offset
    }
}

// MARK: - 3. Animation Document (Native 2D Keyframe Motion Graphics)

nonisolated enum AnimationElementKind: Codable, Sendable, Equatable, Hashable {
    case image(ImageLayerContent)
    case text(TextLayerContent)
    case shape(ShapeLayerContent)
    case group

    var assetID: String? {
        if case .image(let content) = self { return content.assetID }
        return nil
    }

    var systemImage: String {
        switch self {
        case .image: "photo"
        case .text: "textformat"
        case .shape: "square.on.circle"
        case .group: "square.stack.3d.up"
        }
    }
}

nonisolated struct AnimationTransformState: Codable, Sendable, Equatable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var scaleX: Double
    var scaleY: Double
    var rotation: Double // degrees
    var opacity: Double
    var cornerRadius: Double
    var fillColor: CreationColor?
    var strokeColor: CreationColor?

    init(
        x: Double = 400,
        y: Double = 300,
        width: Double = 240,
        height: Double = 160,
        scaleX: Double = 1,
        scaleY: Double = 1,
        rotation: Double = 0,
        opacity: Double = 1,
        cornerRadius: Double = 16,
        fillColor: CreationColor? = nil,
        strokeColor: CreationColor? = nil
    ) {
        self.x = x
        self.y = y
        self.width = max(1, width)
        self.height = max(1, height)
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.rotation = rotation
        self.opacity = min(1, max(0, opacity))
        self.cornerRadius = max(0, cornerRadius)
        self.fillColor = fillColor
        self.strokeColor = strokeColor
    }
}

nonisolated enum AnimationProperty: String, Codable, CaseIterable, Identifiable, Sendable, Hashable {
    case x
    case y
    case width
    case height
    case scaleX
    case scaleY
    case rotation
    case opacity
    case cornerRadius
    case fillColor
    case strokeColor

    var id: String { rawValue }

    var isColor: Bool {
        self == .fillColor || self == .strokeColor
    }

    var displayName: String {
        switch self {
        case .x: "X"
        case .y: "Y"
        case .width: "Width"
        case .height: "Height"
        case .scaleX: "Scale X"
        case .scaleY: "Scale Y"
        case .rotation: "Rotation"
        case .opacity: "Opacity"
        case .cornerRadius: "Corner Radius"
        case .fillColor: "Fill Color"
        case .strokeColor: "Stroke Color"
        }
    }
}

nonisolated enum AnimationKeyframeValue: Codable, Sendable, Equatable, Hashable {
    case number(Double)
    case color(CreationColor)
}

nonisolated enum AnimationEasing: Codable, Sendable, Equatable, Hashable {
    case linear
    case easeIn
    case easeOut
    case easeInOut
    case spring
    case cubicBezier(x1: Double, y1: Double, x2: Double, y2: Double)

    var displayName: String {
        switch self {
        case .linear: "Linear"
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .easeInOut: "Ease In-Out"
        case .spring: "Spring"
        case .cubicBezier: "Cubic Bezier"
        }
    }

    static func fromName(_ name: String) -> AnimationEasing {
        switch name.lowercased() {
        case "linear": .linear
        case "easein", "ease_in", "ease-in": .easeIn
        case "easeout", "ease_out", "ease-out": .easeOut
        case "easeinout", "ease_in_out", "ease-in-out": .easeInOut
        case "spring": .spring
        default: .easeInOut
        }
    }
}

nonisolated struct AnimationKeyframe: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var time: Double
    var property: AnimationProperty
    var value: AnimationKeyframeValue
    var easing: AnimationEasing

    init(
        id: UUID = UUID(),
        time: Double,
        property: AnimationProperty,
        value: AnimationKeyframeValue,
        easing: AnimationEasing = .easeInOut
    ) {
        self.id = id
        self.time = max(0, time)
        self.property = property
        self.value = value
        self.easing = easing
    }
}

nonisolated struct AnimationElement: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var parentID: UUID?
    var name: String
    var kind: AnimationElementKind
    var isVisible: Bool
    var isLocked: Bool
    var base: AnimationTransformState
    var keyframes: [AnimationKeyframe]

    init(
        id: UUID = UUID(),
        parentID: UUID? = nil,
        name: String,
        kind: AnimationElementKind,
        isVisible: Bool = true,
        isLocked: Bool = false,
        base: AnimationTransformState = .init(),
        keyframes: [AnimationKeyframe] = []
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.kind = kind
        self.isVisible = isVisible
        self.isLocked = isLocked
        self.base = base
        self.keyframes = keyframes
    }
}

nonisolated struct AnimationDocument: Codable, Sendable, Equatable, Hashable {
    var canvas: CreationCanvas
    var duration: Double
    var fps: Double
    var isLooping: Bool
    var elements: [AnimationElement]

    init(
        canvas: CreationCanvas = CreationCanvas(width: 1080, height: 1080, background: .darkCanvas),
        duration: Double = 4.0,
        fps: Double = 30,
        isLooping: Bool = true,
        elements: [AnimationElement] = []
    ) {
        self.canvas = canvas
        self.duration = max(0.2, duration)
        self.fps = max(1, min(60, fps))
        self.isLooping = isLooping
        self.elements = elements
    }

    var referencedAssetIDs: Set<String> {
        Set(elements.compactMap { $0.kind.assetID })
    }
}

// MARK: - Unified Creation Project Envelope, Versions, Index, Selection

nonisolated enum CreationContent: Codable, Sendable, Equatable, Hashable {
    case image(ImageDocument)
    case video(VideoDocument)
    case animation(AnimationDocument)

    var kind: CreationKind {
        switch self {
        case .image: .image
        case .video: .video
        case .animation: .animation
        }
    }

    var canvas: CreationCanvas {
        get {
            switch self {
            case .image(let doc): doc.canvas
            case .video(let doc): doc.canvas
            case .animation(let doc): doc.canvas
            }
        }
        set {
            switch self {
            case .image(var doc):
                doc.canvas = newValue
                self = .image(doc)
            case .video(var doc):
                doc.canvas = newValue
                self = .video(doc)
            case .animation(var doc):
                doc.canvas = newValue
                self = .animation(doc)
            }
        }
    }

    var referencedAssetIDs: Set<String> {
        switch self {
        case .image(let doc): doc.referencedAssetIDs
        case .video(let doc): doc.referencedAssetIDs
        case .animation(let doc): doc.referencedAssetIDs
        }
    }
}

nonisolated struct CreationProject: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var title: String
    var kind: CreationKind
    var threadID: UUID?
    var workspaceProjectID: UUID?
    var sourceMessageID: UUID?
    var revision: Int
    var createdAt: Date
    var updatedAt: Date
    var content: CreationContent

    init(
        id: UUID = UUID(),
        title: String,
        kind: CreationKind,
        threadID: UUID? = nil,
        workspaceProjectID: UUID? = nil,
        sourceMessageID: UUID? = nil,
        revision: Int = 1,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        content: CreationContent? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.threadID = threadID
        self.workspaceProjectID = workspaceProjectID
        self.sourceMessageID = sourceMessageID
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        if let content {
            self.content = content
        } else {
            switch kind {
            case .image: self.content = .image(ImageDocument())
            case .video: self.content = .video(VideoDocument())
            case .animation: self.content = .animation(AnimationDocument())
            }
        }
    }

    var referencedAssetIDs: Set<String> {
        content.referencedAssetIDs
    }

    var summary: CreationSummary {
        CreationSummary(
            id: id,
            title: title,
            kind: kind,
            threadID: threadID,
            workspaceProjectID: workspaceProjectID,
            sourceMessageID: sourceMessageID,
            revision: revision,
            createdAt: createdAt,
            updatedAt: updatedAt,
            canvasWidth: Int(content.canvas.width),
            canvasHeight: Int(content.canvas.height)
        )
    }
}

nonisolated struct CreationSummary: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    var title: String
    var kind: CreationKind
    var threadID: UUID?
    var workspaceProjectID: UUID?
    var sourceMessageID: UUID?
    var revision: Int
    var createdAt: Date
    var updatedAt: Date
    var canvasWidth: Int
    var canvasHeight: Int
}

nonisolated enum CreationEditAuthor: String, Codable, Sendable, Hashable {
    case user
    case agent
    case system

    var systemImage: String {
        switch self {
        case .user: "person"
        case .agent: "sparkles"
        case .system: "clock.arrow.circlepath"
        }
    }
}

nonisolated struct CreationVersionRecord: Codable, Identifiable, Sendable, Equatable, Hashable {
    let id: UUID
    let revision: Int
    let createdAt: Date
    let author: CreationEditAuthor
    let summary: String
    let filename: String
}

nonisolated struct CreationVersionSnapshot: Codable, Sendable, Equatable {
    let record: CreationVersionRecord
    let project: CreationProject
}

nonisolated struct CreationEditorSelection: Codable, Sendable, Equatable, Hashable {
    var selectedLayerID: UUID?
    var selectedSceneID: UUID?
    var selectedClipID: UUID?
    var selectedElementID: UUID?
    var playheadTime: Double = 0
}

nonisolated struct CreationExportOptions: Codable, Sendable, Equatable, Hashable {
    var format: CreationExportFormat
    var scale: Double = 1.0
    var jpegQuality: Double = 0.9
    var width: Int?
    var height: Int?
    var fps: Double = 30
}
