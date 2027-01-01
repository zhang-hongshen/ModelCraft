//
//  ToolCallView.swift
//  Cedar
//
//  Created by Hongshen on 9/3/26.
//

import ModelCraftKit
import SwiftUI
import MLXLMCommon

struct ToolCallView: View {

    let toolCall: ToolCall
    let result: CallToolResult?
    let status: ToolCallStatus
    let imageProgress: StableDiffusionProgress?
    let videoProgress: LTXVideoProgress?
    let message: ModelCraftKit.Message?

    init(
        toolCall: ToolCall,
        result: CallToolResult?,
        status: ToolCallStatus,
        imageProgress: StableDiffusionProgress? = nil,
        videoProgress: LTXVideoProgress? = nil,
        message: ModelCraftKit.Message? = nil
    ) {
        self.toolCall = toolCall
        self.result = result
        self.status = status
        self.imageProgress = imageProgress
        self.videoProgress = videoProgress
        self.message = message
    }

    var body: some View {

        VStack(alignment: .leading, spacing: 12) {
            RendererView()
        }
    }

    @ViewBuilder
    func RendererView() -> some View {

        switch toolCall.function.name {

        case ToolNames.executeCommand:
            ExecuteCommandToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status
            )

        case ToolNames.searchMap:
            MapToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status
            )

        case ToolNames.webFetch:
            WebToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status
            )

        case ToolNames.readFile,
             ToolNames.applyPatch:

            FileToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status
            )
            
        case ToolNames.textToImage:
            ImageGenerationToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status,
                progress: imageProgress,
                message: message
            )
            
        case ToolNames.textToVideo:
            VideoGenerationToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status,
                progress: videoProgress,
                message: message
            )

        case let name where CreationTools.toolNames.contains(name):
            CreationToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status,
                message: message
            )

        default:
            DefaultToolRenderer(
                toolCall: toolCall,
                result: result,
                status: status
            )
        }
    }
}

private struct CreationToolRenderer: View {
    let toolCall: ToolCall
    let result: CallToolResult?
    let status: ToolCallStatus
    let message: ModelCraftKit.Message?

    @Environment(CreationStore.self) private var creationStore

    private var linkedProjectID: UUID? {
        if let msgID = message?.id,
           let summary = creationStore.summary(forSourceMessageID: msgID) {
            return summary.id
        }
        guard let result else { return nil }
        for block in result.content {
            if case .text(let text) = block,
               let data = text.text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rawID = obj["project_id"] as? String,
               let uuid = UUID(uuidString: rawID) {
                return uuid
            }
        }
        return nil
    }

    var body: some View {
        let name = toolCall.function.name
        if status == .completed,
           (name == "create_creation" || name == "edit_creation"),
           let projectID = linkedProjectID,
           creationStore.summaries.contains(where: { $0.id == projectID }) {
            CreationProjectCardView(projectID: projectID)
        } else {
            DefaultToolRenderer(toolCall: toolCall, result: result, status: status)
        }
    }
}
