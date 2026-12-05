import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import HuggingFace
import IOKit.ps
import Observation
import SwiftData

/// Owns automatic training, the local version registry, and promotion of evaluated weights.
@MainActor
@Observable
public final class ModelEvolution {
    public static let shared = ModelEvolution()

    public enum Feedback: String {
        case useful, rejected, copied, corrected
    }

    public struct Evaluation: Codable, Sendable {
        public let previousLoss: Float
        public let candidateLoss: Float
        public let previousGeneralLoss: Float
        public let candidateGeneralLoss: Float
        public let baseGeneralLoss: Float
        public let heldOutCount: Int
        public let passed: Bool
    }

    public struct Version: Codable, Identifiable, Sendable {
        public let id: UUID
        public let parentID: UUID?
        public let createdAt: Date
        public let evaluation: Evaluation
    }

    public struct History: Codable, Sendable {
        public fileprivate(set) var versions: [Version] = []
        public fileprivate(set) var activeID: UUID?
        public fileprivate(set) var isPinned = false
        public fileprivate(set) var lastEvaluation: Evaluation?
        fileprivate var attemptedSamples: [String] = []
    }

    struct Sample: Sendable {
        let prompt: String
        let answer: String
        var isPreferred = false
        var priority = 0

        var group: String {
            ModelEvolution.digest(prompt.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }

        var fingerprint: String { ModelEvolution.digest(group + "\n" + answer) }
    }

    public var isEnabled: Bool { UserSettings.shared.modelEvolutionEnabled }
    public private(set) var trainingModelID: String?
    public private(set) var histories: [String: History] = [:]
    public private(set) var errorMessage: String?
    private var training: Task<Void, Never>?
    private var lastCheck = Date.distantPast
    private var retryAfter: [String: Date] = [:]

    private init() {}

    public func setEnabled(_ enabled: Bool) {
        if enabled, UserDefaults.modelCraft.object(forKey: UserDefaults.modelEvolutionStartedAt) == nil {
            UserDefaults.modelCraft.set(Date.now, forKey: UserDefaults.modelEvolutionStartedAt)
        }
        UserSettings.shared.modelEvolutionEnabled = enabled
        lastCheck = .distantPast
        if !enabled { training?.cancel() }
    }

    private nonisolated static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func directory(modelID: String, snapshot: URL) -> URL {
        URL.appSupportDirectory.appending(path: "ModelEvolution", directoryHint: .isDirectory)
            .appending(path: digest(modelID + "\n" + snapshot.lastPathComponent), directoryHint: .isDirectory)
    }

    private nonisolated static func readHistory(in directory: URL) throws -> History {
        do {
            return try JSONDecoder().decode(
                History.self, from: Data(contentsOf: directory.appending(path: "history.json")))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return History()
        }
    }

    private func writeHistory(_ history: History, in directory: URL, modelID: String) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(history).write(to: directory.appending(path: "history.json"), options: .atomic)
        histories[modelID] = history
    }

    nonisolated static func activeAdapter(modelID: String, snapshot: URL) -> URL? {
        let directory = directory(modelID: modelID, snapshot: snapshot)
        guard let history = try? readHistory(in: directory), let id = history.activeID else { return nil }
        return directory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    public func refresh(models: [LocalModel]) {
        var current: [String: History] = [:]
        for model in models {
            guard let snapshot = HubCache.default.cachedModelDirectory(id: model.id) else { continue }
            do {
                current[model.id] = try Self.readHistory(in: Self.directory(modelID: model.id, snapshot: snapshot))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        histories = current
    }

    public func useVersion(_ id: UUID?, for modelID: String) throws {
        try updateSelection(for: modelID) { history in
            history.activeID = id
            history.isPinned = true
        }
    }

    public func resumeUpdates(for modelID: String) throws {
        try updateSelection(for: modelID) { history in
            history.isPinned = false
        }
    }

    private func updateSelection(for modelID: String, update: (inout History) -> Void) throws {
        let snapshot = try HubCache.default.modelDirectory(id: modelID)
        let directory = Self.directory(modelID: modelID, snapshot: snapshot)
        var history = try Self.readHistory(in: directory)
        let previous = history.activeID
        update(&history)
        if let active = history.activeID {
            guard history.versions.contains(where: { $0.id == active }),
                  FileManager.default.fileExists(atPath: directory.appending(path: "\(active.uuidString)/adapters.safetensors").path),
                  FileManager.default.fileExists(atPath: directory.appending(path: "\(active.uuidString)/adapter_config.json").path)
            else { throw CocoaError(.fileReadNoSuchFile) }
        }
        training?.cancel()
        try writeHistory(history, in: directory, modelID: modelID)
        if previous != history.activeID {
            LMService.shared.invalidateEvolutionCaches(modelID: modelID, snapshot: snapshot, previous: previous)
        }
    }

    public func feedback(for turn: AssistantTurn) -> Feedback? {
        turn.messages.first?.evolutionDisposition.flatMap(Feedback.init(rawValue:))
    }

    public func canRate(_ turn: AssistantTurn) -> Bool {
        isEnabled && Self.trainingPair(in: turn) != nil
    }

    public func correction(for turn: AssistantTurn) -> String? {
        turn.messages.first?.evolutionCorrection
    }

    public func record(_ feedback: Feedback?, correction: String? = nil, for turn: AssistantTurn) throws {
        guard canRate(turn), let message = turn.messages.first else { return }
        let previous = message.evolutionDisposition
        let previousCorrection = message.evolutionCorrection
        if feedback == .copied, previous != nil { return }
        let correction = correction?.trimmingCharacters(in: .whitespacesAndNewlines)
        if feedback == .corrected {
            guard let correction, !correction.isEmpty, correction.utf8.count <= 2_000 else { return }
        }
        message.evolutionDisposition = feedback?.rawValue
        message.evolutionCorrection = feedback == .corrected ? correction : nil
        do {
            try message.modelContext?.save()
            training?.cancel()
        } catch {
            message.evolutionDisposition = previous
            message.evolutionCorrection = previousCorrection
            throw error
        }
    }

    private static func trainingPair(in turn: AssistantTurn) -> (Message, Message)? {
        guard let user = turn.userMessage, turn.messages.count == 1,
              let reply = turn.messages.first, reply.evolutionModelID != nil,
              reply.status == .generated, reply.role == .assistant,
              reply.parentID == user.id, user.role == .user,
              user.thread?.project == nil, user.thread?.schedule == nil,
              user.files.isEmpty, reply.files.isEmpty,
              !user.content.isEmpty, user.content.utf8.count <= 1_200,
              !reply.content.isEmpty else { return nil }
        return (user, reply)
    }

    private func samples(modelID: String, since: Date) throws -> [Sample] {
        let context = ModelContainer.shared.mainContext
        var descriptor = FetchDescriptor<Message>(
            predicate: #Predicate { $0.evolutionModelID == modelID && $0.createdAt >= since },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse), SortDescriptor(\.id)])
        descriptor.fetchLimit = 400
        var byPrompt: [String: Sample] = [:]
        var order: [String] = []
        for reply in try context.fetch(descriptor) {
            guard let user = reply.thread?.messages.first(where: { $0.id == reply.parentID }),
                  Self.trainingPair(in: AssistantTurn(userMessage: user, messages: [reply])) != nil
            else { continue }
            var answer = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if answer.hasPrefix("<think>"), let end = answer.range(of: "</think>") {
                answer = String(answer[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let feedback = reply.evolutionDisposition.flatMap(Feedback.init(rawValue:))
            if feedback == .rejected { continue }
            if let correction = reply.evolutionCorrection { answer = correction }
            guard !answer.isEmpty, answer.utf8.count <= 2_000,
                  !answer.contains("<think>"), !answer.contains("```ui"),
                  !answer.contains("<tool_call>") else { continue }
            let priority = switch feedback {
            case .corrected: 3
            case .useful: 2
            case .copied: 1
            default: 0
            }
            let sample = Sample(prompt: user.content, answer: answer, isPreferred: priority > 0, priority: priority)
            let group = sample.group
            if let old = byPrompt[group] {
                if sample.priority > old.priority { byPrompt[group] = sample }
            } else {
                byPrompt[group] = sample
                order.append(group)
            }
        }
        return order.compactMap { byPrompt[$0] }
    }

    public func yieldToForeground() async {
        guard let running = training else { return }
        running.cancel()
        await running.value
    }

    public func check(models: [LocalModel], modelTasksRunning: Bool) {
        guard isEnabled, !modelTasksRunning, !MediaGenerationQueue.hasWork, !LMService.shared.hasForegroundWork,
              training == nil, Date.now.timeIntervalSince(lastCheck) >= 60,
              Self.resourcesAllowTraining(reserve: 0),
              let since = UserDefaults.modelCraft.object(forKey: UserDefaults.modelEvolutionStartedAt) as? Date
        else { return }
        lastCheck = .now
        do {
            let busy = try ModelContainer.shared.mainContext.fetchCount(
                FetchDescriptor<Ticket>(predicate: #Predicate { $0.isExecuting }))
            guard busy == 0 else { return }
            for model in models where (retryAfter[model.id] ?? .distantPast) <= .now {
                guard let snapshot = model.evolutionSnapshot,
                      HubCache.default.cachedModelDirectory(id: model.id) == snapshot,
                      Self.resourcesAllowTraining(reserve: Self.requiredMemory(modelSize: model.size))
                else { continue }
                let directory = Self.directory(modelID: model.id, snapshot: snapshot)
                let history = try Self.readHistory(in: directory)
                guard !history.isPinned else { continue }
                let samples = try samples(modelID: model.id, since: since)
                let (train, heldOut) = Self.split(samples)
                let previous = Set(history.attemptedSamples)
                let fresh = train.count { $0.isPreferred && !previous.contains($0.fingerprint) }
                guard fresh >= 4, train.count(where: \.isPreferred) >= 8, heldOut.count >= 3 else { continue }
                start(model: model, snapshot: snapshot, directory: directory, history: history,
                      train: train, heldOut: heldOut, since: since)
                return
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func split(_ samples: [Sample]) -> (train: [Sample], heldOut: [Sample]) {
        let holdoutGroups = samples.filter { $0.group.first.map { "0123".contains($0) } == true }
        let heldKeys = Set(holdoutGroups.map(\.group))
        let pool = samples.filter { !heldKeys.contains($0.group) }
        let preferred = pool.filter(\.isPreferred)
        let replay = pool.filter { !$0.isPreferred }
        // Include older preferences and neutral turns alongside new feedback.
        let training = Array(preferred.prefix(32)) + Array(preferred.dropFirst(32).suffix(8))
            + Array(replay.prefix(8))
        return (training, Array(holdoutGroups.filter(\.isPreferred).prefix(12)))
    }

    private func start(
        model: LocalModel, snapshot: URL, directory: URL, history: History,
        train: [Sample], heldOut: [Sample], since: Date
    ) {
        let id = UUID()
        let staging = directory.appending(path: ".\(id.uuidString)", directoryHint: .isDirectory)
        let parent = history.activeID.map { directory.appending(path: $0.uuidString, directoryHint: .isDirectory) }
        let fingerprints = train.map(\.fingerprint)
        let heldOutFingerprints = heldOut.map(\.fingerprint)
        trainingModelID = model.id
        errorMessage = nil
        training = Task(priority: .utility) {
            defer {
                training = nil
                trainingModelID = nil
                try? FileManager.default.removeItem(at: staging)
            }
            do {
                let evaluation = try await ModelEvolutionTraining.run(
                    snapshot: snapshot, parent: parent, train: train, heldOut: heldOut, staging: staging)
                try Task.checkCancellation()
                guard isEnabled, Self.resourcesAllowTraining(reserve: 0),
                      HubCache.default.cachedModelDirectory(id: model.id) == snapshot else { return }
                let currentSamples = Self.split(try samples(modelID: model.id, since: since))
                guard currentSamples.train.map(\.fingerprint) == fingerprints,
                      currentSamples.heldOut.map(\.fingerprint) == heldOutFingerprints else { return }
                var updated = history
                if let evaluation { updated.lastEvaluation = evaluation }
                updated.attemptedSamples = fingerprints
                if let evaluation, evaluation.passed {
                    let destination = directory.appending(path: id.uuidString, directoryHint: .isDirectory)
                    try FileManager.default.moveItem(at: staging, to: destination)
                    updated.versions.insert(Version(id: id, parentID: history.activeID,
                                                    createdAt: .now, evaluation: evaluation), at: 0)
                    updated.activeID = id
                    do {
                        try writeHistory(updated, in: directory, modelID: model.id)
                    } catch {
                        try? FileManager.default.removeItem(at: destination)
                        throw error
                    }
                    LMService.shared.invalidateEvolutionCaches(
                        modelID: model.id, snapshot: snapshot, previous: history.activeID)
                } else {
                    try writeHistory(updated, in: directory, modelID: model.id)
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
                retryAfter[model.id] = .now.addingTimeInterval(3_600)
            }
        }
    }

    nonisolated static func requiredMemory(modelSize: Int64) -> UInt64 {
        UInt64(modelSize) * 2 + 3_000_000_000
    }

    nonisolated static func resourcesAllowTraining(reserve: UInt64) -> Bool {
        let process = ProcessInfo.processInfo
        guard reserve <= ModelStoreHardware.current.modelMemoryBudget,
              process.thermalState == .nominal, !process.isLowPowerModeEnabled,
              let power = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(power)?.takeUnretainedValue(),
              source as String == "AC Power"
        else { return false }
        let events: [CGEventType] = [.keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                     .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel]
        guard events.allSatisfy({
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= 180
        }) else { return false }
        var load = 0.0
        guard getloadavg(&load, 1) == 1, load < Double(process.activeProcessorCount) * 0.6 else { return false }

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        let available = (UInt64(statistics.free_count) + UInt64(statistics.inactive_count)) * UInt64(vm_kernel_page_size)
        return result == KERN_SUCCESS && available >= max(reserve, 1_000_000_000)
    }
}
