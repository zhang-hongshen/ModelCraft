//
//  ContextUsage.swift
//  ModelCraft
//
//  Created by Hongshen on 25/10/26.
//

import Foundation

/// The fixed parts of a thread's prompt, counted from each part's text alone. The rest of the
/// prompt is the conversation's messages.
public struct ContextUsage: Equatable {
    public var systemPrompt = 0
    public var tools = 0
}

extension ContextUsage {

    /// Measures the system prompt and tool schemas the thread's next request would send.
    @MainActor
    public static func measure(thread: Thread, model: LocalModel) async throws -> ContextUsage {
        let toolSchemas = ToolDefinition.allToolSchema(for: thread).compactMap { tool -> String? in
            guard JSONSerialization.isValidJSONObject(tool),
                  let data = try? JSONSerialization.data(withJSONObject: tool, options: [.sortedKeys])
            else {
                return nil
            }
            return String(decoding: data, as: UTF8.self)
        }
        let counts = try await LMService.shared.tokenCounts(
            model: model,
            texts: [
                AgentMemory.system(thread: thread, ticket: thread.activeTicket).content,
                toolSchemas.joined(separator: "\n")
            ])
        return ContextUsage(systemPrompt: counts[0], tools: counts[1])
    }
}
