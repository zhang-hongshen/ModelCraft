// Swift adaptation of higurashi-ai/Haru. See docs/licenses/Haru.txt.
import CryptoKit
import Foundation
import struct Hub.Config
import HuggingFace
import MLX
import MLXLMCommon
import MLXNN
import MLXVLM
import Tokenizers

public enum HaruConfiguration {
    public static let repositoryID = "higurashi-ai/Haru-4B"
    public static let sampleRate = 24_000
    public static let frameSamples = 3_200
    static let files = ["config.json", "model.safetensors", "tokenizer.json", "tokenizer_config.json"]
    static let weightBytes: UInt64 = 10_540_001_798
    static let positionLimit = 27_000
    // FP32 recurrent state, codec/prefill workspace, and full attention KV for 27k frames.
    static let runtimeBytes = weightBytes + 2 * 1_073_741_824

    public static var isCompatible: Bool {
        let hardware = ModelStoreHardware.current
        return hardware.supportsMLX && hardware.modelMemoryBudget >= runtimeBytes
    }

    public static func downloadedDirectory(in hub: HubCache = .default) -> URL? {
        guard let directory = hub.cachedModelDirectory(id: repositoryID),
              files.allSatisfy({ FileManager.default.fileExists(atPath: directory.appending(path: $0).path) })
        else { return nil }
        let file = directory.appending(path: "model.safetensors").resolvingSymlinksInPath()
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              UInt64(size) == weightBytes + 111_712 else { return nil }
        return directory
    }

    public static func download(in hub: HubCache = .default, progress: @escaping (Progress) -> Void = { _ in }) async throws -> URL {
        try await hub.downloadSnapshot(id: repositoryID, matching: files, progressHandler: progress)
    }
}

public enum HaruError: Error {
    case incompatibleDevice, modelUnloaded, invalidCheckpoint, sessionNotStarted, contextLimit, invalidInput
}

final class HaruModel {
    let lm: HaruBackbone
    let embedding: MLXArray
    let encoder: HaruCodec
    let decoder: HaruCodec
    let tokenizer: any Tokenizers.Tokenizer
    let weights: [String: MLXArray]
    let scalarConditions: [MLXArray]
    let scale: MLXArray
    let bias: MLXArray

    init(directory: URL) throws {
        struct Configuration: Decodable { let lm: Qwen35Configuration.TextConfiguration }
        let config = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: directory.appending(path: "config.json")))
        guard config.lm.hiddenSize == 2560, config.lm.hiddenLayers == 32, config.lm.fullAttentionInterval == 4 else {
            throw HaruError.invalidCheckpoint
        }
        let url = directory.appending(path: "model.safetensors")
        // The official file header identifies every key, shape, dtype and offset before tensor indexing.
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.seekToEnd() == HaruConfiguration.weightBytes + 111_712 else { throw HaruError.invalidCheckpoint }
        try file.seek(toOffset: 0)
        guard let prefix = try file.read(upToCount: 8), prefix == Data([88, 180, 1, 0, 0, 0, 0, 0]),
              let header = try file.read(upToCount: 111_704),
              SHA256.hash(data: header).map({ String(format: "%02x", $0) }).joined() ==
                "da5b2cbc8cfc74030d4c90c88153c0b0e005e3e7c669777d56a4784c3856d23b"
        else { throw HaruError.invalidCheckpoint }

        tokenizer = try AutoTokenizer.from(tokenizerConfig: JSONDecoder().decode(Config.self, from: Data(contentsOf: directory.appending(path: "tokenizer_config.json"))),
            tokenizerData: JSONDecoder().decode(Config.self, from: Data(contentsOf: directory.appending(path: "tokenizer.json"))))
        var tensors = try loadArrays(url: url)
        embedding = tensors["lm.embed_tokens.weight"]!
        lm = try HaruBackbone(tensors: &tensors)
        encoder = HaruCodec(weights: tensors, decoding: false)
        decoder = HaruCodec(weights: tensors, decoding: true)
        let headLayers = (0..<4).map { "head.layers.\($0)." }
        let modulation = (headLayers + ["head.final."]).map { tensors.removeValue(forKey: $0 + "ada.weight")! }
        tensors["head.modulation"] = concatenated(modulation)
        for layer in headLayers {
            let gate = tensors.removeValue(forKey: layer + "ffn.gate_proj.weight")!
            let up = tensors.removeValue(forKey: layer + "ffn.up_proj.weight")!
            tensors[layer + "ffn.gateUp"] = concatenated([gate, up])
        }
        weights = tensors.filter { $0.key.hasPrefix("head.") || $0.key.contains("_audio_proj.") }
        scale = tensors["latent_scale"]!.asType(.float32)
        bias = tensors["latent_bias"]!.asType(.float32)
        let frequencies = exp(MLXArray(0..<128).asType(.float32) * (-log(Float(10000)) / 128))
        scalarConditions = zip(["t", "dt", "h", "omega"], [Float(0), 7, 1, 1 - 1 / Float(1.5)]).map { name, value in
            let phase = MLXArray(value).asType(.bfloat16).asType(.float32) * frequencies
            let features = concatenated([cos(phase), sin(phase)]).asType(.bfloat16)
            let prefix = "head." + name + "_embed."
            return matmul(silu(matmul(features, tensors[prefix + "fc1.weight"]!.T)), tensors[prefix + "fc2.weight"]!.T)
        }
        eval(Array(tensors.values), scalarConditions, scale, bias)
    }

    func project(_ latent: MLXArray, speaker: String) -> MLXArray {
        let name = speaker + "_audio_proj."
        let x = ((latent + bias) * scale).asType(.bfloat16)
        let h = addMM(weights[name + "fc1.bias"]!, x, weights[name + "fc1.weight"]!.T)
        return addMM(weights[name + "fc2.bias"]!, MLXFast.rmsNorm(h, weight: weights[name + "norm.weight"]!, eps: 1e-6), weights[name + "fc2.weight"]!.T)
    }

    func nextLatent(_ hidden: MLXArray) -> MLXArray {
        func linear(_ x: MLXArray, _ name: String) -> MLXArray { matmul(x, weights["head." + name + ".weight"]!.T) }
        let condition = silu(scalarConditions.reduce(linear(hidden, "cond_proj"), +))
        let modulations = matmul(condition, weights["head.modulation"]!.T).split(
            indices: [7680, 15360, 23040, 30720], axis: -1)
        let noise = MLXRandom.normal([1, 64]).asType(.bfloat16)
        var x = linear(noise, "latent_proj")
        let unit = MLXArray.mlxNone
        func normalized(_ x: MLXArray) -> MLXArray {
            MLXFast.rmsNorm(x.asType(.float32), weight: unit, eps: 1e-5).asType(.bfloat16)
        }
        for index in 0..<4 {
            let name = "layers.\(index)."
            let mod = modulations[index].split(parts: 3, axis: -1)
            let h = normalized(x) * weights["head." + name + "norm.weight"]! * (1 + mod[1]) + mod[0]
            let (gate, up) = matmul(h, weights["head." + name + "ffn.gateUp"]!.T).split(axis: -1)
            x = x + mod[2] * linear(silu(gate) * up, name + "ffn.down_proj")
        }
        let mod = modulations[4].split(parts: 2, axis: -1)
        let velocity = linear(normalized(x) * (1 + mod[1]) + mod[0], "final.proj")
        return (noise + velocity).asType(.float32) / scale - bias
    }
}
