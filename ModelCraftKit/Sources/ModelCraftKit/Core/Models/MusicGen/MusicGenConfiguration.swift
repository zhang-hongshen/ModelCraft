//
//  MusicGenConfiguration.swift
//  ModelCraft
//
//  Created by Hongshen on 28/5/26.
//

import Foundation

import HuggingFace

struct MusicGenConfiguration: Sendable {
    
    var id: String
    let audioEncoderParameters: MusicGenAudioEncoderParameters
    let textEncoderParameters: MusicGenTextEncoderParameters
    let decoderParameters: MusicGenDecoderParameters
    let defaultParameters: @Sendable () -> MusicGenEvaluateParameters
    
    init(id: String, audioEncoderParameters: MusicGenAudioEncoderParameters, textEncoderParameters: MusicGenTextEncoderParameters, decoderParameters: MusicGenDecoderParameters, defaultParameters: @Sendable @escaping () -> MusicGenEvaluateParameters) {
        self.id = id
        self.audioEncoderParameters = audioEncoderParameters
        self.textEncoderParameters = textEncoderParameters
        self.decoderParameters = decoderParameters
        self.defaultParameters = defaultParameters
    }
    
    
    func download(
        hub: HubCache = .default, progressHandler: @escaping (Progress) -> Void = { _ in }
    ) async throws {
        let repo = self.id
        try await hub.downloadSnapshot(
            id: repo, matching: ["*.json", "state_dict.bin"], progressHandler: progressHandler)
        try await audioEncoderParameters.download(hub: hub, progressHandler: progressHandler)
        try await textEncoderParameters.download(hub: hub, progressHandler: progressHandler)
    }
    
    static let small = MusicGenConfiguration(
        id: "facebook/musicgen-small",
        audioEncoderParameters: MusicGenAudioEncoderParameters(
            id: "mlx-community/encodec-32khz-float32",
            audioChannels: 1,
            chunkLengthS: nil,
            codebookDim: 128,
            codebookSize: 2048,
            compress: 2,
            dilationGrowthRate: 2,
            hiddenSize: 128,
            kernelSize: 7,
            lastKernelSize: 7,
            normalize: false,
            normType: "weight_norm",
            numFilters: 64,
            numLstmLayers: 2,
            numResidualLayers: 1,
            overlap: nil,
            padMode: .reflect,
            residualKernelSize: 3,
            samplingRate: 32000,
            targetBandwidths: [2.2],
            trimRightRatio: 1.0,
            upsamplingRatios: [8, 5, 4, 4],
            useCausalConv: false,
            useConvShortcut: false
        ),
        textEncoderParameters: MusicGenTextEncoderParameters(
            id: "google/t5-base",
            decoderStartTokenId: 0,
            dim: 768,
            dimFf: 3072,
            dimKv: 64,
            feedForwardProj: "relu",
            layerNormEpsilon: 1e-6,
            numDecoderLayers: 12,
            numHeads: 12,
            numLayers: 12,
            relativeAttentionMaxDistance: 128,
            relativeAttentionNumBuckets: 32,
            tieWordEmbeddings: true,
            vocabSize: 32128
        ),
        decoderParameters: MusicGenDecoderParameters(
            bosTokenId: 2048, ffnDim: 4096, hiddenSize: 1024, numAttentionHeads: 16, numCodebooks: 4, numHiddenLayers: 24),
        defaultParameters: { MusicGenEvaluateParameters() },
    )
    
    static let medium = MusicGenConfiguration(
        id: "facebook/musicgen-medium",
        audioEncoderParameters: MusicGenAudioEncoderParameters(
            id: "mlx-community/encodec-32khz-float32",
            audioChannels: 1,
            chunkLengthS: nil,
            codebookDim: 128,
            codebookSize: 2048,
            compress: 2,
            dilationGrowthRate: 2,
            hiddenSize: 128,
            kernelSize: 7,
            lastKernelSize: 7,
            normalize: false,
            normType: "weight_norm",
            numFilters: 64,
            numLstmLayers: 2,
            numResidualLayers: 1,
            overlap: nil,
            padMode: .reflect,
            residualKernelSize: 3,
            samplingRate: 32000,
            targetBandwidths: [2.2],
            trimRightRatio: 1.0,
            upsamplingRatios: [8, 5, 4, 4],
            useCausalConv: false,
            useConvShortcut: false
        ),
        textEncoderParameters: MusicGenTextEncoderParameters(
            id: "google/t5-base",
            decoderStartTokenId: 0,
            dim: 768,
            dimFf: 3072,
            dimKv: 64,
            feedForwardProj: "relu",
            layerNormEpsilon: 1e-6,
            numDecoderLayers: 12,
            numHeads: 12,
            numLayers: 12,
            relativeAttentionMaxDistance: 128,
            relativeAttentionNumBuckets: 32,
            tieWordEmbeddings: true,
            vocabSize: 32128),
        decoderParameters: MusicGenDecoderParameters(
            bosTokenId: 2048, ffnDim: 6144, hiddenSize: 1536, numAttentionHeads: 24, numCodebooks: 4, numHiddenLayers: 48),
        defaultParameters: { MusicGenEvaluateParameters() },
    )
    
    static let large = MusicGenConfiguration(
        id: "facebook/musicgen-large",
        audioEncoderParameters: MusicGenAudioEncoderParameters(
            id: "mlx-community/encodec-32khz-float32",
            audioChannels: 1,
            chunkLengthS: nil,
            codebookDim: 128,
            codebookSize: 2048,
            compress: 2,
            dilationGrowthRate: 2,
            hiddenSize: 128,
            kernelSize: 7,
            lastKernelSize: 7,
            normalize: false,
            normType: "weight_norm",
            numFilters: 64,
            numLstmLayers: 2,
            numResidualLayers: 1,
            overlap: nil,
            padMode: .reflect,
            residualKernelSize: 3,
            samplingRate: 32000,
            targetBandwidths: [2.2],
            trimRightRatio: 1.0,
            upsamplingRatios: [8, 5, 4, 4],
            useCausalConv: false,
            useConvShortcut: false
        ),
        textEncoderParameters: MusicGenTextEncoderParameters(
            id: "google/t5-base",
            decoderStartTokenId: 0,
            dim: 768,
            dimFf: 3072,
            dimKv: 64,
            feedForwardProj: "relu",
            layerNormEpsilon: 1e-6,
            numDecoderLayers: 12,
            numHeads: 12,
            numLayers: 12,
            relativeAttentionMaxDistance: 128,
            relativeAttentionNumBuckets: 32,
            tieWordEmbeddings: true,
            vocabSize: 32128),
        decoderParameters: MusicGenDecoderParameters(
            bosTokenId: 2048, ffnDim: 8192, hiddenSize: 2048, numAttentionHeads: 32, numCodebooks: 4, numHiddenLayers: 48),
        defaultParameters: { MusicGenEvaluateParameters() },
    )
}

struct MusicGenEvaluateParameters {
    var prompt: String = ""
    var maxSteps: Int = 500
    var topK: Int = 250
    var temperature: Float = 1.0
    var guidanceCoef: Float = 3.0
}

enum PadMode: String, Codable, Sendable {
    case reflect, zero
}

struct MusicGenAudioEncoderParameters: Codable, Sendable {
    let id: String
    let audioChannels: Int
    let chunkLengthS: Float?
    let codebookDim: Int
    let codebookSize: Int
    let compress: Int
    let dilationGrowthRate: Int
    let hiddenSize: Int
    let kernelSize: Int
    let lastKernelSize: Int
    let normalize: Bool
    let normType: String
    let numFilters: Int
    let numLstmLayers: Int
    let numResidualLayers: Int
    let overlap: Float?
    let padMode: PadMode
    let residualKernelSize: Int
    let samplingRate: Int
    let targetBandwidths: [Float]
    let trimRightRatio: Float?
    let upsamplingRatios: [Int]
    let useCausalConv: Bool
    let useConvShortcut: Bool?
    
    func download(
        hub: HubCache = .default, progressHandler: @escaping (Progress) -> Void = { _ in }
    ) async throws {
        let repo = self.id
        try await hub.downloadSnapshot(
            id: repo, matching: ["*.json", "*.safetensors", "*.model"], progressHandler: progressHandler)
    }
}

struct MusicGenTextEncoderParameters: Codable, Sendable {
    let id: String
    let decoderStartTokenId: Int
    let dim: Int
    let dimFf: Int
    let dimKv: Int
    let feedForwardProj: String?
    let layerNormEpsilon: Float
    let numDecoderLayers: Int
    let numHeads: Int
    let numLayers: Int
    let relativeAttentionMaxDistance: Int
    let relativeAttentionNumBuckets: Int
    let tieWordEmbeddings: Bool
    let vocabSize: Int
    
    func download(
        hub: HubCache = .default, progressHandler: @escaping (Progress) -> Void = { _ in }
    ) async throws {
        let repo = self.id
        try await hub.downloadSnapshot(
            id: repo, matching: ["*.json", "*.safetensors", "*.model"], progressHandler: progressHandler)
    }
    
}

struct MusicGenDecoderParameters: Codable, Sendable {
    let bosTokenId: Int
    let ffnDim: Int
    let hiddenSize: Int
    let numAttentionHeads: Int
    let numCodebooks: Int
    let numHiddenLayers: Int
}




