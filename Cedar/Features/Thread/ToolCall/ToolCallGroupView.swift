//
//  ToolCallGroupView.swift
//  Cedar
//
//  Created by Hongshen on 28/8/26.
//

//
//  ToolCallGroupView.swift
//  Cedar
//

import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI

struct ToolCallGroupView: View {
    let messages: [Message]

    @State private var isExpanded = false

    private var summary: ToolCallGroupSummary {
        ToolCallGroupSummary(messages: messages)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(messages) { message in
                    if let toolCall = message.toolCall {
                        ToolCallView(
                            toolCall: toolCall,
                            result: message.toolCallResult,
                            status: message.toolCallStatus,
                            imageProgress: message.imageGenerationProgress,
                            videoProgress: message.videoGenerationProgress,
                            message: message
                        )
                    }
                }
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(summary.title)
                .foregroundStyle(.secondary)
                .fontWeight(.medium)
                .multilineTextAlignment(.leading)
        }
    }
}

#if DEBUG
#Preview {
    let messages = Array(Thread.preview.conversation.dropFirst(2).prefix(2))

    ScrollView {
        ToolCallGroupView(messages: messages)
            .padding()
            .frame(maxWidth: 560)
    }
}
#endif
