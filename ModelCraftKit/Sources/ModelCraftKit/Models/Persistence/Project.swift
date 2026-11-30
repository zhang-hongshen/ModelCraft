//
//  Project.swift
//  ModelCraft
//
//  Created by Hongshen on 31/3/24.
//

import Foundation
import SwiftData

@Model
public class Project {
    @Attribute(.unique) public var id = UUID()
    public var createdAt: Date = Date.now
    public var title: String

    @Relationship(deleteRule: .cascade, inverse: \Thread.project)
    public var threads: [Thread] = []

    @Relationship(deleteRule: .cascade, inverse: \Schedule.project)
    public var schedules: [Schedule] = []

    public var workingDirectory: URL?
    public var resources: [URL]
    @Relationship(deleteRule: .cascade, inverse: \MemoryNote.project)
    public var memoryNotes: [MemoryNote] = []


    public init(title: String = "", workingDirectory: URL? = nil, resources: [URL] = []) {
        self.title = title
        self.workingDirectory = workingDirectory?.standardizedFileURL
        self.resources = resources.map(\.standardizedFileURL)
    }
}

extension Project {

    public static func fetch(limit: Int? = nil, offset: Int? = nil) -> FetchDescriptor<Project> {
        var descriptor = FetchDescriptor<Project>()
        descriptor.fetchLimit = limit
        descriptor.fetchOffset = offset
        descriptor.sortBy = [.init(\.createdAt, order: .reverse)]
        return descriptor
    }
}

extension Project {

    private var dbPath: String {
        let folder = URL.documentsDirectory
        return folder.appendingPathComponent("\(id.uuidString).fts5").path
    }

    public func search(
        query: String,
        purpose: ProjectSearchPurpose = .automatic,
        numOfResults: Int = 10
    ) async -> [ProjectSearchResult] {
        await ProjectSearchIndex(dbPath: dbPath).search(
            query: query,
            purpose: purpose,
            workingDirectory: workingDirectory,
            resources: resources,
            limit: numOfResults)
    }

    public func clear() {
        deleteIndex()
    }

    public func removeIndex<T>(_ urls: T) where T: Swift.Collection, T.Element == URL {
        ProjectSearchIndex(dbPath: dbPath).remove(paths: urls.map(\.standardizedFileURL.path))
    }

    public func addResources<T>(_ urls: T) where T: Swift.Collection, T.Element == URL {
        let addedResources = urls
            .map(\.standardizedFileURL)
            .filter { !resources.contains($0) }
        resources.append(contentsOf: addedResources)
    }


    public func removeResources(atOffsets: IndexSet) {
        let urlsToRemove = atOffsets.map { resources[$0] }
        removeResources(urlsToRemove)
    }

    public func removeResources<T>(_ urls: T) where T: Swift.Collection, T.Element == URL {
        let removedResources = urls.map(\.standardizedFileURL)
        resources.removeAll { removedResources.contains($0) }
        removeIndex(removedResources)
    }

    public func deleteIndex() {
        let fileManager = FileManager.default
        for path in [dbPath, dbPath + "-shm", dbPath + "-wal"]
        where fileManager.fileExists(atPath: path) {
            try? fileManager.removeItem(atPath: path)
        }
    }

}

/// An absent project makes a note available across the user's conversations.
@Model
public final class MemoryNote {
    @Attribute(.unique) public var id = UUID()
    public var project: Project?
    public var text: String
    public var updatedAt = Date.now
    public var sourceThreadID: UUID?
    public var sourceMessageID: UUID?
    public var exampleThreadID: UUID?
    public var exampleMessageID: UUID?

    public init(text: String, project: Project?) {
        self.text = text
        self.project = project
    }

    public static func fetch(projectID: UUID?) -> FetchDescriptor<MemoryNote> {
        FetchDescriptor(
            predicate: #Predicate<MemoryNote> { $0.project?.id == projectID },
            sortBy: [SortDescriptor(\.updatedAt), SortDescriptor(\.id)])
    }

    /// Opaque token for checking a reviewed note immediately before a cleanup write.
    public var revision: String { String(updatedAt.timeIntervalSinceReferenceDate.bitPattern, radix: 16) }

    public var promptText: String {
        var line = "[\(id)] \(text)"
        if let exampleThreadID, let exampleMessageID {
            line += " (example thread_id=\(exampleThreadID) message_id=\(exampleMessageID))"
        }
        return line
    }
}
