// Swift adaptation of higurashi-ai/Haru. See docs/licenses/Haru.txt.
import MLX
import MLXNN

/// Per-stream causal history. Encoder and decoder never share convolution tails.
struct HaruCodec {
    enum Layer {
        case convolution(MLXArray, MLXArray, Int)
        case upsample(MLXArray, MLXArray, Int)
        case block(String)
    }

    private let layers: [Layer]
    private let weights: [String: MLXArray]

    init(weights: [String: MLXArray], decoding: Bool) {
        let prefix = decoding ? "codec.decoder" : "codec.encoder"
        self.weights = weights.filter { $0.key.hasPrefix(prefix + ".") }
        var sequence: [Layer] = []
        let ratios = decoding ? [8, 5, 5, 4, 2, 2] : [2, 2, 4, 5, 5, 8]
        let depths = decoding ? [8, 3, 3, 3, 3, 3, 3] : [3, 3, 3, 3, 3, 3, 8]
        func convolution(_ name: String, stride: Int = 1) -> Layer {
            .convolution(weights[name + ".weight"]!.transposed(0, 2, 1), weights[name + ".bias"]!, stride)
        }
        for (stage, depth) in depths.enumerated() {
            if stage == 0 {
                sequence.append(convolution(prefix + ".stem"))
            } else if decoding {
                let name = prefix + ".up.\(stage - 1)"
                let w = weights[name + ".weight"]!
                sequence.append(.upsample(w.reshaped(w.dim(0), -1), weights[name + ".bias"]!, ratios[stage - 1]))
            } else {
                sequence.append(convolution(prefix + ".down.\(stage - 1)", stride: ratios[stage - 1]))
            }
            for block in 0..<depth { sequence.append(.block(prefix + ".stages.\(stage).\(block)")) }
        }
        sequence.append(convolution(prefix + ".head"))
        layers = sequence
    }

    private static let mixer = MLXFast.metalKernel(
        name: "haru_depthwise_residual", inputNames: ["x", "n", "history", "w", "bias", "gain"],
        outputNames: ["y", "tail"], source: """
        int c = thread_position_in_grid.x, r = thread_position_in_grid.y;
        if (r < T) {
            float acc = float(bias[c]);
            for (int k = 0; k < 7; ++k) {
                int i = r + k - 6;
                float v = i < 0 ? float(history[(i+6)*C+c]) : float(n[i*C+c]);
                acc += float(w[c*7+k]) * v;
            }
            y[r*C+c] = static_cast<OutT>(float(x[r*C+c]) + float(gain[c]) * acc);
        } else {
            tail[(r-T)*C+c] = r < 6 ? history[r*C+c] : n[(r-6)*C+c];
        }
        """)

    // At the last downsampling the encoder has one row per 400 microphone samples.
    // The front can advance independently as audio arrives throughout a frame.
    private var split: Int { layers.count - 10 }

    func front(_ input: MLXArray, state: inout [MLXArray]) -> MLXArray {
        run(input, layers: layers[..<split], state: &state)
    }

    func back(_ input: MLXArray, state: inout [MLXArray]) -> MLXArray {
        run(input, layers: layers[split...], state: &state).asType(.float32)
    }

    func run(_ input: MLXArray, state: inout [MLXArray]) -> MLXArray {
        run(input, layers: layers[...], state: &state).asType(.float32)
    }

    private func run(_ input: MLXArray, layers: ArraySlice<Layer>, state: inout [MLXArray]) -> MLXArray {
        var x = input.asType(.bfloat16)
        var next = [MLXArray]()
        next.reserveCapacity(layers.count)
        for (index, layer) in layers.enumerated() {
            func history(_ shape: [Int]) -> MLXArray {
                state.isEmpty ? .zeros(shape, dtype: .bfloat16) : state[index]
            }
            switch layer {
            case let .convolution(w, bias, stride):
                let context = w.dim(1) - stride
                let joined = concatenated([history([context, x.dim(1)]), x])
                next.append(contiguous(joined[(-context)...]))
                x = conv1d(joined.expandedDimensions(axis: 0), w, stride: stride).squeezed(axis: 0) + bias
            case let .upsample(w, bias, stride):
                let projected = matmul(x, w).reshaped(-1, bias.size, 2, stride).transposed(0, 2, 3, 1)
                let second = projected[0..., 1]
                let overlap = concatenated([history([stride, bias.size]).expandedDimensions(axis: 0), second[..<(-1)]])
                x = (projected[0..., 0] + overlap).reshaped(-1, bias.size) + bias
                next.append(contiguous(second[-1]))
            case let .block(name):
                func p(_ suffix: String) -> MLXArray { weights[name + "." + suffix]! }
                let channels = x.dim(1)
                let n = MLXFast.rmsNorm(x, weight: p("norm.weight"), eps: 1e-5)
                let outputs = Self.mixer(
                    [x, n, history([6, channels]), p("conv.weight"), p("conv.bias"), p("gamma")],
                    template: [("OutT", x.dtype), ("T", x.dim(0)), ("C", channels)], grid: (channels, x.dim(0) + 6, 1),
                    threadGroup: (min(channels, 256), 1, 1), outputShapes: [x.shape, [6, channels]],
                    outputDTypes: [.bfloat16, .bfloat16])
                next.append(outputs[1])
                let h = MLXFast.rmsNorm(outputs[0], weight: p("ffn_norm.weight"), eps: 1e-5)
                let up = gelu(addMM(p("fc1.bias"), h, p("fc1.weight").T))
                x = outputs[0] + p("ffn_gamma") * addMM(p("fc2.bias"), up, p("fc2.weight").T)
            }
        }
        state = next
        return x
    }
}
