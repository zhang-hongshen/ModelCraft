import Foundation
import MLXLMCommon
@preconcurrency import ModelCraftKit

nonisolated enum NavigationTools {
    static let allTools: [HostTool] = [
        openThread,
        openPage,
        previewFile,
    ]

    private static let openThread = HostTool(
        Tool<ThreadIDInput, ThreadOutput>(
            name: "open_thread",
            description: "Open an existing Cedar chat using thread_id from list_thread. Returns the opened chat metadata. Call last in the turn: navigating away hides questions and approval prompts from the current chat until the user returns. Does not send a message or start inference.",
            parameters: [.required("thread_id", type: .string, description: "Chat identifier from list_thread or create_thread.")]
        ) { input in
            try await MainActor.run {
                let thread = try ModelCraftTool.thread(id: input.thread_id)
                GlobalStore.shared.currentTab = .thread(thread)
                return ThreadOutput(thread)
            }
        },
        isReadOnly: false,
        activity: .changeModelCraft,
        icon: "bubble.left.and.bubble.right",
        running: "Opening a chat",
        completed: "Opened a chat",
        failed: "Chat operation failed"
    )

    private static let openPage = HostTool(
        Tool<OpenPageInput, OpenPageOutput>(
            name: "open_page",
            description: "Show a page in Cedar's main window: an empty new thread, optionally in a project, or the Model Store, Downloaded Models, Connectors, or Scheduled Tasks page. The current conversation stays in the sidebar, where the user can return to it. Call it last in a turn: once the window shows another page, questions and approvals from this conversation are not seen until the user returns. Returns the page now shown.",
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
        },
        isReadOnly: true,
        activity: .changeModelCraft,
        icon: "sidebar.left",
        running: "Opening a page",
        completed: "Opened a page",
        failed: "Opening the page failed"
    )

    private static let previewFile = HostTool(
        Tool<PreviewFileInput, PreviewFileOutput>(
            name: "preview_file",
            description: "Open a local file in Cedar's right-hand preview inspector, or close the inspector when `path` is omitted. Read-only; use it to show an image, PDF, audio, video, or source file directly beside the conversation.",
            parameters: [
                .optional("path", type: .string, description: "Absolute local path of the file to preview. Omit to close the preview inspector."),
            ]
        ) { input in
            try await MainActor.run {
                guard let rawPath = input.path?.trimmingCharacters(in: .whitespacesAndNewlines), !rawPath.isEmpty else {
                    GlobalStore.shared.previewURL = nil
                    if case .file = GlobalStore.shared.rightSidebarContent {
                        GlobalStore.shared.rightSidebarContent = nil
                    }
                    GlobalStore.shared.closeRightSidebar()
                    return PreviewFileOutput(isPresented: false, path: nil)
                }
                let expanded = (rawPath as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: expanded).standardizedFileURL
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      !isDirectory.boolValue else {
                    throw NavigationToolError.fileNotFound(url.path)
                }
                GlobalStore.shared.openFilePreview(url)
                return PreviewFileOutput(isPresented: true, path: url.path)
            }
        },
        isReadOnly: true,
        activity: .changeModelCraft,
        icon: "doc.text.magnifyingglass",
        running: "Opening file preview",
        completed: "Opened file preview",
        failed: "File preview failed"
    )
}

private nonisolated enum NavigationToolError: LocalizedError {
    case fileNotFound(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            "File not found or is a directory: \(path)"
        }
    }
}

private nonisolated struct ThreadIDInput: Codable, Sendable {
    let thread_id: String
}

private nonisolated struct OpenPageInput: Codable, Sendable {
    enum Page: String, Codable, CaseIterable, Sendable {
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

private nonisolated struct OpenPageOutput: Codable, Sendable {
    let page: String
}

private nonisolated struct PreviewFileInput: Codable, Sendable {
    let path: String?
}

private nonisolated struct PreviewFileOutput: Codable, Sendable {
    let isPresented: Bool
    let path: String?

    enum CodingKeys: String, CodingKey {
        case path
        case isPresented = "is_presented"
    }
}
