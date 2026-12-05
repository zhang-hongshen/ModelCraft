//
//  LTXVideoConfiguration.swift
//  ModelCraft
//
//  Created by Hongshen on 28/8/26.
//

//
//  LTXVideoConfiguration.swift
//  ModelCraft
//

import Foundation

import HuggingFace

public enum LTXVideoFileKey: String, Sendable, Codable {
    case transformerWeights
    case textEncoderWeights
    case tokenizer
    case vaeWeights
}

public enum LTXVideoAspectRatio: String, CaseIterable, Sendable, Codable {
    case ultraWide = "21:9"
    case landscape = "16:9"
    case photoLandscape = "3:2"
    case classicLandscape = "4:3"
    case square = "1:1"
    case classicPortrait = "3:4"
    case photoPortrait = "2:3"
    case portrait = "9:16"
    case ultraTall = "9:21"

    public var value: Double {
        Double(widthUnits) / Double(heightUnits)
    }

    public func dimensions(resolution: LTXVideoResolution) -> (width: Int, height: Int) {
        let scale = resolution.rawValue / max(widthUnits, heightUnits)
        return (widthUnits * scale, heightUnits * scale)
    }

    private var widthUnits: Int {
        switch self {
        case .ultraWide: 21
        case .landscape: 16
        case .photoLandscape: 3
        case .classicLandscape: 4
        case .square: 1
        case .classicPortrait: 3
        case .photoPortrait: 2
        case .portrait: 9
        case .ultraTall: 9
        }
    }

    private var heightUnits: Int {
        switch self {
        case .ultraWide: 9
        case .landscape: 9
        case .photoLandscape: 2
        case .classicLandscape: 3
        case .square: 1
        case .classicPortrait: 4
        case .photoPortrait: 3
        case .portrait: 16
        case .ultraTall: 21
        }
    }
}

public enum LTXVideoResolution: Int, CaseIterable, Sendable, Codable {
    case compact = 512
    case standard = 768
    case full = 1280

    public static func recommended(physicalMemory: UInt64) -> Self {
        let gibibyte = UInt64(1024 * 1024 * 1024)
        if physicalMemory < 32 * gibibyte { return .compact }
        if physicalMemory < 48 * gibibyte { return .standard }
        return .full
    }

    public static var deviceRecommendation: Self {
        recommended(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    }
}

public enum LTXVideoProgress: Equatable, Sendable {
    case preparing
    case generating(completed: Int, total: Int)
    case decoding
    case writing
}

typealias LTXVideoProgressHandler = @Sendable (LTXVideoProgress) async -> Void

struct LTXVideoEvaluateParameters: Sendable {
    var prompt: String
    var seed: UInt64?
    var ratio: LTXVideoAspectRatio
    var resolution: LTXVideoResolution
    var duration: Int

    var width: Int { ratio.dimensions(resolution: resolution).width }
    var height: Int { ratio.dimensions(resolution: resolution).height }

    var paddedWidth: Int { Self.padded(width, toMultipleOf: 32) }
    var paddedHeight: Int { Self.padded(height, toMultipleOf: 32) }

    static let frameRate = 24
    static let steps = 8
    static let decodeNoiseScale: Float = 0.025
    static let maxTokenCount = 128
    static let minimumDuration = 1
    static let maximumDuration = 10

    var frameCount: Int {
        let requestedFrames = duration * Self.frameRate
        return ((requestedFrames - 1 + 7) / 8) * 8 + 1
    }

    init(
        prompt: String,
        ratio: LTXVideoAspectRatio,
        resolution: LTXVideoResolution,
        duration: Int
    ) {
        self.prompt = prompt
        self.ratio = ratio
        self.resolution = resolution
        self.duration = duration
    }

    private static func padded(_ value: Int, toMultipleOf multiple: Int) -> Int {
        ((value + multiple - 1) / multiple) * multiple
    }
}

struct LTXVideoTransformerConfiguration: Sendable, Codable {
    let inChannels: Int
    let outChannels: Int
    let patchSize: Int
    let patchSizeT: Int
    let numAttentionHeads: Int
    let attentionHeadDim: Int
    let crossAttentionDim: Int
    let numLayers: Int
    let captionChannels: Int

    static let ltx2B = LTXVideoTransformerConfiguration(
        inChannels: 128,
        outChannels: 128,
        patchSize: 1,
        patchSizeT: 1,
        numAttentionHeads: 32,
        attentionHeadDim: 64,
        crossAttentionDim: 2048,
        numLayers: 28,
        captionChannels: 4096
    )
}

struct LTXVideoVAEConfiguration: Sendable, Codable {
    let latentChannels: Int
    let blockOutChannels: [Int]
    let layersPerBlock: [Int]
    let spatioTemporalScaling: [Bool]
    let patchSize: Int
    let patchSizeT: Int
    let spatialCompressionRatio: Int
    let temporalCompressionRatio: Int
    let scalingFactor: Float

    static let ltx = LTXVideoVAEConfiguration(
        latentChannels: 128,
        blockOutChannels: [128, 256, 512, 512],
        layersPerBlock: [4, 3, 3, 3, 4],
        spatioTemporalScaling: [true, true, true, false],
        patchSize: 4,
        patchSizeT: 1,
        spatialCompressionRatio: 32,
        temporalCompressionRatio: 8,
        scalingFactor: 1.0
    )
}

public struct LTXVideoConfiguration: Sendable {
    static let tokenizerRepositoryID = "Xenova/t5-tokenizer-new"

    public let id: String
    public let files: [LTXVideoFileKey: String]
    let transformer: LTXVideoTransformerConfiguration
    let vae: LTXVideoVAEConfiguration
    let makeParameters:
        @Sendable (String, LTXVideoAspectRatio, LTXVideoResolution, Int) -> LTXVideoEvaluateParameters

    public func download(
        hub: HubCache = .default,
        progressHandler: @escaping (Progress) -> Void = { _ in }
    ) async throws {
        try await hub.downloadSnapshot(
            id: id,
            matching: [
                files[.transformerWeights]!,
                "text_encoder/*.safetensors",
                "text_encoder/*.json",
                "tokenizer/*",
                files[.vaeWeights]!,
            ],
            progressHandler: progressHandler)

        try await hub.downloadSnapshot(
            id: Self.tokenizerRepositoryID,
            matching: ["tokenizer.json"],
            progressHandler: progressHandler)

    }

    public static let ltxv2BDistilled: LTXVideoConfiguration = LTXVideoConfiguration(
        id: "Lightricks/LTX-Video",
        files: [
            .transformerWeights: "ltxv-2b-0.9.8-distilled.safetensors",
            .textEncoderWeights: "text_encoder/model.safetensors.index.json",
            .tokenizer: "tokenizer",
            .vaeWeights: "vae/diffusion_pytorch_model.safetensors",
        ],
        transformer: .ltx2B,
        vae: .ltx,
        makeParameters: { prompt, ratio, resolution, duration in
            LTXVideoEvaluateParameters(
                prompt: prompt,
                ratio: ratio,
                resolution: resolution,
                duration: duration)
        }
    )

    init(id: String, files: [LTXVideoFileKey: String], transformer: LTXVideoTransformerConfiguration, vae: LTXVideoVAEConfiguration, makeParameters: @escaping @Sendable (String, LTXVideoAspectRatio, LTXVideoResolution, Int) -> LTXVideoEvaluateParameters) {
            self.id = id
            self.files = files
            self.transformer = transformer
            self.vae = vae
            self.makeParameters = makeParameters
        }
}
