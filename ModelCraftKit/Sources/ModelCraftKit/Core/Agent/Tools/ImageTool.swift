//
//  ImageTool.swift
//  ModelCraft
//
//  Created by Hongshen on 7/4/26.
//

import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

import MLXLMCommon

enum ImageTool {
    
    static let modelID = "sdxl-turbo"
    static var isAvailable: Bool {
        UserDefaults.modelCraft.string(forKey: UserDefaults.imageGenerationModelID) != ""
    }

    static var allTools: [any ToolProtocol] {
        guard isAvailable else {
            return []
        }
        return [textToImage]
    }
    
    static let textToImage = Tool<TextToImageInput, TextToImageOutput>(
        name: "text_to_image",
        description: "Generate one PNG image from a text description with the local image model. For multiple versions or prompts, use generate_media_group when available. Saves the image in shared resource storage and returns its file URL and MIME type. The app shows the generated file to the user, so do not repeat its path.",
        parameters: [
            .required("prompt", type: .string, description: "Describe the desired image, including subject, composition, style, lighting, and colors that matter.")
        ]
    ) { input in
        try await MediaGenerationQueue.run(model: modelID) {
            try await generate(prompt: input.prompt)
        }
    }

    static func generate(prompt: String, seed: UInt64? = nil) async throws -> TextToImageOutput {
        try Task.checkCancellation()
        let image = try await StableDiffusionEvaluator.shared.generate(prompt: prompt, seed: seed) { progress in
            await ToolExecutionProgressReporter.imageGeneration?(progress)
        }
        try Task.checkCancellation()
        await ToolExecutionProgressReporter.imageGeneration?(.saving)
        try Task.checkCancellation()
        let type = UTType.png
        let url = ProjectToolContext.threadDirectory.appendingPathComponent(UUID().uuidString, conformingTo: type)
        defer { try? FileManager.default.removeItem(at: url) }
        image.save(to: url)
        try Task.checkCancellation()
        return TextToImageOutput(
            imageURL: try ResourceStore.importFile(url),
            mimeType: type.preferredMIMEType!
        )
    }
}

struct TextToImageInput: Codable {
    let prompt: String
}

struct TextToImageOutput: Codable {
    let imageURL: URL
    let mimeType: String
}
