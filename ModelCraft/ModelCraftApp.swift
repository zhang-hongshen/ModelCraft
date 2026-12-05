//
//  ModelCraftApp.swift
//  ModelCraft
//
//  Created by Hongshen on 22/3/24.
//

import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI
import SwiftData
import AVFoundation

import MLX

@main
struct ModelCraftApp: App {
    private let appUpdates = AppUpdates()
    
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
        _ = NetworkMonitor.shared
        URL.moveLegacyAppSupportDirectory()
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
        ModelCraftNavigation.open = { destination in
            switch destination {
            case .newThread(let project): globalStore.startNewThread(in: project)
            case .thread(let thread): globalStore.currentTab = .thread(thread)
            case .modelStore: globalStore.currentTab = .modelStore
            case .downloadedModels: globalStore.currentTab = .downloadedModels
            case .connectors: globalStore.currentTab = .connectors
            case .schedules: globalStore.currentTab = .schedules
            }
        }
        ModelCraftNavigation.willDeleteThread = { thread in
            if globalStore.currentTab == .thread(thread) {
                globalStore.startNewThread()
            }
        }
        let localModelStore = LocalModelStore()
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
                        modelTaskTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { timer in
                            guard timer.isValid else { return }
                            Task { @MainActor in
                                try? self.handleModelTask()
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
                CommandGroup(after: .help) {
                    Button("Acknowledgments") {
                        openWindow(id: "acknowledgments")
                    }
                }
                AppMenuCommands(globalStore: globalStore)
            }
            Settings {
                SettingsView().background(.ultraThinMaterial)
                    .applyUserSettings()
                    .frame(minWidth: 560, idealWidth: 640, maxWidth: 760, minHeight: 200)
            }
        }
        .modelContainer(.shared)
        .environment(SpeechManager())
        .environment(globalStore)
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

extension ModelCraftApp {

    private func handleModelTask() throws {
        let tasks = try ModelContainer.shared.mainContext.fetch(ModelTask.fetchByStatus(.new))
        for task in tasks {
            switch task.type {
            case .download: handleDownloadTask(task)
            case .delete: handleDeleteTask(task)
            }
        }
    }
    
    func handleDownloadTask(_ task: ModelTask) {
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
    
    func handleDeleteTask(_ task: ModelTask) {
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
