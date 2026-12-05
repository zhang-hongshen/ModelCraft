// Swift adaptation of higurashi-ai/Haru. See docs/licenses/Haru.txt.
import Foundation
import HuggingFace
import MLX
import MLXLMCommon

public struct HaruFrame: Sendable {
    public let audio: [Float]
    public let text: String
    public let token: Int
}

/// One serialized duplex stream. Start emits frame zero before the first microphone frame arrives.
/// Pass successive 3,200-sample mono PCM frames at 24 kHz, including silence while the model speaks.
public actor HaruDuplexSession {
    private var model: HaruModel?
    private var cache = [KVCache]()
    private var encoderState = [MLXArray]()
    private var encoderFrontState = [MLXArray]()
    private var frontOutputs = [MLXArray]()
    private var frontSteps = 0
    private var pendingPCM = [Float]()
    private var decoderState = [MLXArray]()
    private var token: MLXArray?
    private var latent: MLXArray?
    private var pendingTokens = [Int]()
    private var textHistory = [Int]()
    private var inGap = false
    private var penalties: (ids: MLXArray, values: MLXArray)?
    private var position = 0
    private var eopBias: Float = 0
    private let sampler = GenerateParameters(temperature: 0.7, topK: 25).sampler()
    private static let pad = 248076
    private static let eop = 248071

    private var residency: WiredMemoryTicket?

    private init(model: HaruModel, residency: WiredMemoryTicket) {
        self.model = model
        self.residency = residency
    }

    /// Open a Live Chat session, downloading the checkpoint on first use.
    public static func load(
        from hub: HubCache = .default,
        progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async throws -> HaruDuplexSession {
        guard HaruConfiguration.isCompatible else { throw HaruError.incompatibleDevice }
        try Task.checkCancellation()
        let directory: URL
        if let cached = HaruConfiguration.downloadedDirectory(in: hub) {
            directory = cached
        } else {
            directory = try await HaruConfiguration.download(in: hub, progress: progress)
            try Task.checkCancellation()
        }
        let bytes = Int(HaruConfiguration.runtimeBytes)
        let ticket = MLXLMCommon.WiredSumPolicy(cap: Int(ModelStoreHardware.current.modelMemoryBudget)).ticket(size: bytes)
        let limit = await ticket.start()
        do {
            try Task.checkCancellation()
            guard limit >= bytes else { throw HaruError.incompatibleDevice }
            let model = try HaruModel(directory: directory)
            Memory.clearCache()
            try Task.checkCancellation()
            return HaruDuplexSession(model: model, residency: ticket)
        } catch {
            Memory.clearCache()
            _ = await ticket.end()
            throw error
        }
    }

    public func unload() async {
        reset()
        model = nil
        Memory.clearCache()
        let ticket = residency
        residency = nil
        _ = await ticket?.end()
    }

    deinit {
        if let ticket = residency { Task { _ = await ticket.end() } }
    }

    private func reset() {
        cache.removeAll()
        encoderState.removeAll()
        encoderFrontState.removeAll()
        frontOutputs.removeAll()
        frontSteps = 0
        pendingPCM.removeAll()
        decoderState.removeAll()
        token = nil
        latent = nil
        pendingTokens.removeAll()
        textHistory.removeAll()
        inGap = false
        penalties = nil
        position = 0
    }

    public func start(systemPrompt: String = "", reference: [Float] = [], speakFirst: Bool = false,
                      eopBias: Float = 0) throws -> HaruFrame {
        guard let model else { throw HaruError.modelUnloaded }
        guard eopBias.isFinite else { throw HaruError.invalidInput }
        let ids = systemPrompt.isEmpty ? [] : model.tokenizer.encode(
            text: "<|im_start|>system\n" + systemPrompt + "<|im_end|>\n", addSpecialTokens: false)
        let reference = reference.suffix(180 * HaruConfiguration.sampleRate)
        try Task.checkCancellation()
        let hop = HaruConfiguration.frameSamples
        guard ids.count + (reference.count + hop - 1) / hop + 2 < HaruConfiguration.positionLimit else { throw HaruError.contextLimit }
        reset()
        self.eopBias = eopBias
        cache = (1...32).map { $0.isMultiple(of: 4) ? KVCacheSimple() as KVCache : MambaCache() as KVCache }
        do {
            var hidden: MLXArray?
            for start in stride(from: 0, to: ids.count, by: 128) {
                try Task.checkCancellation()
                let tokens = MLXArray(Array(ids[start..<min(start + 128, ids.count)])).reshaped(1, -1)
                hidden = forward(model, tokens: tokens, audio: nil)
            }
            var referenceState = [MLXArray]()
            var room: MLXArray?
            var minEnergy = Float.infinity
            let noiseScale = MLXRandom.normal([1]) * 0.625
            for start in stride(from: reference.startIndex, to: reference.endIndex, by: hop) {
                try Task.checkCancellation()
                let end = min(start + hop, reference.endIndex)
                var samples = Array(reference[start..<end])
                let whole = samples.count == hop
                samples.append(contentsOf: repeatElement(0, count: hop - samples.count))
                let mean = model.encoder.run(MLXArray(samples).reshaped(-1, 1), state: &referenceState)
                let voice = mean + noiseScale * MLXRandom.normal(mean.shape)
                if whole {
                    let energy = samples.reduce(Float.zero) { $0 + $1 * $1 }
                    if energy < minEnergy {
                        minEnergy = energy
                        room = voice
                    }
                }
                let id = end == reference.endIndex ? Self.eop : Self.pad
                hidden = forward(model, tokens: MLXArray([id]).reshaped(1, 1), audio: model.project(voice, speaker: "model"))
                eval(referenceState)
            }
            if speakFirst || hidden == nil {
                var state = [MLXArray]()
                var silence = MLXArray.zeros([1, 64])
                for _ in 0..<16 {
                    try Task.checkCancellation()
                    silence = model.encoder.run(.zeros([hop, 1]), state: &state)
                    eval(silence, state)
                }
                let grid = speakFirst ? [Self.pad, Self.eop] : [Self.pad]
                let tokens = MLXArray(grid).reshaped(1, -1)
                let modelEmbedding = model.embedding[tokens] + model.project(room ?? silence, speaker: "model")
                hidden = run(model, tokens: tokens, embeddings: modelEmbedding + model.project(silence, speaker: "user"))
            }
            return emit(model, hidden: hidden!, forceSpeech: speakFirst)
        } catch {
            reset()
            throw error
        }
    }

    public func step(_ microphoneFrame: [Float]) throws -> HaruFrame {
        guard microphoneFrame.count == HaruConfiguration.frameSamples else { throw HaruError.invalidInput }
        var output: HaruFrame?
        try feed(microphoneFrame) { output = $0 }
        // Exactly one frame of input crosses exactly one output boundary, even after a partial feed.
        return output!
    }

    /// Accept arbitrary 24 kHz mono PCM chunks. Calls the sink once per completed frame
    /// before consuming more input. The caller controls backpressure and audio-device scheduling.
    public func feed(_ samples: [Float], onFrame: (HaruFrame) throws -> Void) throws {
        guard let model, token != nil else { throw HaruError.sessionNotStarted }
        let hop = 400
        var cursor = 0
        while cursor < samples.count {
            try Task.checkCancellation()
            guard position < HaruConfiguration.positionLimit else { throw HaruError.contextLimit }
            let end = min(samples.count, cursor + (8 - frontSteps) * hop - pendingPCM.count)
            pendingPCM.append(contentsOf: samples[cursor..<end])
            cursor = end
            let count = pendingPCM.count / hop * hop
            guard count > 0 else { continue }
            let pcm = MLXArray(Array(pendingPCM.prefix(count))).reshaped(-1, 1)
            pendingPCM.removeFirst(count)
            let front = model.encoder.front(pcm, state: &encoderFrontState)
            frontOutputs.append(front)
            frontSteps += front.dim(0)
            if frontSteps == 8 {
                let rows = frontOutputs.count == 1 ? front : concatenated(frontOutputs)
                let mean = model.encoder.back(rows, state: &encoderState)
                frontOutputs.removeAll(keepingCapacity: true)
                frontSteps = 0
                try onFrame(advance(model, mean: mean))
            } else {
                eval(front, encoderFrontState)
            }
        }
    }

    private func advance(_ model: HaruModel, mean: MLXArray) -> HaruFrame {
        let token = token!, latent = latent!
        let user = mean + MLXRandom.normal([1]) * 0.625 * MLXRandom.normal(mean.shape)
        let ids = token.reshaped(1, 1)
        let embeddings = model.embedding[ids] + model.project(latent, speaker: "model") + model.project(user, speaker: "user")
        let hidden = run(model, tokens: ids, embeddings: embeddings)
        return emit(model, hidden: hidden, forceSpeech: false)
    }

    private func forward(_ model: HaruModel, tokens: MLXArray, audio: MLXArray?) -> MLXArray {
        let text = model.embedding[tokens]
        let hidden = run(model, tokens: tokens, embeddings: audio.map { text + $0 } ?? text)
        eval(hidden, cache.flatMap(\.state))
        return hidden
    }

    private func run(_ model: HaruModel, tokens: MLXArray, embeddings: MLXArray) -> MLXArray {
        position += tokens.dim(1)
        return model.lm(embeddings, cache: cache)
    }

    private func emit(_ model: HaruModel, hidden: MLXArray, forceSpeech: Bool) -> HaruFrame {
        let logits = matmul(hidden, model.embedding.T).asType(.float32)
        if let penalties { logits[0..., penalties.ids] = logits[0..., penalties.ids] - penalties.values }
        let streamIDs = MLXArray([Self.pad, Self.eop])
        logits[0..., streamIDs] = matmul(hidden.asType(.float32), model.embedding[streamIDs].asType(.float32).T)
            + MLXArray([0, eopBias])
        if forceSpeech { logits[0..., MLXArray([Self.pad, Self.eop, 248044])] = MLXArray(-Float.infinity) }
        let nextToken = sampler.sample(logits: logits)
        let voice = model.nextLatent(hidden)
        let pcm = clip(model.decoder.run(voice, state: &decoderState), min: -1, max: 1)
        eval(nextToken, voice, pcm, encoderFrontState, encoderState, decoderState, cache.flatMap(\.state))
        token = nextToken
        latent = voice
        let id = nextToken.item(Int.self)
        let text: String
        if id == Self.pad || id == Self.eop {
            text = inGap ? "" : " "
            inGap = true
        } else {
            inGap = false
            pendingTokens.append(id)
            let decoded = model.tokenizer.decode(tokens: pendingTokens, skipSpecialTokens: false)
            if decoded.hasSuffix("�") {
                text = ""
            } else {
                text = decoded
                pendingTokens.removeAll(keepingCapacity: true)
            }
            if id != 248044 { updateRepetitionPenalty(id) }
        }
        return HaruFrame(audio: pcm.asArray(Float.self), text: text, token: id)
    }

    private func updateRepetitionPenalty(_ token: Int) {
        textHistory.append(token)
        if textHistory.count > 1057 { textHistory.removeFirst() }
        let last = textHistory.count - 1
        var repeated = [Int: Float]()
        for previous in max(0, last - 1024)..<last where textHistory[previous] == token {
            var length = 1
            while length < 32 && length <= previous && textHistory[previous - length] == textHistory[last - length] {
                length += 1
            }
            let next = textHistory[previous + 1]
            let penalty = min(32, 0.8 * pow(Float(1.75), Float(length - 1)))
            repeated[next] = max(repeated[next] ?? 0, penalty)
        }
        penalties = repeated.isEmpty ? nil : (MLXArray(Array(repeated.keys)), MLXArray(Array(repeated.values)))
    }
}
