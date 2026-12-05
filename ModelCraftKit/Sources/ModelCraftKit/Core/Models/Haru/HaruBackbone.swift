// Swift adaptation of higurashi-ai/Haru. See docs/licenses/Haru.txt.
import MLX
import MLXLMCommon
import MLXNN

/// The original Haru checkpoint uses a smaller query/key normalization epsilon
/// than the generic Qwen3.5 model. The recurrence and KV storage are shared MLXLM primitives.
struct HaruBackbone {
    let weights: [String: MLXArray]

    init(tensors: inout [String: MLXArray]) throws {
        var w = [String: MLXArray]()
        func fuse(_ prefix: String, _ projections: [String], as name: String) {
            let rows = projections.map { tensors.removeValue(forKey: prefix + $0 + ".weight")! }
            let fused = concatenated(rows)
            eval(fused)
            w[prefix + name] = fused
        }
        for index in 0..<32 {
            try Task.checkCancellation()
            let prefix = "lm.layers.\(index)."
            fuse(prefix + "mlp.", ["gate_proj", "up_proj"], as: "gateUp")
            if index % 4 == 3 {
                fuse(prefix + "self_attn.", ["q_proj", "k_proj", "v_proj"], as: "qkv")
            } else {
                fuse(prefix + "linear_attn.", ["in_proj_qkv", "in_proj_z", "in_proj_b", "in_proj_a"], as: "inputs")
            }
        }
        for key in Array(tensors.keys) where key.hasPrefix("lm.") && key != "lm.embed_tokens.weight" {
            var value = tensors.removeValue(forKey: key)!
            if key.hasSuffix("conv1d.weight") {
                value = contiguous(value.transposed(0, 2, 1))
            } else if key == "lm.norm.weight" || ["_layernorm.weight", ".q_norm.weight", ".k_norm.weight"].contains(where: key.hasSuffix) {
                value = value.asType(.float32) + 1
            }
            w[key] = value
        }
        weights = w
        eval(Array(w.values))
    }

    private func norm(_ x: MLXArray, _ key: String) -> MLXArray {
        MLXFast.rmsNorm(x.asType(.float32), weight: weights[key]!, eps: 1e-6).asType(x.dtype)
    }

    func callAsFunction(_ embeddings: MLXArray, cache: [KVCache]) -> MLXArray {
        var x = embeddings
        for index in 0..<32 {
            let layer = "lm.layers.\(index)."
            let input = norm(x, layer + "input_layernorm.weight")
            let mixed: MLXArray
            if let recurrent = cache[index] as? MambaCache {
                mixed = delta(input, layer + "linear_attn.", recurrent)
            } else {
                mixed = attention(input, layer + "self_attn.", cache[index])
            }
            x = x + mixed
            let h = norm(x, layer + "post_attention_layernorm.weight")
            let (gate, up) = matmul(h, weights[layer + "mlp.gateUp"]!.T).split(axis: -1)
            x = x + matmul(silu(gate) * up, weights[layer + "mlp.down_proj.weight"]!.T)
        }
        return norm(x[0..., -1], "lm.norm.weight")
    }

    private func delta(_ x: MLXArray, _ prefix: String, _ cache: MambaCache) -> MLXArray {
        let steps = x.dim(1)
        let parts = matmul(x, weights[prefix + "inputs"]!.T).split(indices: [8192, 12288, 12320], axis: -1)
        let context = concatenated([cache[0] ?? .zeros([1, 3, 8192], dtype: x.dtype), parts[0]], axis: 1)
        cache[0] = contiguous(context[0..., (-3)...])
        let mixed = silu(conv1d(context, weights[prefix + "conv1d.weight"]!, groups: 8192))
        let qkv = mixed.split(indices: [2048, 4096], axis: -1)
        func unit(_ t: MLXArray) -> MLXArray {
            MLXFast.rmsNorm(t.reshaped(1, steps, 16, 128), weight: .mlxNone, eps: 1e-6 / 128)
        }
        let (y, state) = gatedDeltaUpdate(q: unit(qkv[0]) / 128, k: unit(qkv[1]) * (1 / Float(128).squareRoot()),
            v: qkv[2].reshaped(1, steps, 32, 128), a: parts[3].asType(.float32), b: parts[2],
            aLog: weights[prefix + "A_log"]!.asType(.float32), dtBias: weights[prefix + "dt_bias"]!, state: cache[1])
        cache[1] = state
        let normalized = MLXFast.rmsNorm(y, weight: weights[prefix + "norm.weight"]!, eps: 1e-6)
        let gated = normalized.asType(.float32) * silu(parts[1].reshaped(y.shape).asType(.float32))
        return matmul(gated.asType(x.dtype).reshaped(1, steps, -1), weights[prefix + "out_proj.weight"]!.T)
    }

    private func attention(_ x: MLXArray, _ prefix: String, _ cache: KVCache) -> MLXArray {
        let steps = x.dim(1)
        let parts = matmul(x, weights[prefix + "qkv"]!.T).split(indices: [8192, 9216], axis: -1)
        let (q, gate) = parts[0].reshaped(1, steps, 16, 512).split(axis: -1)
        func rotate(_ value: MLXArray, _ gain: String) -> MLXArray {
            MLXFast.RoPE(norm(value, prefix + gain).transposed(0, 2, 1, 3),
                dimensions: 64, traditional: false, base: 10_000_000, scale: 1, offset: cache.offset)
        }
        let query = rotate(q, "q_norm.weight")
        let key = rotate(parts[1].reshaped(1, steps, 4, 256), "k_norm.weight")
        let (k, v) = cache.update(keys: key, values: parts[2].reshaped(1, steps, 4, 256).transposed(0, 2, 1, 3))
        let y = MLXFast.scaledDotProductAttention(queries: query, keys: k, values: v,
            scale: 1 / 16, mask: steps == 1 ? .none : .causal)
        return matmul((y.transposed(0, 2, 1, 3) * sigmoid(gate)).reshaped(1, steps, -1), weights[prefix + "o_proj.weight"]!.T)
    }
}
