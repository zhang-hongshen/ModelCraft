import Foundation
import SwiftData
import MLXLMCommon

enum GenerationGroupTool {
    static var schemas: [ToolSpec] {
        GenerationKind.allCases.contains(where: \.isAvailable) ? [tool(for: nil).schema] : []
    }

    static func tool(for messageID: PersistentIdentifier?) -> Tool<GenerationGroupInput, GenerationGroupOutput> {
        let kinds = GenerationKind.allCases.filter(\.isAvailable).map(\.rawValue)
        var itemParameters: [ToolParameter] = [
            .required("kind", type: .string, description: "Image or video.", extraProperties: ["enum": kinds]),
            .required("prompt", type: .string, description: "Describe what this item should depict. For video, describe motion and camera behavior."),
            .optional("versions", type: .int, description: "Number of distinct outputs for this prompt. Defaults to 1.", extraProperties: [
                "minimum": 1, "maximum": GenerationGroup.maximumBatchSize,
            ]),
        ]
        if kinds.contains(GenerationKind.video.rawValue) {
            let duration = GenerationKind.videoDurationRange
            itemParameters.append(.optional("duration", type: .int, description: "Required for video. Duration in whole seconds.",
                                            extraProperties: ["minimum": duration.lowerBound, "maximum": duration.upperBound]))
            if !GenerationKind.videoUsesFixedCanvas {
                itemParameters.append(contentsOf: [
                    .optional("ratio", type: .string, description: "Required for video. Width-to-height aspect ratio.",
                              extraProperties: ["enum": LTXVideoAspectRatio.allCases.map(\.rawValue)]),
                    .optional("resolution", type: .int, description: "Required for video. Approximate pixel count along the longer edge.",
                              extraProperties: ["enum": LTXVideoResolution.allCases.map(\.rawValue),
                                                "x-recommended": LTXVideoResolution.deviceRecommendation.rawValue]),
                ])
            }
        }

        let videoGuidance = if !kinds.contains(GenerationKind.video.rawValue) {
            ""
        } else if GenerationKind.videoUsesFixedCanvas {
            " The selected video model uses a fixed 768p canvas. Supply a duration for each video."
        } else {
            " For LTX Video items, use request_user_input to ask for aspect ratio, long-edge resolution, and duration when the user has not supplied them. Apply the same chosen settings to the batch unless the user wants per-item settings."
        }
        return Tool(
            name: ToolNames.generateMediaGroup,
            description: "Generate a named group of image and video outputs for multiple prompts or multiple versions of a prompt. Put all requests for one batch in the same call and in the requested display order. The app shows a single group card with live progress and a media browser. Returns per-item statuses after the batch finishes. The total number of requested outputs must be between 1 and \(GenerationGroup.maximumBatchSize)." + videoGuidance,
            parameters: [
                .optional("name", type: .string, description: "Short name for the group."),
                .required("items", type: .array(elementType: .object(properties: itemParameters)),
                          description: "Ordered generation requests. Image and video requests can appear in the same group.",
                          extraProperties: ["minItems": 1, "maxItems": GenerationGroup.maximumBatchSize]),
            ]
        ) { input in
            return try await generate(input, messageID: messageID)
        }
    }

    @MainActor
    private static func generate(
        _ input: GenerationGroupInput, messageID: PersistentIdentifier?
    ) async throws -> GenerationGroupOutput {
        try Task.checkCancellation()
        guard let messageID,
              let message: Message = ModelContainer.shared.mainContext.registeredModel(for: messageID),
              !message.isDeleted else { throw CancellationError() }
        let group = try GenerationGroup(name: input.name ?? "", requests: input.items)
        try message.saveGenerationGroup(group)
        let jobs = message.enqueueGenerationItems(group.items)
        await withTaskCancellationHandler {
            for job in jobs { await job.value }
        } onCancel: {
            for job in jobs { job.cancel() }
        }
        try Task.checkCancellation()

        let items = Dictionary(uniqueKeysWithValues: (message.generationGroup?.items ?? []).map { ($0.id, $0) })
        return GenerationGroupOutput(
            name: message.generationGroup?.name ?? group.name,
            items: group.items.map { original in
                let current = items[original.id]
                return .init(
                    kind: original.request.kind, prompt: original.request.prompt,
                    status: current?.status.rawValue ?? "deleted", error: current?.error)
            })
    }
}

struct GenerationGroupInput: Codable {
    let name: String?
    let items: [GenerationRequest]
}

struct GenerationGroupOutput: Codable {
    struct Item: Codable {
        let kind: GenerationKind
        let prompt: String
        let status: String
        let error: String?
    }

    let name: String
    let items: [Item]
}
