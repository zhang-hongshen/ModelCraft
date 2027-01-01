//
//  CedarApp.swift
//  Cedar
//
//  Created by Hongshen on 22/3/24.
//

import CedarKit
import class CedarKit.Thread
import SwiftUI
import SwiftData

@main
struct CedarApp: App {
    private let appUpdates: AppUpdates
    
    @State private var modelTaskTimer: Timer? = nil
    
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    
    private let globalStore: GlobalStore
    private let sttService: STTService
    private let quickEntry: QuickEntry
    @State private var localModelStore: LocalModelStore
    @State private var scheduler: Scheduler

    static let mainWindowID = "main"
    
    init() {
        _ = UserDefaults.cedar
        appUpdates = AppUpdates()
        _ = NetworkMonitor.shared
        do {
            try URL.moveLegacyAppSupportDirectory()
        } catch {
            fatalError("Could not import Cedar data: \(error)")
        }
        try? FileManager.default.removeItem(at: Message.draftDirectory)
        Thread.linkLegacyMessages()
        do {
            try ResourceStore.collectUnreferenced()
        } catch {
            print("Resource cleanup failed: \(error)")
        }
        do {
            try Message.recoverInterruptedGenerationGroups()
            try Ticket.recoverInterrupted()
        } catch {
            fatalError("Could not recover interrupted tasks: \(error)")
        }
        let globalStore = GlobalStore.shared
        let localModelStore = LocalModelStore()
        PromptBuilder.configureAdditionalSystemPrompt(GenerativeUI.systemPrompt)
        ToolDefinition.register(
            NavigationTools.allTools,
            SettingsTools.allTools,
            ModelTools.allTools(localModelStore: localModelStore),
            ScheduleTools.allTools,
            GenerationGroupTools.allTools,
            CreationTools.allTools
        )
        Connector.registerAll()
        let sttService = STTService()
        self.globalStore = globalStore
        self.sttService = sttService
        self.quickEntry = QuickEntry(globalStore: globalStore, sttService: sttService)
        _localModelStore = State(initialValue: localModelStore)
        _scheduler = State(initialValue: Scheduler(
            localModelStore: localModelStore, globalStore: globalStore))
    }
    
    var body: some Scene {
        Group {
            WindowGroup(id: Self.mainWindowID) {
                ContentView()
                    .background(.ultraThinMaterial)
                    .applyUserSettings()
                    // Files dropped on the Dock icon or opened from Finder start a new thread
                    // in an open window rather than a new one.
                    .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                    .onOpenURL { url in
                        guard url.isFileURL else { return }
                        globalStore.startNewThread(attaching: [url])
                    }
                    .task {
                        await localModelStore.reload()
                        let localModelStore = self.localModelStore
                        let globalStore = self.globalStore
                        modelTaskTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { timer in
                            guard timer.isValid else { return }
                            Task { @MainActor in
                                try? Self.handleModelTask(
                                    localModelStore: localModelStore,
                                    globalStore: globalStore)
                                ModelEvolution.shared.check(
                                    models: localModelStore.models,
                                    modelTasksRunning: !globalStore.runningTasks.isEmpty)
                            }
                        }
                        SkillManager.shared.loadSkills()
                        scheduler.start()
                        quickEntry.start {
                            openWindow(id: Self.mainWindowID)
                        }
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        guard newPhase == .active else { return }
                        Task { await localModelStore.reload() }
                    }
            }.commands {
                AppMenuCommands(globalStore: globalStore)
            }
            Settings {
                SettingsView().background(.ultraThinMaterial)
                    .applyUserSettings()
                    .frame(minWidth: 560, idealWidth: 640, maxWidth: 760, minHeight: 200)
            }
        }
        .modelContainer(.shared)
        .environment(globalStore)
        .environment(CreationStore.shared)
        .environment(localModelStore)
        .environment(scheduler)
        .environment(UserSettings.shared)
        .environment(sttService)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(after: .appInfo) {
                AppUpdateMenu(updates: appUpdates)
            }
            SidebarCommands()
            ToolbarCommands()
            InspectorCommands()
        }
    }
    
}

/// The sidebar's actions in the menu bar: File ▸ New Thread, and New Project…, View ▸ sections, and the Thread menu.
private struct AppMenuCommands: Commands {

    let globalStore: GlobalStore

    @FocusedValue(\.sidebarCommands) private var sidebarCommands

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Chat") {
                globalStore.startNewThread()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Project…") {
                sidebarCommands?.newProject()
            }
            .disabled(sidebarCommands == nil)
        }
        CommandGroup(before: .sidebar) {
            tabButton("Model Store", tab: .modelStore, key: "1")
            tabButton("Downloaded", tab: .downloadedModels, key: "2")
            tabButton("Connectors", tab: .connectors, key: "3")
            tabButton("Scheduled", tab: .schedules, key: "4")
            Divider()
        }
        CommandMenu("Chat") {
            Button("Rename Chat…") {
                sidebarCommands?.renameThread?()
            }
            .disabled(sidebarCommands?.renameThread == nil)
            Button("Delete Chat") {
                sidebarCommands?.deleteThread?()
            }
            .disabled(sidebarCommands?.deleteThread == nil)
        }
    }

    private func tabButton(_ title: LocalizedStringKey, tab: AppNavigationTab, key: KeyEquivalent) -> some View {
        Button(title) {
            globalStore.currentTab = tab
        }
        .keyboardShortcut(key, modifiers: .command)
    }
}

extension CedarApp {

    private static func handleModelTask(
        localModelStore: LocalModelStore,
        globalStore: GlobalStore
    ) throws {
        let tasks = try ModelContainer.shared.mainContext.fetch(ModelTask.fetchByStatus(.new))
        for task in tasks {
            switch task.type {
            case .download:
                handleDownloadTask(task, localModelStore: localModelStore, globalStore: globalStore)
            case .delete:
                handleDeleteTask(task, localModelStore: localModelStore, globalStore: globalStore)
            }
        }
    }
    
    static func handleDownloadTask(
        _ task: ModelTask,
        localModelStore: LocalModelStore,
        globalStore: GlobalStore
    ) {
        print("Downloading \(task.modelID)")
        
        task.status = .running
        let downloadTask = Task {
            defer {
                globalStore.runningTasks.removeValue(forKey: task.modelID)
            }
            do {
                await ModelEvolution.shared.yieldToForeground()
                try Task.checkCancellation()
                for try await progress in ModelService.downloadModel(modelID: task.modelID) {
                    task.completedUnitCount = progress.completedUnitCount
                    task.totalUnitCount = progress.totalUnitCount
                    task.fractionCompleted = progress.fractionCompleted
                }
                try Task.checkCancellation()
                await localModelStore.reload()
                task.status = .completed
                
                ModelContainer.shared.mainContext.delete(task)
                print("\(task.modelID) downloaded")
                
            } catch is CancellationError {
                task.status = .stopped
            } catch {
                task.status = .failed
            }
        }
        globalStore.runningTasks[task.modelID] = downloadTask
    }
    
    static func handleDeleteTask(
        _ task: ModelTask,
        localModelStore: LocalModelStore,
        globalStore: GlobalStore
    ) {
        print("Deleting \(task.modelID)")
        task.status = .running
        let deleteTask = Task {
            defer {
                globalStore.runningTasks.removeValue(forKey: task.modelID)
            }
            do {
                await ModelEvolution.shared.yieldToForeground()
                try Task.checkCancellation()
                try ModelService.deleteModel(modelID: task.modelID)
                task.status = .completed
                ModelContainer.shared.mainContext.delete(task)
                await localModelStore.reload()
                if globalStore.selectedModel?.id == task.modelID {
                    globalStore.selectedModel = nil
                }
            } catch is CancellationError {
                task.status = .stopped
            } catch {
                task.status = .failed
            }
        }
        globalStore.runningTasks[task.modelID] = deleteTask
        
    }
    
}
