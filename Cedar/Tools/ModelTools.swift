import Foundation
import MLXLMCommon
import ModelCraftKit

nonisolated enum ModelTools {
    static func allTools(localModelStore: LocalModelStore) -> [HostTool] {
        [
            listModels(in: localModelStore),
            selectModel(in: localModelStore),
        ]
    }

    private static func listModels(in localModelStore: LocalModelStore) -> HostTool {
        HostTool(
            Tool<ListModelsInput, [LocalModelOutput]>(
                name: "list_models",
                description: "List installed local language models available in Cedar with their model_id, display name, size in bytes, context window size, and whether each is currently selected in the composer. Read-only; call before select_model to discover installed models.",
                parameters: []
            ) { _ in
                await localModelStore.reload()
                return await MainActor.run {
                    let selectedID = GlobalStore.shared.selectedModel?.id
                    return localModelStore.models.map { model in
                        LocalModelOutput(
                            modelID: model.id,
                            displayName: model.displayName,
                            sizeBytes: model.size,
                            contextWindow: model.contextWindow,
                            isSelected: model.id == selectedID)
                    }
                }
            },
            isReadOnly: true,
            activity: .checkModelCraft,
            icon: "cube.box",
            running: "Listing local models",
            completed: "Listed local models",
            failed: "Listing models failed"
        )
    }

    private static func selectModel(in localModelStore: LocalModelStore) -> HostTool {
        HostTool(
            Tool<SelectModelInput, LocalModelOutput>(
                name: "select_model",
                description: "Switch the active local language model selected in Cedar's composer to an installed model matching `model_id` (exact ID, repo name suffix, or unique substring). Takes effect from the next message. Call list_models to see available models.",
                parameters: [
                    .required("model_id", type: .string, description: "Installed model identifier or name from list_models."),
                ]
            ) { input in
                await localModelStore.reload()
                return try await MainActor.run {
                    let query = input.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let models = localModelStore.models
                    guard !models.isEmpty else {
                        throw ModelToolError.noInstalledModels
                    }
                    let matched: LocalModel
                    if let exact = models.first(where: { $0.id.caseInsensitiveCompare(query) == .orderedSame }) {
                        matched = exact
                    } else if let suffix = models.first(where: { $0.id.lowercased().hasSuffix("/" + query.lowercased()) }) {
                        matched = suffix
                    } else if let partial = models.first(where: { $0.id.localizedCaseInsensitiveContains(query) }) {
                        matched = partial
                    } else {
                        throw ModelToolError.modelNotFound(query, available: models.map(\.id))
                    }
                    GlobalStore.shared.selectedModel = matched
                    return LocalModelOutput(
                        modelID: matched.id,
                        displayName: matched.displayName,
                        sizeBytes: matched.size,
                        contextWindow: matched.contextWindow,
                        isSelected: true)
                }
            },
            isReadOnly: false,
            activity: .changeModelCraft,
            icon: "cube.box",
            running: "Switching model",
            completed: "Switched model",
            failed: "Switching model failed"
        )
    }
}

private nonisolated enum ModelToolError: LocalizedError {
    case noInstalledModels
    case modelNotFound(String, available: [String])

    var errorDescription: String? {
        switch self {
        case .noInstalledModels:
            "No local language models are installed."
        case .modelNotFound(let query, let available):
            "No installed model matches `\(query)`. Installed models: \(available.joined(separator: ", "))."
        }
    }
}

private nonisolated struct ListModelsInput: Codable, Sendable {}

private nonisolated struct SelectModelInput: Codable, Sendable {
    let modelID: String

    enum CodingKeys: String, CodingKey {
        case modelID = "model_id"
    }
}

private nonisolated struct LocalModelOutput: Codable, Sendable {
    let modelID: String
    let displayName: String
    let sizeBytes: Int64
    let contextWindow: Int
    let isSelected: Bool

    enum CodingKeys: String, CodingKey {
        case modelID = "model_id"
        case displayName = "display_name"
        case sizeBytes = "size_bytes"
        case contextWindow = "context_window"
        case isSelected = "is_selected"
    }
}
