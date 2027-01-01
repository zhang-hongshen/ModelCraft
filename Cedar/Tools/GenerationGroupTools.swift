import Foundation
import MLXLMCommon
import ModelCraftKit
import SwiftData

nonisolated enum GenerationGroupTools {
    static let allTools: [HostTool] = [
        generateMediaGroup,
    ]

    private static let generateMediaGroup = HostTool(
        name: "generate_media_group",
        schema: {
            GenerationKind.allCases.contains(where: \.isAvailable)
                ? Self.tool(for: nil).schema
                : nil
        },
        isReadOnly: false,
        activity: .createImage,
        icon: "photo.on.rectangle.angled",
        running: "Generating a media group",
        completed: "Generated a media group",
        failed: "Media group failed"
    ) { call, context in
        let result = try await call.execute(with: Self.tool(for: context.toolMessageID))
        let isError = result.items.allSatisfy { $0.status == GenerationItem.Status.failed.rawValue }
        return (result.toolResult, isError)
    }

    private static func tool(for messageID: PersistentIdentifier?) -> Tool<GenerationGroupInput, GenerationGroupOutput> {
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
            name: "generate_media_group",
            description: "Generate multiple images in one request, including different prompts or several versions of the same prompt. Video and mixed batches are also supported. Put all requests for one batch in the same call and in the requested display order. Each output appears in its own slot in the same message as soon as it finishes. Returns per-item statuses after the batch finishes. The total number of requested outputs must be between 1 and \(GenerationGroup.maximumBatchSize)." + videoGuidance,
            parameters: [
                .optional("name", type: .string, description: "Short name for the group."),
                .required("items", type: .array(elementType: .object(properties: itemParameters)),
                          description: "Ordered generation requests. Image and video requests can appear in the same group.",
                          extraProperties: ["minItems": 1, "maxItems": GenerationGroup.maximumBatchSize]),
            ]
        ) { input in
            try await generate(input, messageID: messageID)
        }
    }

    @MainActor
    private static func generate(
        _ input: GenerationGroupInput, messageID: PersistentIdentifier?
    ) async throws -> GenerationGroupOutput {
        try Task.checkCancellation()
        guard let messageID,
              let message: ModelCraftKit.Message = ModelContainer.shared.mainContext.registeredModel(for: messageID),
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

private nonisolated struct GenerationGroupInput: Codable, Sendable {
    let name: String?
    let items: [GenerationRequest]
}

private nonisolated struct GenerationGroupOutput: Codable, Sendable {
    struct Item: Codable, Sendable {
        let kind: GenerationKind
        let prompt: String
        let status: String
        let error: String?
    }

    let name: String
    let items: [Item]
}
