import Foundation
import SwiftData
import MLXLMCommon

/// One policy for memory assembly and compaction; values stay on their scoped owners.
@MainActor
public enum AgentMemory {
    public static func system(thread: Thread, ticket: Ticket? = nil) throws -> Message {
        let context = ModelContext(thread.modelContext?.container ?? ModelContainer.shared)
        let userNotes = try context.fetch(MemoryNote.fetch(projectID: nil))
        let projectNotes = try thread.project.map { try context.fetch(MemoryNote.fetch(projectID: $0.id)) } ?? []
        return PromptBuilder.system(
            userNotes: userNotes, projectNotes: projectNotes,
            project: thread.project,
            summary: ticket == nil ? thread.summary : nil,
            ticket: ticket)
    }

    public static func context(thread: Thread, ticket: Ticket? = nil) -> [Message] {
        if let ticket {
            let history = ticket.history
            guard let boundary = ticket.checkpointThroughID,
                  let index = history.firstIndex(where: { $0.id == boundary }) else { return history }
            return Array(history.dropFirst(index + 1))
        }
        let history = thread.conversation
        let index = thread.summaryBoundaryID.flatMap { id in history.firstIndex { $0.id == id } } ?? 0
        return Array(history.dropFirst(index))
    }

    public static func prompt(thread: Thread, ticket: Ticket? = nil) throws -> [MLXLMCommon.Chat.Message] {
        LMService.shared.protocolMessages([try system(thread: thread, ticket: ticket)] + context(thread: thread, ticket: ticket))
    }

    /// The first task in a thread starts with its existing conversation, including imports.
    public static func seed(_ ticket: Ticket, from thread: Thread) {
        let history = thread.conversation
        ticket.messages = history
        ticket.eventIDs = history.map(\.id)
        if let boundary = thread.summaryBoundaryID,
           let index = history.firstIndex(where: { $0.id == boundary }), index > 0 {
            ticket.checkpoint = thread.summary
            ticket.checkpointThroughID = history[index - 1].id
        }
    }

    public static func discardCheckpoint(_ ticket: Ticket) {
        ticket.checkpoint = nil
        ticket.checkpointThroughID = nil
    }

    /// Compress only a completed prefix, retaining an intact protocol tail and originals.
    @discardableResult
    public static func compact(model: LocalModel, thread: Thread, ticket: Ticket? = nil) async throws -> Bool {
        let messages = context(thread: thread, ticket: ticket)
        let latestUser = messages.lastIndex { $0.role == .user }
        let endIndex: Int
        if ticket != nil {
            endIndex = latestUser.flatMap { $0 > 0 ? $0 : nil } ?? (messages.count - 1)
        } else {
            // Thread summaries use a first-uncovered-message boundary.
            endIndex = latestUser ?? 0
        }
        guard endIndex > 0 else { return false }
        let prefix = Array(messages.prefix(endIndex))
        guard !prefix.contains(where: { $0.status == .generating || $0.status == .new }) else { return false }
        let previous = ticket == nil ? thread.summary : ticket?.checkpoint
        var parts = previous.map { ["<previous_summary>\($0)</previous_summary>"] } ?? []
        parts.append(PromptBuilder.compressionText(prefix))
        let summary = try await LMService.shared.generateAuxiliary(
            model: model,
            messages: PromptBuilder.summarize(conversation: parts.joined(separator: "\n")))
        try Task.checkCancellation()
        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MemoryError.emptyCheckpoint
        }
        if let ticket {
            ticket.checkpoint = summary
            ticket.checkpointThroughID = prefix.last?.id
        } else {
            thread.summary = summary
            thread.summaryBoundaryID = messages[endIndex].id
        }
        try ModelContainer.shared.mainContext.save()
        return true
    }
}

private enum MemoryError: LocalizedError {
    case emptyCheckpoint
    var errorDescription: String? { String(localized: "The model returned an empty context checkpoint.") }
}
