//
//  GlobalStore.swift
//  Cedar
//
//  Created by Hongshen on 26/2/25.
//

import Combine
import SwiftData
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI

/// Priority-ordered sidebar state of a thread.
enum ThreadListStatus: Int, Comparable, Equatable {
    case completedUnread = 0
    case waitingForInput = 1
    case working = 2
    case inactive = 3

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var accessibilityLabel: LocalizedStringResource? {
        switch self {
        case .completedUnread:
            "Completed"
        case .waitingForInput:
            "Waiting for input"
        case .working:
            "Working"
        case .inactive:
            nil
        }
    }
}

struct ThreadListItem: Identifiable {
    let thread: Thread
    let status: ThreadListStatus

    var id: UUID { thread.id }
}

enum RightSidebarContent: Equatable {
    case creation(UUID)
    case file(URL)
}

@MainActor
@Observable
class GlobalStore {
    /// The app's one store, shared with tools that run outside the view hierarchy.
    static let shared = GlobalStore()

    var selectedModel: LocalModel? = nil
    var currentTab: AppNavigationTab? = nil {
        didSet {
            if case .thread(let thread) = currentTab {
                unreadCompletedThreadIDs.remove(thread.id)
            }
        }
    }
    var newThreadProject: Project? = nil
    var runningTasks: [String: Task<Void, Never>] = [:]
    /// The file shown in the window's trailing sidebar.
    var previewURL: URL? = nil
    var isInspectorPresented = false
    /// Content displayed in the right sidebar (editable creation project or file preview).
    var rightSidebarContent: RightSidebarContent? = nil
    /// Most recently opened creation project so the user can toggle back from a file preview.
    var lastCreationID: UUID? = nil

    var isRightSidebarPresented: Bool {
        get { isInspectorPresented && rightSidebarContent != nil }
        set { isInspectorPresented = newValue }
    }

    var activeCreationID: UUID? {
        guard isInspectorPresented, case .creation(let id) = rightSidebarContent else { return nil }
        return id
    }

    func openCreation(_ projectID: UUID) {
        lastCreationID = projectID
        rightSidebarContent = .creation(projectID)
        isInspectorPresented = true
    }

    func openFilePreview(_ url: URL) {
        previewURL = url
        rightSidebarContent = .file(url)
        isInspectorPresented = true
    }

    func closeRightSidebar() {
        isInspectorPresented = false
    }

    func closeRightSidebarIfShowing(creationID: UUID) {
        if lastCreationID == creationID {
            lastCreationID = nil
        }
        if case .creation(let current) = rightSidebarContent, current == creationID {
            rightSidebarContent = previewURL.map { .file($0) }
            if rightSidebarContent == nil {
                isInspectorPresented = false
            }
        }
    }
    /// Files for the new thread's composer to attach, handed over from outside it: dropped on
    /// the Dock icon or a sidebar row, or opened from Finder.
    var newThreadFiles: [URL] = []
    /// A message for the new thread to send as soon as it shows, from Quick Entry.
    var newThreadPrompt: ThreadRequest? = nil

    private var threadServices: [UUID: ThreadService] = [:]
    private(set) var unreadCompletedThreadIDs: Set<UUID> = []
    private var lastActivityDates: [UUID: Date] = [:]

    struct ThreadRequest: Equatable {
        let content: String
        let files: [URL]
    }

    private var contextWillSave: AnyCancellable?

    init() {
        let context = ModelContainer.shared.mainContext
        contextWillSave = NotificationCenter.default.publisher(for: ModelContext.willSave, object: context)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let deletedThreads = ModelContainer.shared.mainContext.deletedModelsArray
                        .compactMap { $0 as? Thread }
                    for deleted in deletedThreads {
                        self.cleanupDeletedThread(deleted)
                    }
                }
            }
    }

    func startNewThread(in project: Project? = nil) {
        newThreadProject = project
        currentTab = nil
    }

    func startNewThread(in project: Project? = nil, attaching files: [URL]) {
        startNewThread(in: project)
        newThreadFiles.append(contentsOf: files)
    }

    func isViewing(_ thread: Thread) -> Bool {
        if case .thread(let selected) = currentTab {
            return selected.id == thread.id
        }
        return false
    }

    func existingThreadService(for threadID: UUID) -> ThreadService? {
        threadServices[threadID]
    }

    func existingThreadService(for thread: Thread) -> ThreadService? {
        threadServices[thread.id]
    }

    func threadService(for thread: Thread) -> ThreadService {
        if let service = threadServices[thread.id] {
            return service
        }
        let service = ThreadService()
        registerThreadService(service, for: thread)
        return service
    }

    func registerThreadService(_ service: ThreadService, for thread: Thread) {
        let threadID = thread.id
        service.interactionCoordinator.onPendingInteraction = { [weak self] _ in
            self?.recordActivity(for: threadID)
        }
        threadServices[threadID] = service
    }

    func unregisterThreadService(_ service: ThreadService, for threadID: UUID) {
        guard threadServices[threadID] === service else { return }
        service.interactionCoordinator.onPendingInteraction = nil
        threadServices.removeValue(forKey: threadID)
    }

    func releaseIdleThreadService(for threadID: UUID) {
        guard let service = threadServices[threadID],
              !service.isRunning,
              !service.isCompacting else { return }
        service.additionalWorkingDirectories = []
        service.interactionCoordinator.onPendingInteraction = nil
        threadServices.removeValue(forKey: threadID)
    }

    func recordActivity(for threadID: UUID, at date: Date = .now) {
        if let existing = lastActivityDates[threadID], existing >= date {
            return
        }
        lastActivityDates[threadID] = date
    }

    func markCompletedIfUnviewed(_ thread: Thread) {
        guard !isViewing(thread) else { return }
        unreadCompletedThreadIDs.insert(thread.id)
    }

    func sendMessage(
        model: LocalModel,
        thread: Thread,
        message: Message
    ) async throws {
        let service = threadService(for: thread)
        let wasRunning = service.isRunning
        unreadCompletedThreadIDs.remove(thread.id)
        recordActivity(for: thread.id)
        defer {
            if !isViewing(thread) {
                releaseIdleThreadService(for: thread.id)
            }
        }
        try await service.sendMessage(model: model, thread: thread, message: message)
        guard !wasRunning, !service.isRunning else { return }
        recordActivity(for: thread.id)
        markCompletedIfUnviewed(thread)
    }

    func resendMessage(
        model: LocalModel,
        thread: Thread,
        message: Message
    ) async throws {
        let service = threadService(for: thread)
        unreadCompletedThreadIDs.remove(thread.id)
        recordActivity(for: thread.id)
        defer {
            if !isViewing(thread) {
                releaseIdleThreadService(for: thread.id)
            }
        }
        try await service.resendMessage(model: model, thread: thread, message: message)
        guard !service.isRunning else { return }
        recordActivity(for: thread.id)
        markCompletedIfUnviewed(thread)
    }

    func compactContext(model: LocalModel, thread: Thread) async throws {
        let service = threadService(for: thread)
        recordActivity(for: thread.id)
        defer {
            if !isViewing(thread) {
                releaseIdleThreadService(for: thread.id)
            }
        }
        try await service.compactContext(model: model, thread: thread)
        recordActivity(for: thread.id)
    }

    func threadStatus(for thread: Thread) -> ThreadListStatus {
        if let service = threadServices[thread.id] {
            if service.interactionCoordinator.pendingInteraction != nil {
                return .waitingForInput
            }
            if service.isRunning || service.isCompacting {
                return .working
            }
        }
        if thread.activeTicket?.isExecuting == true || thread.isGenerating {
            return .working
        }
        if unreadCompletedThreadIDs.contains(thread.id) {
            return .completedUnread
        }
        return .inactive
    }

    func lastActivityDate(for thread: Thread) -> Date {
        var latest = thread.createdAt
        if let recorded = lastActivityDates[thread.id], recorded > latest {
            latest = recorded
        }
        for message in thread.messages where message.createdAt > latest {
            latest = message.createdAt
        }
        if let activeTicket = thread.activeTicket {
            if activeTicket.updatedAt > latest {
                latest = activeTicket.updatedAt
            }
            if let startedAt = activeTicket.startedAt, startedAt > latest {
                latest = startedAt
            }
            if let endedAt = activeTicket.endedAt, endedAt > latest {
                latest = endedAt
            }
        }
        for ticket in thread.tickets {
            if ticket.updatedAt > latest {
                latest = ticket.updatedAt
            }
            if let endedAt = ticket.endedAt, endedAt > latest {
                latest = endedAt
            }
        }
        return latest
    }

    func sortedThreads(_ threads: [Thread]) -> [ThreadListItem] {
        threads
            .map { thread in
                (
                    thread: thread,
                    status: threadStatus(for: thread),
                    lastActivityAt: lastActivityDate(for: thread)
                )
            }
            .sorted { lhs, rhs in
                if lhs.status != rhs.status {
                    return lhs.status < rhs.status
                }
                if lhs.lastActivityAt != rhs.lastActivityAt {
                    return lhs.lastActivityAt > rhs.lastActivityAt
                }
                if lhs.thread.createdAt != rhs.thread.createdAt {
                    return lhs.thread.createdAt > rhs.thread.createdAt
                }
                return lhs.thread.id.uuidString < rhs.thread.id.uuidString
            }
            .map { ThreadListItem(thread: $0.thread, status: $0.status) }
    }

    private func cleanupDeletedThread(_ thread: Thread) {
        if case .thread(let selected) = currentTab, selected === thread {
            startNewThread()
        }
        CreationStore.shared.deleteProjects(forThreadID: thread.id)
        unreadCompletedThreadIDs.remove(thread.id)
        lastActivityDates.removeValue(forKey: thread.id)
        if let service = threadServices.removeValue(forKey: thread.id) {
            service.interactionCoordinator.onPendingInteraction = nil
            service.interactionCoordinator.cancel()
        }
    }
}
