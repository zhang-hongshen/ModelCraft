import Foundation
import SwiftData

public struct GenerationGroup: Codable, Sendable {
    public var name: String
    public var items: [GenerationItem]
    public var selectedItemID: UUID?

    public static let maximumBatchSize = 32
}

public enum GenerationKind: String, CaseIterable, Codable, Sendable {
    case image, video

    public var isAvailable: Bool {
        switch self {
        case .image: ImageTool.isAvailable
        case .video: !VideoTool.selectedModelID.isEmpty
        }
    }

    public var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "video"
        }
    }

    public static var videoUsesFixedCanvas: Bool { VideoTool.selectedModelID == VideoTool.h3ModelID }
    public static var videoDurationRange: ClosedRange<Int> {
        videoUsesFixedCanvas ? 5...15 : LTXVideoEvaluateParameters.minimumDuration...LTXVideoEvaluateParameters.maximumDuration
    }
}

public struct GenerationRequest: Codable, Sendable {
    public var kind: GenerationKind
    public var prompt: String
    public var versions: Int?
    public var ratio: String?
    public var resolution: Int?
    public var duration: Int?

    public init(kind: GenerationKind, prompt: String, versions: Int = 1,
                ratio: String? = nil, resolution: Int? = nil, duration: Int? = nil) {
        self.kind = kind
        self.prompt = prompt
        self.versions = versions
        self.ratio = ratio
        self.resolution = resolution
        self.duration = duration
    }
}

public struct GenerationItem: Identifiable, Codable, Sendable {
    public enum Status: String, Codable, Sendable {
        case queued, generating, failed, cancelled, completed

        public var isPending: Bool { self == .queued || self == .generating }

        public var title: LocalizedStringResource {
            switch self {
            case .queued: "Queued"
            case .generating: "Generating"
            case .failed: "Failed"
            case .cancelled: "Cancelled"
            case .completed: "Completed"
            }
        }

        public var symbol: String {
            switch self {
            case .queued: "clock"
            case .generating: "sparkles"
            case .failed: "exclamationmark.circle"
            case .cancelled: "stop.circle"
            case .completed: "checkmark.circle"
            }
        }
    }

    public private(set) var id = UUID()
    public let request: GenerationRequest
    public let modelID: String
    public let seed: UInt64
    var variantOf: UUID?
    public internal(set) var status = Status.queued
    public internal(set) var progress: String?
    public internal(set) var error: String?
    public internal(set) var url: URL?
    public internal(set) var videoDuration: Double?

    public var progressDescription: String {
        if let progress {
            switch request.kind {
            case .image:
                if let value = StableDiffusionProgress(storedValue: progress) { return value.localizedDescription }
            case .video:
                if let value = LTXVideoProgress(storedValue: progress) { return value.localizedDescription }
            }
        }
        return String(localized: status.title)
    }

    init(request: GenerationRequest, modelID: String, variantOf: UUID? = nil) {
        self.request = request
        self.modelID = modelID
        self.seed = .random(in: UInt64.min...UInt64.max)
        self.variantOf = variantOf
    }
}

enum GenerationGroupError: LocalizedError {
    case invalidBatchSize, emptyPrompt, unavailableModel, missingVideoParameters, threadBusy

    var errorDescription: String? {
        switch self {
        case .invalidBatchSize:
            String(localized: "A batch must contain between 1 and \(GenerationGroup.maximumBatchSize) outputs.")
        case .emptyPrompt: String(localized: "Enter a prompt for every generation request.")
        case .unavailableModel: String(localized: "Select a model for each media type in Settings.")
        case .missingVideoParameters: String(localized: "Choose valid video parameters for every video request.")
        case .threadBusy: String(localized: "The thread is busy. Try again after the current response.")
        }
    }
}

extension GenerationGroup {
    init(name: String, requests: [GenerationRequest]) throws {
        var items: [GenerationItem] = []
        for var request in requests {
            let count = request.versions ?? 1
            guard count > 0, count <= Self.maximumBatchSize - items.count else {
                throw GenerationGroupError.invalidBatchSize
            }
            request.prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !request.prompt.isEmpty else { throw GenerationGroupError.emptyPrompt }
            guard request.kind.isAvailable else { throw GenerationGroupError.unavailableModel }
            let modelID: String
            switch request.kind {
            case .image:
                modelID = ImageTool.modelID
                request.duration = nil
                request.ratio = nil
                request.resolution = nil
            case .video:
                modelID = VideoTool.selectedModelID
                guard let duration = request.duration, GenerationKind.videoDurationRange.contains(duration) else {
                    throw GenerationGroupError.missingVideoParameters
                }
                if modelID == VideoTool.h3ModelID {
                    request.ratio = nil
                    request.resolution = nil
                } else if request.ratio.flatMap(LTXVideoAspectRatio.init(rawValue:)) == nil ||
                            request.resolution.flatMap(LTXVideoResolution.init(rawValue:)) == nil {
                    throw GenerationGroupError.missingVideoParameters
                }
            }
            request.versions = nil
            for _ in 0..<count {
                items.append(GenerationItem(request: request, modelID: modelID))
            }
        }
        guard !items.isEmpty else { throw GenerationGroupError.invalidBatchSize }
        self.init(name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                  items: items, selectedItemID: items.first?.id)
    }
}

extension Message {
    /// Directly requested groups are UI events and do not create model protocol tool calls.
    public var isStandaloneGenerationGroup: Bool { generationGroupData != nil && toolCall == nil }

    public var generationGroup: GenerationGroup? {
        generationGroupData.flatMap { try? JSONDecoder().decode(GenerationGroup.self, from: $0) }
    }

    @MainActor
    @discardableResult
    public static func createGenerationGroup(name: String, requests: [GenerationRequest], in thread: Thread) throws -> Message {
        guard !thread.isGenerating, thread.activeTicket?.isExecuting != true else { throw GenerationGroupError.threadBusy }
        let group = try GenerationGroup(name: name, requests: requests)
        let message = Message(role: .tool, thread: thread)
        let context = ModelContainer.shared.mainContext
        context.insert(message)
        do {
            try message.saveGenerationGroup(group)
        } catch {
            context.delete(message)
            throw error
        }
        message.enqueueGenerationItems(group.items)
        return message
    }

    @MainActor
    func saveGenerationGroup(_ group: GenerationGroup) throws {
        let previous = generationGroupData
        generationGroupData = try JSONEncoder().encode(group)
        do {
            try modelContext?.save()
        } catch {
            generationGroupData = previous
            throw error
        }
    }

    @MainActor
    public func renameGenerationGroup(to name: String) throws {
        guard var group = generationGroup else { return }
        group.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try saveGenerationGroup(group)
    }

    @MainActor
    public func selectGenerationItem(_ id: UUID) throws {
        guard var group = generationGroup, group.selectedItemID != id,
              group.items.contains(where: { $0.id == id }) else { return }
        group.selectedItemID = id
        try saveGenerationGroup(group)
    }

    @MainActor
    public func cancelGenerationItem(_ id: UUID) throws {
        guard var group = generationGroup,
              let index = group.items.firstIndex(where: { $0.id == id }),
              group.items[index].status.isPending else { return }
        group.items[index].status = .cancelled
        group.items[index].progress = nil
        try saveGenerationGroup(group)
        Self.generationJobs[id]?.task.cancel()
    }

    @MainActor
    public func retryGenerationItem(_ id: UUID) throws {
        guard var group = generationGroup,
              let index = group.items.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(group.items[index].status) else { return }
        group.items[index].status = .queued
        group.items[index].error = nil
        try saveGenerationGroup(group)
        enqueueGenerationItems([group.items[index]])
    }

    /// A new seed creates another output while the original stays available.
    @MainActor
    public func addGenerationVersion(of id: UUID, prompt: String) throws {
        guard var group = generationGroup,
              let index = group.items.firstIndex(where: { $0.id == id }) else { return }
        let original = group.items[index]
        var request = original.request
        request.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.prompt.isEmpty else { throw GenerationGroupError.emptyPrompt }
        let item = GenerationItem(request: request, modelID: original.modelID, variantOf: original.id)
        var related = Set([original.id])
        var insertion = index + 1
        while group.items.indices.contains(insertion),
              let parent = group.items[insertion].variantOf, related.contains(parent) {
            related.insert(group.items[insertion].id)
            insertion += 1
        }
        group.items.insert(item, at: insertion)
        group.selectedItemID = item.id
        try saveGenerationGroup(group)
        enqueueGenerationItems([item])
    }

    @MainActor
    public func deleteGenerationItem(_ id: UUID) throws {
        guard var group = generationGroup,
              let index = group.items.firstIndex(where: { $0.id == id }) else { return }
        let removed = group.items.remove(at: index)
        for index in group.items.indices where group.items[index].variantOf == id {
            group.items[index].variantOf = removed.variantOf
        }
        if group.selectedItemID == id {
            group.selectedItemID = group.items.isEmpty ? nil : group.items[min(index, group.items.count - 1)].id
        }
        try saveGenerationGroup(group)
        Self.generationJobs[id]?.task.cancel()
    }

    @MainActor
    public static func recoverInterruptedGenerationGroups() throws {
        let context = ModelContainer.shared.mainContext
        let messages = try context.fetch(FetchDescriptor<Message>(
            predicate: #Predicate { $0.generationGroupData != nil }))
        for message in messages {
            guard var group = message.generationGroup,
                  group.items.contains(where: { $0.status.isPending }) else { continue }
            for index in group.items.indices where group.items[index].status.isPending {
                group.items[index].status = .cancelled
                group.items[index].progress = nil
            }
            message.generationGroupData = try JSONEncoder().encode(group)
        }
        try context.save()
    }

    @MainActor
    func cancelGenerationJobs() {
        for item in generationGroup?.items ?? [] {
            Self.generationJobs[item.id]?.task.cancel()
        }
    }

    @MainActor
    private static var generationJobs: [UUID: (attempt: UUID, task: Task<Void, Never>)] = [:]

    @MainActor
    @discardableResult
    func enqueueGenerationItems(_ items: [GenerationItem]) -> [Task<Void, Never>] {
        guard let directory = thread?.directory else { return [] }
        return items.map { item in
            let reservation = MediaGenerationQueue.reserve()
            let attempt = UUID()
            let task = Task {
                defer {
                    MediaGenerationQueue.release(reservation)
                    if Self.generationJobs[item.id]?.attempt == attempt {
                        Self.generationJobs[item.id] = nil
                    }
                }
                do {
                    try await reservation.wait()
                    guard updateGenerationItem(item.id, attempt: attempt, { $0.status = .generating }) else { return }
                    try await MediaGenerationQueue.selectModel(item.modelID)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let (url, duration) = try await generate(item, attempt: attempt, directory: directory)
                    try Task.checkCancellation()
                    updateGenerationItem(item.id, attempt: attempt) {
                        $0.status = .completed
                        $0.progress = nil
                        $0.url = url
                        $0.videoDuration = duration
                    }
                } catch {
                    updateGenerationItem(item.id, attempt: attempt) {
                        $0.status = Task.isCancelled ? .cancelled : .failed
                        $0.progress = nil
                        $0.error = Task.isCancelled ? nil : error.localizedDescription
                    }
                }
            }
            Self.generationJobs[item.id] = (attempt, task)
            return task
        }
    }

    @MainActor
    private func generate(_ item: GenerationItem, attempt: UUID, directory: URL) async throws -> (URL, Double?) {
        try await ProjectToolContext.$threadDirectory.withValue(directory) {
            let request = item.request
            switch request.kind {
            case .image:
                let output = try await ToolExecutionProgressReporter.$imageGeneration.withValue({ progress in
                    self.updateGenerationItem(item.id, attempt: attempt, save: false) { $0.progress = progress.storedValue }
                }) {
                    try await ImageTool.generate(prompt: request.prompt, seed: item.seed)
                }
                return (output.imageURL, nil)
            case .video:
                guard let duration = request.duration else { throw GenerationGroupError.missingVideoParameters }
                let (output, seconds) = try await ToolExecutionProgressReporter.$videoGeneration.withValue({ progress in
                    self.updateGenerationItem(item.id, attempt: attempt, save: false) { $0.progress = progress.storedValue }
                }) {
                    try await VideoTool.generate(
                        TextToVideoInput(prompt: request.prompt, ratio: request.ratio,
                                         resolution: request.resolution, duration: duration),
                        modelID: item.modelID, seed: item.seed)
                }
                return (output.videoURL, seconds)
            }
        }
    }

    @MainActor
    @discardableResult
    private func updateGenerationItem(
        _ id: UUID, attempt: UUID, save: Bool = true, _ update: (inout GenerationItem) -> Void
    ) -> Bool {
        guard Self.generationJobs[id]?.attempt == attempt, modelContext != nil, !isDeleted,
              let thread, !thread.isDeleted, var group = generationGroup,
              let index = group.items.firstIndex(where: { $0.id == id }),
              group.items[index].status.isPending else { return false }
        update(&group.items[index])
        do {
            if save {
                try saveGenerationGroup(group)
            } else {
                generationGroupData = try JSONEncoder().encode(group)
            }
            return true
        } catch {
            group.items[index].status = .failed
            group.items[index].progress = nil
            group.items[index].error = error.localizedDescription
            group.items[index].url = nil
            group.items[index].videoDuration = nil
            generationGroupData = try? JSONEncoder().encode(group)
            return false
        }
    }
}
