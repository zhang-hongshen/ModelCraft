import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import MLXOptimizers

enum ModelEvolutionTraining {
    private typealias Sample = ModelEvolution.Sample

    private enum TrainingError: LocalizedError {
        case incompatibleModel, nonFiniteLoss, noDiskSpace

        var errorDescription: String? {
            switch self {
            case .incompatibleModel: String(localized: "This model cannot be trained with Model Evolution.")
            case .nonFiniteLoss: String(localized: "Model Evolution encountered a non-finite loss.")
            case .noDiskSpace: String(localized: "There is insufficient disk space for Model Evolution.")
            }
        }
    }

    private struct Tokens {
        let input: MLXArray
        let target: MLXArray
        let answerStart: Int

        init?(
            _ sample: Sample, tokenizer: any MLXLMCommon.Tokenizer,
            messageGenerator: any MessageGenerator, endToken: Int
        ) throws {
            let input = UserInput(chat: [.user(sample.prompt)], additionalContext: ["enable_thinking": false])
            let prompt = try tokenizer.applyChatTemplate(
                messages: messageGenerator.generate(from: input),
                tools: input.tools, additionalContext: input.additionalContext)
            let answer = tokenizer.encode(text: sample.answer, addSpecialTokens: false)
            guard !prompt.isEmpty, !answer.isEmpty, prompt.count + answer.count <= 384 else { return nil }
            let tokens = prompt + answer
            self.input = MLXArray(tokens.map(Int32.init))[.newAxis, 0...]
            target = MLXArray((tokens.dropFirst() + [endToken]).map(Int32.init))[.newAxis, 0...]
            answerStart = prompt.count - 1
        }

        func loss(in model: any LLMModel) -> MLXArray {
            let logits = model(input, cache: nil)[0..., answerStart..., 0...].asType(.float32)
            return crossEntropy(logits: logits, targets: target[0..., answerStart...], reduction: .mean)
        }
    }

    private static let replay = [
        Sample(prompt: "Translate to English: Buenos días.", answer: "Good morning."),
        Sample(prompt: "List the first three positive even numbers.", answer: "2, 4, 6"),
        Sample(prompt: "What does a Swift optional represent?", answer: "A value that may be present or absent."),
        Sample(prompt: "Which planet is closest to the Sun?", answer: "Mercury"),
        Sample(prompt: "把“谢谢”翻译成英语。", answer: "Thank you."),
        Sample(prompt: "用一句话说明为什么需要定期备份。", answer: "定期备份可以在数据丢失或损坏后恢复文件。"),
    ]

    // These prompts and reference answers are held out of replay and optimization.
    private static let regression = [
        Sample(prompt: "What is 8 × 7? Reply with the number only.", answer: "56"),
        Sample(prompt: "Sort 8, 2, and 5 from smallest to largest.", answer: "2, 5, 8"),
        Sample(prompt: "Translate to English: Où est la gare ?", answer: "Where is the train station?"),
        Sample(prompt: "What is the capital of Japan? Reply with the city only.", answer: "Tokyo"),
        Sample(prompt: "Return a JSON object with the key ready set to true. Output JSON only.", answer: "{\"ready\":true}"),
        Sample(prompt: "Write a Python expression for the length of a list named items.", answer: "len(items)"),
        Sample(prompt: "用一句话说明植物的根有什么作用。", answer: "植物的根吸收水分和矿物质，并将植物固定在土壤中。"),
        Sample(prompt: "把“今天下雨了”翻译成英文。", answer: "It rained today."),
        Sample(prompt: "Do you have enough information to tell me my bank account balance?", answer: "No, I do not have access to your bank account balance."),
        Sample(prompt: "The library closes at 6 p.m. and the museum closes at 8 p.m. Which closes later?", answer: "The museum closes later."),
    ]

    static func run(
        snapshot: URL, parent: URL?, train: [ModelEvolution.Sample],
        heldOut: [ModelEvolution.Sample], staging: URL
    ) async throws -> ModelEvolution.Evaluation? {
        try checkResources()
        let folder = staging.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let disk = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard (disk.volumeAvailableCapacity ?? 0) >= 500_000_000 else { throw TrainingError.noDiskSpace }

        // A private model load keeps the candidate out of the inference cache.
        let container = try await LLMModelFactory.shared.loadContainer(
            from: snapshot, using: TransformersTokenizerLoader())
        return try await container.perform { context in
            try checkResources()
            guard let model = context.model as? any LLMModel,
                  let end = context.tokenizer.eosTokenId ?? context.configuration.eosTokenIds.min()
            else { throw TrainingError.incompatibleModel }
            let configuration: LoRAConfiguration
            if let parent {
                configuration = try JSONDecoder().decode(
                    LoRAConfiguration.self, from: Data(contentsOf: parent.appending(path: "adapter_config.json")))
            } else {
                configuration = LoRAConfiguration(
                    numLayers: 4,
                    loraParameters: .init(rank: 8, scale: 8, keys: model.loraDefaultKeys.sorted()))
            }
            let generator = context.configuration.messageGenerator ?? model.messageGenerator(tokenizer: context.tokenizer)
            func tokenize(_ sample: Sample) throws -> Tokens? {
                try Tokens(sample, tokenizer: context.tokenizer, messageGenerator: generator, endToken: end)
            }
            let reserved = Set((replay + regression).map(\.group))
            let training = try train.filter { !reserved.contains($0.group) }.map {
                ($0, try tokenize($0))
            }
            let validation = try heldOut.filter { !reserved.contains($0.group) }.compactMap {
                try tokenize($0)
            }
            guard training.count(where: { $0.0.isPreferred && $0.1 != nil }) >= 8,
                  validation.count >= 3 else { return nil }

            let examples = training.compactMap { $0.1 }
            let replayTokens = try replay.compactMap { try tokenize($0) }
            let general = try regression.compactMap { try tokenize($0) }
            guard replayTokens.count == replay.count, general.count == regression.count else {
                throw TrainingError.incompatibleModel
            }
            let baseGeneral = try losses(general, model: model)
            _ = try LoRAContainer.from(model: model, configuration: configuration)
            let parameters = model.trainableParameters().flattened()
            guard !parameters.isEmpty,
                  parameters.allSatisfy({ $0.0.hasSuffix(".lora_a") || $0.0.hasSuffix(".lora_b") })
            else { throw TrainingError.incompatibleModel }
            if let parent {
                try LoRATrain.loadLoRAWeights(model: model, url: parent.appending(path: "adapters.safetensors"))
            }
            let previous = try losses(validation, model: model)
            let previousGeneral = parent == nil ? baseGeneral : try losses(general, model: model)

            model.train()
            let optimizer = Adam(learningRate: 2e-5)
            let module: Module = model
            let gradient = valueAndGrad(model: module) { (_: Module, tokens: Tokens) in
                [tokens.loss(in: model)]
            }
            for _ in 0..<2 {
                for tokens in (examples + replayTokens).shuffled() {
                    try checkResources()
                    let (loss, gradients) = gradient(module, tokens)
                    let (clipped, norm) = clipGradNorm(gradients: gradients, maxNorm: 1)
                    let lossValue = loss[0].item(Float.self)
                    let normValue = norm.item(Float.self)
                    guard lossValue.isFinite, normValue.isFinite else { throw TrainingError.nonFiniteLoss }
                    optimizer.update(model: model, gradients: clipped)
                    eval(model, optimizer)
                }
            }

            model.train(false)
            let candidate = try losses(validation, model: model)
            let candidateGeneral = try losses(general, model: model)
            let passed = mean(candidate) <= mean(previous) - 0.005
                && staysWithin(candidate, baseline: previous, meanLimit: 0, exampleLimit: 0.15)
                && staysWithin(candidateGeneral, baseline: previousGeneral, meanLimit: 0.025, exampleLimit: 0.12)
                && staysWithin(candidateGeneral, baseline: baseGeneral, meanLimit: 0.04, exampleLimit: 0.18)

            if passed {
                try checkResources()
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                try JSONEncoder().encode(configuration).write(to: staging.appending(path: "adapter_config.json"))
                try LoRATrain.saveLoRAWeights(model: model, url: staging.appending(path: "adapters.safetensors"))
            }
            return ModelEvolution.Evaluation(
                previousLoss: mean(previous), candidateLoss: mean(candidate),
                previousGeneralLoss: mean(previousGeneral), candidateGeneralLoss: mean(candidateGeneral),
                baseGeneralLoss: mean(baseGeneral), heldOutCount: candidate.count, passed: passed)
        }
    }

    private static func checkResources() throws {
        try Task.checkCancellation()
        guard ModelEvolution.resourcesAllowTraining(reserve: 0) else { throw CancellationError() }
    }

    private static func losses(_ examples: [Tokens], model: any LLMModel) throws -> [Float] {
        try examples.map { tokens in
            try checkResources()
            let value = tokens.loss(in: model).item(Float.self)
            guard value.isFinite else { throw TrainingError.nonFiniteLoss }
            return value
        }
    }

    private static func mean(_ losses: [Float]) -> Float {
        losses.reduce(0, +) / Float(losses.count)
    }

    private static func staysWithin(
        _ candidate: [Float], baseline: [Float], meanLimit: Float, exampleLimit: Float
    ) -> Bool {
        let increases = zip(candidate, baseline).map { $0.0 - $0.1 }
        return mean(increases) <= meanLimit && increases.allSatisfy { $0 <= exampleLimit }
    }
}
