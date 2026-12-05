import ModelCraftKit
import SwiftUI

struct GenerationGroupEditor: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var request: GenerationRequest

        init(kind: GenerationKind) {
            request = GenerationRequest(
                kind: kind, prompt: "",
                ratio: LTXVideoAspectRatio.landscape.rawValue,
                resolution: LTXVideoResolution.deviceRecommendation.rawValue,
                duration: GenerationKind.videoDurationRange.lowerBound)
        }
    }

    let onSubmit: (String, [GenerationRequest]) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var drafts = [Draft(kind: GenerationKind.image.isAvailable ? .image : .video)]
    @State private var error: String?

    private var outputCount: Int { drafts.reduce(0) { $0 + ($1.request.versions ?? 1) } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Group Name", text: $name)
                ForEach($drafts) { $draft in
                    Section {
                        TextField("Prompt", text: $draft.request.prompt, axis: .vertical)
                            .lineLimit(3...6)
                        let versions = draft.request.versions ?? 1
                        let maximum = GenerationGroup.maximumBatchSize - outputCount + versions
                        Stepper(value: defaulting($draft.request.versions, to: 1), in: 1...maximum) {
                            Text("Versions: \(versions)")
                        }
                        if draft.request.kind == .video {
                            videoParameters($draft.request)
                        }
                    } header: {
                        HStack {
                            Picker("Media Type", selection: $draft.request.kind) {
                                mediaTypes
                            }
                            .labelsHidden()

                            Spacer()
                            if drafts.count > 1 {
                                Button("Remove Prompt", systemImage: "minus.circle") {
                                    drafts.removeAll { $0.id == draft.id }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Remove Prompt")
                            }
                        }
                    }
                }

                Menu("Add Prompt", systemImage: "plus") {
                    if GenerationKind.image.isAvailable {
                        Button("Image", systemImage: "photo") { drafts.append(Draft(kind: .image)) }
                    }
                    if GenerationKind.video.isAvailable {
                        Button("Video", systemImage: "video") { drafts.append(Draft(kind: .video)) }
                    }
                }
                .disabled(outputCount >= GenerationGroup.maximumBatchSize)
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Generate \(outputCount)") {
                    do {
                        try onSubmit(name, drafts.map(\.request))
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(outputCount > GenerationGroup.maximumBatchSize || drafts.contains {
                    !$0.request.kind.isAvailable || $0.request.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                })
            }
            .padding(14)
        }
        .frame(width: 540, height: 510)
        .alert("Generation Group Error", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var mediaTypes: some View {
        if GenerationKind.image.isAvailable { Label("Image", systemImage: "photo").tag(GenerationKind.image) }
        if GenerationKind.video.isAvailable { Label("Video", systemImage: "video").tag(GenerationKind.video) }
    }

    @ViewBuilder
    private func videoParameters(_ request: Binding<GenerationRequest>) -> some View {
        if !GenerationKind.videoUsesFixedCanvas {
            Picker("Aspect Ratio", selection: defaulting(request.ratio, to: LTXVideoAspectRatio.landscape.rawValue)) {
                ForEach(LTXVideoAspectRatio.allCases, id: \.self) { ratio in
                    Text(ratio.rawValue).tag(ratio.rawValue)
                }
            }
            Picker("Resolution", selection: defaulting(request.resolution, to: LTXVideoResolution.deviceRecommendation.rawValue)) {
                ForEach(LTXVideoResolution.allCases, id: \.self) { resolution in
                    Text("\(resolution.rawValue) px").tag(resolution.rawValue)
                }
            }
        }
        let duration = defaulting(request.duration, to: GenerationKind.videoDurationRange.lowerBound)
        Stepper(value: duration, in: GenerationKind.videoDurationRange) {
            LabeledContent("Duration", value: Duration.seconds(duration.wrappedValue).formatted(.time(pattern: .minuteSecond)))
        }
    }

    private func defaulting<Value>(_ binding: Binding<Value?>, to value: Value) -> Binding<Value> {
        Binding(get: { binding.wrappedValue ?? value }, set: { binding.wrappedValue = $0 })
    }
}

struct GenerationVariantEditor: View {
    let prompt: String
    let onSubmit: (String) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editedPrompt: String
    @State private var error: String?

    init(prompt: String, onSubmit: @escaping (String) throws -> Void) {
        self.prompt = prompt
        self.onSubmit = onSubmit
        _editedPrompt = State(initialValue: prompt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Variant").font(.headline)
            TextField("Prompt", text: $editedPrompt, axis: .vertical)
                .lineLimit(4...8)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Generate") {
                    do {
                        try onSubmit(editedPrompt)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedPrompt.isEmpty || trimmedPrompt == prompt)
            }
            if let error {
                Text(error).foregroundStyle(.red)
            }
        }
        .padding()
        .frame(width: 440)
    }

    private var trimmedPrompt: String { editedPrompt.trimmingCharacters(in: .whitespacesAndNewlines) }
}
