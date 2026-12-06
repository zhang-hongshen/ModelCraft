import MLXLMCommon
import ModelCraftKit

enum NavigationTools {
    static func register() {
        ToolDefinition.register(openThread, isReadOnly: false, activity: .changeModelCraft,
                                icon: "bubble.left.and.bubble.right", running: "Opening a chat",
                                completed: "Opened a chat", failed: "Chat operation failed")
        ToolDefinition.register(openPage, isReadOnly: true, activity: .changeModelCraft,
                                icon: "sidebar.left", running: "Opening a page",
                                completed: "Opened a page", failed: "Opening the page failed")
    }

    private static let openThread = Tool<ThreadIDInput, ThreadOutput>(
        name: "open_thread",
        description: "Open an existing ModelCraft chat using thread_id from list_thread. Returns the opened chat metadata. Call last in the turn: navigating away hides questions and approval prompts from the current chat until the user returns. Does not send a message or start inference.",
        parameters: [.required("thread_id", type: .string, description: "Chat identifier from list_thread or create_thread.")]
    ) { input in
        try await MainActor.run {
            let thread = try ModelCraftTool.thread(id: input.thread_id)
            GlobalStore.shared.currentTab = .thread(thread)
            return ThreadOutput(thread)
        }
    }

    private static let openPage = Tool<OpenPageInput, OpenPageOutput>(
        name: "open_page",
        description: "Show a page in ModelCraft's main window: an empty new thread, optionally in a project, or the Model Store, Downloaded Models, Connectors, or Scheduled Tasks page. The current conversation stays in the sidebar, where the user can return to it. Call it last in a turn: once the window shows another page, questions and approvals from this conversation are not seen until the user returns. Returns the page now shown.",
        parameters: [
            .required("page", type: .string, description: "`new_thread` opens an empty thread ready for a message; the others open the page of that name.", extraProperties: ["enum": OpenPageInput.Page.allCases.map(\.rawValue)]),
            .optional("project_id", type: .string, description: "`new_thread` only: the project_id from list_projects or create_project of the project to start the thread in. Omit for a thread outside any project."),
        ]
    ) { input in
        try await MainActor.run {
            switch input.page {
            case .newThread:
                GlobalStore.shared.startNewThread(in: try input.projectID.map(ModelCraftTool.project(id:)))
            case .modelStore:
                GlobalStore.shared.currentTab = .modelStore
            case .downloadedModels:
                GlobalStore.shared.currentTab = .downloadedModels
            case .connectors:
                GlobalStore.shared.currentTab = .connectors
            case .scheduledTasks:
                GlobalStore.shared.currentTab = .schedules
            }
            return OpenPageOutput(page: input.page.rawValue)
        }
    }
}

private struct ThreadIDInput: Codable {
    let thread_id: String
}

private struct OpenPageInput: Codable {
    enum Page: String, Codable, CaseIterable {
        case newThread = "new_thread"
        case modelStore = "model_store"
        case downloadedModels = "downloaded_models"
        case connectors
        case scheduledTasks = "scheduled_tasks"
    }

    let page: Page
    let projectID: String?

    enum CodingKeys: String, CodingKey {
        case page
        case projectID = "project_id"
    }
}

private struct OpenPageOutput: Codable {
    let page: String
}
