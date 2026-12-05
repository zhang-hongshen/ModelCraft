import Foundation

/// One slot for image and video rendering, including model switches and file writes.
@MainActor
enum MediaGenerationQueue {
    struct Reservation {
        let id: UUID
        let start: AsyncStream<Void>

        func wait() async throws {
            for await _ in start { break }
            await ModelEvolution.shared.yieldToForeground()
            try Task.checkCancellation()
        }
    }

    private static var waiting: [(id: UUID, start: AsyncStream<Void>.Continuation)] = []
    private static var loadedModel: String?
    static var hasWork: Bool { !waiting.isEmpty }

    static func reserve() -> Reservation {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        waiting.append((id, continuation))
        if waiting.count == 1 { continuation.yield(()) }
        return Reservation(id: id, start: stream)
    }

    static func release(_ reservation: Reservation) {
        guard let index = waiting.firstIndex(where: { $0.id == reservation.id }) else { return }
        waiting.remove(at: index).start.finish()
        if index == 0 { waiting.first?.start.yield(()) }
    }

    static func selectModel(_ model: String) async throws {
        try Task.checkCancellation()
        if loadedModel != model {
            switch loadedModel {
            case ImageTool.modelID: await StableDiffusionEvaluator.shared.evict()
            case let id?: await VideoTool.evict(modelID: id)
            case nil: break
            }
            loadedModel = model
        }
        try Task.checkCancellation()
    }

    static func run<Output>(model: String, operation: () async throws -> Output) async throws -> Output {
        let reservation = reserve()
        defer { release(reservation) }
        try await reservation.wait()
        try await selectModel(model)
        return try await operation()
    }
}
