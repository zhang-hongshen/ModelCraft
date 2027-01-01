//
//  CreationStore.swift
//  Cedar
//

import AppKit
import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class CreationStore {
    static let shared = CreationStore()

    struct AgentUpdateBanner: Identifiable, Equatable {
        let id = UUID()
        let projectID: UUID
        let summary: String
        let revision: Int
        let timestamp: Date
    }

    private(set) var summaries: [CreationSummary] = []
    private(set) var assets: [CreationAsset] = []
    private(set) var loadedProjects: [UUID: CreationProject] = [:]
    private(set) var versionsByProject: [UUID: [CreationVersionRecord]] = [:]
    var selections: [UUID: CreationEditorSelection] = [:]
    private(set) var thumbnailRevisions: [UUID: Int] = [:]
    var lastAgentUpdate: AgentUpdateBanner?

    let rootDirectory: URL
    private let projectsDirectory: URL
    private let assetsDirectory: URL
    private let indexURL: URL
    private let assetsIndexURL: URL

    private var undoStacks: [UUID: [CreationProject]] = [:]
    private var redoStacks: [UUID: [CreationProject]] = [:]
    private var autoSaveTasks: [UUID: Task<Void, Never>] = [:]
    private var idleSnapshotTasks: [UUID: Task<Void, Never>] = [:]
    private var thumbnailTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingUserSummaries: [UUID: String] = [:]
    private var ingestedMessageIDs: Set<UUID> = []

    private let maxUndoDepth = 50
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(rootDirectory: URL? = nil) {
        let base = rootDirectory ?? URL.storageDirectory.appending(path: "Creations", directoryHint: .isDirectory)
        self.rootDirectory = base
        self.projectsDirectory = base.appending(path: "Projects", directoryHint: .isDirectory)
        self.assetsDirectory = base.appending(path: "Assets", directoryHint: .isDirectory)
        self.indexURL = base.appending(path: "index.json")
        self.assetsIndexURL = base.appending(path: "assets.json")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        ensureDirectories()
        loadIndices()
    }

    // MARK: - Queries

    func project(id: UUID) -> CreationProject? {
        if let loaded = loadedProjects[id] {
            return loaded
        }
        let url = projectFileURL(for: id)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode(CreationProject.self, from: data) else {
            return nil
        }
        loadedProjects[id] = decoded
        loadVersionsIfNeeded(for: id)
        return decoded
    }

    func project(forSourceMessageID messageID: UUID) -> CreationProject? {
        guard let summary = summaries.first(where: { $0.sourceMessageID == messageID }) else {
            return nil
        }
        return project(id: summary.id)
    }

    func summary(forSourceMessageID messageID: UUID) -> CreationSummary? {
        summaries.first(where: { $0.sourceMessageID == messageID })
    }

    func projects(forThreadID threadID: UUID?, workspaceProjectID: UUID? = nil) -> [CreationSummary] {
        summaries.filter { item in
            if let threadID, item.threadID == threadID {
                return true
            }
            if let workspaceProjectID, item.workspaceProjectID == workspaceProjectID {
                return true
            }
            if threadID == nil && workspaceProjectID == nil {
                return item.threadID == nil
            }
            return false
        }
    }

    func threadProjects(for threadID: UUID) -> [CreationSummary] {
        summaries.filter { $0.threadID == threadID }
    }

    func selection(for projectID: UUID) -> CreationEditorSelection {
        selections[projectID] ?? CreationEditorSelection()
    }

    func updateSelection(for projectID: UUID, _ mutate: (inout CreationEditorSelection) -> Void) {
        var current = selections[projectID] ?? CreationEditorSelection()
        mutate(&current)
        selections[projectID] = current
    }

    func canUndo(projectID: UUID) -> Bool {
        !(undoStacks[projectID]?.isEmpty ?? true)
    }

    func canRedo(projectID: UUID) -> Bool {
        !(redoStacks[projectID]?.isEmpty ?? true)
    }

    func versions(for projectID: UUID) -> [CreationVersionRecord] {
        loadVersionsIfNeeded(for: projectID)
        return versionsByProject[projectID] ?? []
    }

    func asset(id: String) -> CreationAsset? {
        assets.first(where: { $0.id == id })
    }

    func assetURL(for assetID: String) -> URL? {
        guard let asset = asset(id: assetID) else { return nil }
        let url = assetsDirectory
            .appending(path: asset.id, directoryHint: .isDirectory)
            .appending(path: asset.filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func assetURLMap() -> [String: URL] {
        var map: [String: URL] = [:]
        for asset in assets {
            let url = assetsDirectory
                .appending(path: asset.id, directoryHint: .isDirectory)
                .appending(path: asset.filename)
            if FileManager.default.fileExists(atPath: url.path) {
                map[asset.id] = url
            }
        }
        return map
    }

    func assets(for project: CreationProject) -> [CreationAsset] {
        let referenced = project.referencedAssetIDs
        return assets.filter { referenced.contains($0.id) }
    }

    func thumbnailURL(for projectID: UUID) -> URL {
        projectDirectory(for: projectID).appending(path: "thumbnail.png")
    }

    // MARK: - Creation & Mutation

    @discardableResult
    func createProject(
        title: String,
        kind: CreationKind,
        threadID: UUID? = nil,
        workspaceProjectID: UUID? = nil,
        sourceMessageID: UUID? = nil,
        content: CreationContent? = nil,
        author: CreationEditAuthor = .user,
        openInSidebar: Bool = true
    ) -> CreationProject {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? defaultTitle(for: kind) : trimmed
        let project = CreationProject(
            title: resolvedTitle,
            kind: kind,
            threadID: threadID,
            workspaceProjectID: workspaceProjectID,
            sourceMessageID: sourceMessageID,
            revision: 1,
            createdAt: .now,
            updatedAt: .now,
            content: content
        )
        loadedProjects[project.id] = project
        upsertSummary(project.summary)
        persistProjectNow(project)
        writeSnapshot(for: project, author: author, summary: String(localized: "Initial version"))
        scheduleThumbnailRefresh(for: project)

        if openInSidebar {
            GlobalStore.shared.openCreation(project.id)
        }
        return project
    }

    func updateProjectByUser(
        _ projectID: UUID,
        summary: String = String(localized: "Manual edit"),
        recordUndo: Bool = true,
        mutate: (inout CreationProject) -> Void
    ) {
        guard var current = project(id: projectID) else { return }
        let before = current
        mutate(&current)
        guard current != before else { return }

        if recordUndo {
            pushUndoState(before, for: projectID)
            redoStacks[projectID] = []
        }

        current.revision += 1
        current.updatedAt = .now
        loadedProjects[projectID] = current
        upsertSummary(current.summary)
        pendingUserSummaries[projectID] = summary

        scheduleAutoSave(for: projectID)
        scheduleIdleSnapshot(for: projectID)
        scheduleThumbnailRefresh(for: current)
    }

    @discardableResult
    func applyAgentEdit(
        projectID: UUID,
        expectedRevision: Int? = nil,
        summary: String,
        openInSidebar: Bool = true,
        mutate: (inout CreationProject) throws -> Void
    ) throws -> (project: CreationProject, conflictDetected: Bool) {
        flushPendingSave(for: projectID)
        guard var current = project(id: projectID) else {
            throw CreationStoreError.projectNotFound(projectID.uuidString)
        }
        let before = current
        let conflictDetected = expectedRevision != nil && expectedRevision != current.revision

        // Always record pre-edit snapshot if there are unsaved user changes or conflict
        let existingVersions = versions(for: projectID)
        if conflictDetected || existingVersions.first?.revision != current.revision {
            let note = conflictDetected
                ? String(localized: "Auto-saved before concurrent Agent edit")
                : String(localized: "Before Agent edit")
            writeSnapshot(for: current, author: .system, summary: note)
        }

        try mutate(&current)
        if current == before {
            if openInSidebar {
                GlobalStore.shared.openCreation(projectID)
            }
            return (current, conflictDetected)
        }

        pushUndoState(before, for: projectID)
        redoStacks[projectID] = []

        current.revision += 1
        current.updatedAt = .now
        loadedProjects[projectID] = current
        upsertSummary(current.summary)
        persistProjectNow(current)
        writeSnapshot(for: current, author: .agent, summary: summary)
        scheduleThumbnailRefresh(for: current)

        lastAgentUpdate = AgentUpdateBanner(
            projectID: projectID,
            summary: summary,
            revision: current.revision,
            timestamp: .now
        )

        if openInSidebar {
            GlobalStore.shared.openCreation(projectID)
        }
        return (current, conflictDetected)
    }

    func undo(projectID: UUID) {
        guard var stack = undoStacks[projectID],
              let previous = stack.popLast(),
              let current = project(id: projectID) else { return }
        undoStacks[projectID] = stack
        var redo = redoStacks[projectID] ?? []
        redo.append(current)
        redoStacks[projectID] = redo

        var restored = previous
        restored.revision = current.revision + 1
        restored.updatedAt = .now
        loadedProjects[projectID] = restored
        upsertSummary(restored.summary)
        scheduleAutoSave(for: projectID)
        scheduleThumbnailRefresh(for: restored)
    }

    func redo(projectID: UUID) {
        guard var stack = redoStacks[projectID],
              let next = stack.popLast(),
              let current = project(id: projectID) else { return }
        redoStacks[projectID] = stack
        pushUndoState(current, for: projectID)

        var restored = next
        restored.revision = current.revision + 1
        restored.updatedAt = .now
        loadedProjects[projectID] = restored
        upsertSummary(restored.summary)
        scheduleAutoSave(for: projectID)
        scheduleThumbnailRefresh(for: restored)
    }

    @discardableResult
    func saveVersion(
        projectID: UUID,
        author: CreationEditAuthor = .user,
        summary: String
    ) -> CreationVersionRecord? {
        flushPendingSave(for: projectID)
        guard let current = project(id: projectID) else { return nil }
        return writeSnapshot(for: current, author: author, summary: summary)
    }

    @discardableResult
    func restoreVersion(
        projectID: UUID,
        versionID: UUID,
        author: CreationEditAuthor = .user
    ) throws -> CreationProject {
        flushPendingSave(for: projectID)
        guard let current = project(id: projectID) else {
            throw CreationStoreError.projectNotFound(projectID.uuidString)
        }
        let records = versions(for: projectID)
        guard let record = records.first(where: { $0.id == versionID }) else {
            throw CreationStoreError.versionNotFound(versionID.uuidString)
        }
        let snapshotURL = versionsDirectory(for: projectID).appending(path: record.filename)
        let data = try Data(contentsOf: snapshotURL)
        let snapshot = try decoder.decode(CreationVersionSnapshot.self, from: data)

        // Preserve current state if not already snapshotted
        if records.first?.revision != current.revision {
            writeSnapshot(for: current, author: .system, summary: String(localized: "Before restore"))
        }

        pushUndoState(current, for: projectID)
        redoStacks[projectID] = []

        var restored = snapshot.project
        restored.revision = current.revision + 1
        restored.updatedAt = .now
        loadedProjects[projectID] = restored
        upsertSummary(restored.summary)
        persistProjectNow(restored)
        writeSnapshot(
            for: restored,
            author: author,
            summary: String(localized: "Restored from v\(record.revision)")
        )
        scheduleThumbnailRefresh(for: restored)
        return restored
    }

    // MARK: - Deletion & Garbage Collection

    func deleteProject(id: UUID) {
        autoSaveTasks.removeValue(forKey: id)?.cancel()
        idleSnapshotTasks.removeValue(forKey: id)?.cancel()
        thumbnailTasks.removeValue(forKey: id)?.cancel()
        loadedProjects.removeValue(forKey: id)
        versionsByProject.removeValue(forKey: id)
        selections.removeValue(forKey: id)
        undoStacks.removeValue(forKey: id)
        redoStacks.removeValue(forKey: id)
        summaries.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: projectDirectory(for: id))
        persistIndex()

        if GlobalStore.shared.activeCreationID == id {
            GlobalStore.shared.closeRightSidebarIfShowing(creationID: id)
        }
        collectOrphanedAssets()
    }

    func deleteProjects(forThreadID threadID: UUID) {
        let toDelete = summaries.filter { $0.threadID == threadID }.map(\.id)
        guard !toDelete.isEmpty else { return }
        for id in toDelete {
            autoSaveTasks.removeValue(forKey: id)?.cancel()
            idleSnapshotTasks.removeValue(forKey: id)?.cancel()
            thumbnailTasks.removeValue(forKey: id)?.cancel()
            loadedProjects.removeValue(forKey: id)
            versionsByProject.removeValue(forKey: id)
            selections.removeValue(forKey: id)
            undoStacks.removeValue(forKey: id)
            redoStacks.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: projectDirectory(for: id))
            if GlobalStore.shared.activeCreationID == id {
                GlobalStore.shared.closeRightSidebarIfShowing(creationID: id)
            }
        }
        summaries.removeAll { $0.threadID == threadID }
        persistIndex()
        collectOrphanedAssets()
    }

    func collectOrphanedAssets() {
        var referenced: Set<String> = []
        for summary in summaries {
            if let project = project(id: summary.id) {
                referenced.formUnion(project.referencedAssetIDs)
            }
        }

        let remaining = assets.filter { asset in
            if referenced.contains(asset.id) || asset.isPinned || asset.kind == .audio {
                return true
            }
            let dir = assetsDirectory.appending(path: asset.id, directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: dir)
            return false
        }
        if remaining.count != assets.count {
            assets = remaining
            persistAssetsIndex()
        }
    }

    // MARK: - Assets

    @discardableResult
    func importAsset(
        from sourceURL: URL,
        kind: CreationAssetKind? = nil,
        metadata: CreationAssetMetadata = .init(),
        threadID: UUID? = nil,
        workspaceProjectID: UUID? = nil,
        isPinned: Bool = false
    ) throws -> CreationAsset {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }

        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw CreationStoreError.assetNotFound(sourceURL.path)
        }

        let detectedKind = kind ?? Self.inferAssetKind(from: sourceURL)
        let hash = try Self.sha256Hex(of: sourceURL)
        let filename = sourceURL.lastPathComponent.isEmpty
            ? "asset.\(sourceURL.pathExtension.isEmpty ? "bin" : sourceURL.pathExtension)"
            : sourceURL.lastPathComponent

        let folder = assetsDirectory.appending(path: hash, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if let index = assets.firstIndex(where: { $0.id == hash }) {
            let existing = assets[index]
            let existingFile = folder.appending(path: existing.filename)
            if !FileManager.default.fileExists(atPath: existingFile.path) {
                try FileManager.default.copyItem(at: sourceURL, to: existingFile)
            }
            var updated = existing
            if updated.metadata.prompt == nil { updated.metadata.prompt = metadata.prompt }
            if updated.metadata.modelID == nil { updated.metadata.modelID = metadata.modelID }
            if updated.metadata.seed == nil { updated.metadata.seed = metadata.seed }
            if updated.metadata.sourceTool == nil { updated.metadata.sourceTool = metadata.sourceTool }
            if isPinned { updated.isPinned = true }
            assets[index] = updated
            persistAssetsIndex()
            return updated
        }

        let destination = folder.appending(path: filename)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.copyItem(at: sourceURL, to: destination)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        var enrichedMetadata = metadata
        Self.populateMediaDimensions(url: destination, kind: detectedKind, metadata: &enrichedMetadata)

        let asset = CreationAsset(
            id: hash,
            filename: filename,
            kind: detectedKind,
            mimeType: Self.mimeType(for: destination, kind: detectedKind),
            byteSize: byteSize,
            createdAt: .now,
            metadata: enrichedMetadata,
            threadID: threadID,
            workspaceProjectID: workspaceProjectID,
            isPinned: isPinned
        )
        assets.insert(asset, at: 0)
        persistAssetsIndex()

        if detectedKind == .video || detectedKind == .audio {
            Task { [weak self] in
                let info = await Self.loadAVMediaInfo(url: destination, kind: detectedKind)
                guard let self, let idx = self.assets.firstIndex(where: { $0.id == hash }) else { return }
                var changed = false
                if let duration = info.duration, self.assets[idx].metadata.duration == nil {
                    self.assets[idx].metadata.duration = duration
                    changed = true
                }
                if let w = info.width, self.assets[idx].metadata.width == nil {
                    self.assets[idx].metadata.width = w
                    changed = true
                }
                if let h = info.height, self.assets[idx].metadata.height == nil {
                    self.assets[idx].metadata.height = h
                    changed = true
                }
                if changed {
                    self.persistAssetsIndex()
                }
            }
        }
        return asset
    }

    func togglePinAsset(id: String) {
        guard let idx = assets.firstIndex(where: { $0.id == id }) else { return }
        assets[idx].isPinned.toggle()
        persistAssetsIndex()
    }

    // MARK: - Automatic Ingestion from ModelCraftKit Media Tools & Generation Groups

    @discardableResult
    func ingestCompletedToolMessage(
        _ message: Message,
        autoOpen: Bool = false
    ) -> CreationProject? {
        guard message.toolCallStatus == .completed,
              let toolCall = message.toolCall,
              let result = message.toolCallResult else {
            return nil
        }

        let name = toolCall.function.name
        guard name == ToolNames.textToImage || name == ToolNames.textToVideo || name == "text_to_audio" else {
            return nil
        }

        if let existing = project(forSourceMessageID: message.id) {
            return existing
        }

        guard let mediaLink = firstMediaLink(in: result) else { return nil }
        let fileURL = mediaLink.url
        guard fileURL.isFileURL, FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }

        if ingestedMessageIDs.contains(message.id) {
            return project(forSourceMessageID: message.id)
        }
        ingestedMessageIDs.insert(message.id)

        let prompt = toolCall.function.arguments["prompt"]?.stringValue
        let seed: Int? = Self.decodeArgument(toolCall.function.arguments["seed"])
        let threadID = message.thread?.id
        let workspaceProjectID = message.thread?.project?.id

        if name == "text_to_audio" || mediaLink.mimeType?.hasPrefix("audio") == true {
            _ = try? importAsset(
                from: fileURL,
                kind: .audio,
                metadata: CreationAssetMetadata(
                    prompt: prompt,
                    modelID: "musicgen-small",
                    seed: seed,
                    sourceTool: name
                ),
                threadID: threadID,
                workspaceProjectID: workspaceProjectID,
                isPinned: true
            )
            return nil
        }

        if name == ToolNames.textToImage {
            let modelID = UserSettings.shared.imageGenerationModelID
            guard let asset = try? importAsset(
                from: fileURL,
                kind: .image,
                metadata: CreationAssetMetadata(
                    prompt: prompt,
                    modelID: modelID.isEmpty ? nil : modelID,
                    seed: seed,
                    sourceTool: name
                ),
                threadID: threadID,
                workspaceProjectID: workspaceProjectID
            ) else { return nil }

            let width = Double(asset.metadata.width ?? 1024)
            let height = Double(asset.metadata.height ?? 1024)
            let layer = ImageLayer(
                name: String(localized: "Generated Image"),
                kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fill)),
                x: 0,
                y: 0,
                width: width,
                height: height
            )
            let doc = ImageDocument(
                canvas: CreationCanvas(width: width, height: height, background: .white),
                layers: [layer]
            )
            let title = Self.titleFromPrompt(prompt, fallback: String(localized: "Untitled Image"))
            return createProject(
                title: title,
                kind: .image,
                threadID: threadID,
                workspaceProjectID: workspaceProjectID,
                sourceMessageID: message.id,
                content: .image(doc),
                author: .agent,
                openInSidebar: autoOpen
            )
        }

        if name == ToolNames.textToVideo {
            let modelID = UserSettings.shared.videoGenerationModelID
            let durationArg: Double = Self.decodeArgument(toolCall.function.arguments["duration_seconds"])
                ?? Self.decodeArgument(toolCall.function.arguments["duration"])
                ?? 5.0
            guard let asset = try? importAsset(
                from: fileURL,
                kind: .video,
                metadata: CreationAssetMetadata(
                    prompt: prompt,
                    modelID: modelID.isEmpty ? nil : modelID,
                    seed: seed,
                    duration: durationArg,
                    sourceTool: name
                ),
                threadID: threadID,
                workspaceProjectID: workspaceProjectID
            ) else { return nil }

            let width = Double(asset.metadata.width ?? 1280)
            let height = Double(asset.metadata.height ?? 720)
            let duration = max(0.5, asset.metadata.duration ?? durationArg)
            let scene = VideoScene(
                name: String(localized: "Scene 1"),
                notes: prompt,
                duration: duration
            )
            let clip = VideoClip(
                sceneID: scene.id,
                name: Self.titleFromPrompt(prompt, fallback: String(localized: "Clip 1")),
                kind: .video(assetID: asset.id),
                startTime: 0,
                duration: duration
            )
            let doc = VideoDocument(
                canvas: CreationCanvas(width: width, height: height, background: .black),
                fps: 30,
                scenes: [scene],
                tracks: [
                    VideoTrack(name: "Video", kind: .video, clips: [clip]),
                    VideoTrack(name: "Overlay", kind: .overlay),
                    VideoTrack(name: "Audio", kind: .audio),
                ]
            )
            let title = Self.titleFromPrompt(prompt, fallback: String(localized: "Untitled Video"))
            return createProject(
                title: title,
                kind: .video,
                threadID: threadID,
                workspaceProjectID: workspaceProjectID,
                sourceMessageID: message.id,
                content: .video(doc),
                author: .agent,
                openInSidebar: autoOpen
            )
        }

        return nil
    }

    @discardableResult
    func promoteGenerationItem(
        _ item: GenerationItem,
        from message: Message
    ) throws -> CreationProject {
        guard let url = item.url else {
            throw CreationStoreError.assetNotFound(item.request.prompt)
        }
        let threadID = message.thread?.id
        let workspaceProjectID = message.thread?.project?.id
        let assetKind: CreationAssetKind = item.request.kind == .video ? .video : .image
        let modelID = item.request.kind == .video
            ? UserSettings.shared.videoGenerationModelID
            : UserSettings.shared.imageGenerationModelID
        let asset = try importAsset(
            from: url,
            kind: assetKind,
            metadata: CreationAssetMetadata(
                prompt: item.request.prompt,
                modelID: modelID.isEmpty ? nil : modelID,
                duration: item.videoDuration ?? item.request.duration.map(Double.init),
                sourceTool: "generate_media_group"
            ),
            threadID: threadID,
            workspaceProjectID: workspaceProjectID
        )

        let title = Self.titleFromPrompt(
            item.request.prompt,
            fallback: assetKind == .video ? String(localized: "Untitled Video") : String(localized: "Untitled Image")
        )
        if assetKind == .image {
            let width = Double(asset.metadata.width ?? 1024)
            let height = Double(asset.metadata.height ?? 1024)
            let layer = ImageLayer(
                name: String(localized: "Generated Image"),
                kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fill)),
                x: 0,
                y: 0,
                width: width,
                height: height
            )
            let doc = ImageDocument(
                canvas: CreationCanvas(width: width, height: height, background: .white),
                layers: [layer]
            )
            return createProject(
                title: title,
                kind: .image,
                threadID: threadID,
                workspaceProjectID: workspaceProjectID,
                content: .image(doc),
                author: .user,
                openInSidebar: true
            )
        } else {
            let width = Double(asset.metadata.width ?? 1280)
            let height = Double(asset.metadata.height ?? 720)
            let duration = max(0.5, asset.metadata.duration ?? item.videoDuration ?? 5.0)
            let scene = VideoScene(name: String(localized: "Scene 1"), notes: item.request.prompt, duration: duration)
            let clip = VideoClip(
                sceneID: scene.id,
                name: title,
                kind: .video(assetID: asset.id),
                startTime: 0,
                duration: duration
            )
            let doc = VideoDocument(
                canvas: CreationCanvas(width: width, height: height, background: .black),
                fps: 30,
                scenes: [scene],
                tracks: [
                    VideoTrack(name: "Video", kind: .video, clips: [clip]),
                    VideoTrack(name: "Overlay", kind: .overlay),
                    VideoTrack(name: "Audio", kind: .audio),
                ]
            )
            return createProject(
                title: title,
                kind: .video,
                threadID: threadID,
                workspaceProjectID: workspaceProjectID,
                content: .video(doc),
                author: .user,
                openInSidebar: true
            )
        }
    }

    @discardableResult
    func importGenerationItemAsAsset(
        _ item: GenerationItem,
        from message: Message,
        into projectID: UUID?
    ) throws -> CreationAsset {
        guard let url = item.url else {
            throw CreationStoreError.assetNotFound(item.request.prompt)
        }
        let assetKind: CreationAssetKind = item.request.kind == .video ? .video : .image
        let asset = try importAsset(
            from: url,
            kind: assetKind,
            metadata: CreationAssetMetadata(
                prompt: item.request.prompt,
                duration: item.videoDuration ?? item.request.duration.map(Double.init),
                sourceTool: "generate_media_group"
            ),
            threadID: message.thread?.id,
            workspaceProjectID: message.thread?.project?.id,
            isPinned: true
        )

        if let projectID {
            insertAsset(asset, into: projectID)
        }
        return asset
    }

    func insertAsset(_ asset: CreationAsset, into projectID: UUID) {
        updateProjectByUser(projectID, summary: String(localized: "Added asset \(asset.filename)")) { project in
            switch project.content {
            case .image(var doc):
                guard asset.kind == .image else { return }
                let w = min(doc.canvas.width, Double(asset.metadata.width ?? Int(doc.canvas.width)))
                let h = min(doc.canvas.height, Double(asset.metadata.height ?? Int(doc.canvas.height)))
                let layer = ImageLayer(
                    name: asset.filename,
                    kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fit)),
                    x: (doc.canvas.width - w) * 0.5,
                    y: (doc.canvas.height - h) * 0.5,
                    width: w,
                    height: h
                )
                doc.layers.append(layer)
                project.content = .image(doc)

            case .video(var doc):
                switch asset.kind {
                case .video:
                    let dur = max(0.5, asset.metadata.duration ?? 5.0)
                    let trackIndex = doc.tracks.firstIndex(where: { $0.kind == .video }) ?? 0
                    if doc.tracks.isEmpty {
                        doc.tracks.append(VideoTrack(name: "Video", kind: .video))
                    }
                    let start = doc.tracks[trackIndex].clips.map(\.endTime).max() ?? 0
                    let scene = VideoScene(name: String(localized: "Scene \(doc.scenes.count + 1)"), duration: dur)
                    doc.scenes.append(scene)
                    doc.tracks[trackIndex].clips.append(VideoClip(
                        sceneID: scene.id,
                        name: asset.filename,
                        kind: .video(assetID: asset.id),
                        startTime: start,
                        duration: dur
                    ))
                case .image:
                    let dur = 3.0
                    let trackIndex = doc.tracks.firstIndex(where: { $0.kind == .video }) ?? 0
                    if doc.tracks.isEmpty {
                        doc.tracks.append(VideoTrack(name: "Video", kind: .video))
                    }
                    let start = doc.tracks[trackIndex].clips.map(\.endTime).max() ?? 0
                    let scene = VideoScene(name: String(localized: "Scene \(doc.scenes.count + 1)"), duration: dur)
                    doc.scenes.append(scene)
                    doc.tracks[trackIndex].clips.append(VideoClip(
                        sceneID: scene.id,
                        name: asset.filename,
                        kind: .image(assetID: asset.id),
                        startTime: start,
                        duration: dur
                    ))
                case .audio:
                    let dur = max(0.5, asset.metadata.duration ?? 5.0)
                    let audioIndex: Int
                    if let existing = doc.tracks.firstIndex(where: { $0.kind == .audio }) {
                        audioIndex = existing
                    } else {
                        doc.tracks.append(VideoTrack(name: "Audio", kind: .audio))
                        audioIndex = doc.tracks.count - 1
                    }
                    let start = doc.tracks[audioIndex].clips.map(\.endTime).max() ?? 0
                    doc.tracks[audioIndex].clips.append(VideoClip(
                        name: asset.filename,
                        kind: .audio(assetID: asset.id),
                        startTime: start,
                        duration: dur
                    ))
                }
                project.content = .video(doc)

            case .animation(var doc):
                guard asset.kind == .image else { return }
                let w = min(doc.canvas.width * 0.5, Double(asset.metadata.width ?? 360))
                let h = min(doc.canvas.height * 0.5, Double(asset.metadata.height ?? 360))
                let element = AnimationElement(
                    name: asset.filename,
                    kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fit)),
                    base: AnimationTransformState(
                        x: doc.canvas.width * 0.5,
                        y: doc.canvas.height * 0.5,
                        width: max(60, w),
                        height: max(60, h)
                    )
                )
                doc.elements.append(element)
                project.content = .animation(doc)
            }
        }
    }

    // MARK: - Persistence Internals

    private func ensureDirectories() {
        try? FileManager.default.createDirectory(at: projectsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
    }

    private func projectDirectory(for id: UUID) -> URL {
        projectsDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func projectFileURL(for id: UUID) -> URL {
        projectDirectory(for: id).appending(path: "project.json")
    }

    private func versionsDirectory(for id: UUID) -> URL {
        projectDirectory(for: id).appending(path: "versions", directoryHint: .isDirectory)
    }

    private func loadIndices() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? decoder.decode([CreationSummary].self, from: data) {
            summaries = decoded.sorted { $0.updatedAt > $1.updatedAt }
        }
        if let data = try? Data(contentsOf: assetsIndexURL),
           let decoded = try? decoder.decode([CreationAsset].self, from: data) {
            assets = decoded.sorted { $0.createdAt > $1.createdAt }
        }
    }

    private func persistIndex() {
        ensureDirectories()
        if let data = try? encoder.encode(summaries) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func persistAssetsIndex() {
        ensureDirectories()
        if let data = try? encoder.encode(assets) {
            try? data.write(to: assetsIndexURL, options: .atomic)
        }
    }

    private func upsertSummary(_ summary: CreationSummary) {
        if let idx = summaries.firstIndex(where: { $0.id == summary.id }) {
            summaries[idx] = summary
        } else {
            summaries.insert(summary, at: 0)
        }
        summaries.sort { $0.updatedAt > $1.updatedAt }
        persistIndex()
    }

    private func persistProjectNow(_ project: CreationProject) {
        let dir = projectDirectory(for: project.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(project) {
            try? data.write(to: projectFileURL(for: project.id), options: .atomic)
        }
    }

    private func flushPendingSave(for projectID: UUID) {
        autoSaveTasks.removeValue(forKey: projectID)?.cancel()
        idleSnapshotTasks.removeValue(forKey: projectID)?.cancel()
        if let current = loadedProjects[projectID] {
            persistProjectNow(current)
        }
    }

    private func scheduleAutoSave(for projectID: UUID) {
        autoSaveTasks[projectID]?.cancel()
        autoSaveTasks[projectID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let current = self.loadedProjects[projectID] else { return }
            self.persistProjectNow(current)
        }
    }

    private func scheduleIdleSnapshot(for projectID: UUID) {
        idleSnapshotTasks[projectID]?.cancel()
        idleSnapshotTasks[projectID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self, let current = self.loadedProjects[projectID] else { return }
            let records = self.versions(for: projectID)
            if records.first?.revision != current.revision {
                let note = self.pendingUserSummaries.removeValue(forKey: projectID)
                    ?? String(localized: "Edited")
                _ = self.writeSnapshot(for: current, author: .user, summary: note)
            }
        }
    }

    @discardableResult
    private func writeSnapshot(
        for project: CreationProject,
        author: CreationEditAuthor,
        summary: String
    ) -> CreationVersionRecord {
        let dir = versionsDirectory(for: project.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let id = UUID()
        let filename = String(format: "v%05d-%@.json", project.revision, id.uuidString)
        let record = CreationVersionRecord(
            id: id,
            revision: project.revision,
            createdAt: .now,
            author: author,
            summary: summary,
            filename: filename
        )
        let snapshot = CreationVersionSnapshot(record: record, project: project)
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: dir.appending(path: filename), options: .atomic)
        }
        var list = versionsByProject[project.id] ?? []
        list.insert(record, at: 0)
        versionsByProject[project.id] = list
        return record
    }

    private func loadVersionsIfNeeded(for projectID: UUID) {
        guard versionsByProject[projectID] == nil else { return }
        let dir = versionsDirectory(for: projectID)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else {
            versionsByProject[projectID] = []
            return
        }
        let records = urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> CreationVersionRecord? in
                guard let data = try? Data(contentsOf: url),
                      let snap = try? decoder.decode(CreationVersionSnapshot.self, from: data) else {
                    return nil
                }
                return snap.record
            }
            .sorted { $0.createdAt > $1.createdAt }
        versionsByProject[projectID] = records
    }

    private func pushUndoState(_ state: CreationProject, for projectID: UUID) {
        var stack = undoStacks[projectID] ?? []
        stack.append(state)
        if stack.count > maxUndoDepth {
            stack.removeFirst(stack.count - maxUndoDepth)
        }
        undoStacks[projectID] = stack
    }

    func scheduleThumbnailRefresh(for project: CreationProject) {
        let projectID = project.id
        let destination = thumbnailURL(for: projectID)
        let assetMap = assetURLMap()
        thumbnailTasks[projectID]?.cancel()
        thumbnailTasks[projectID] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let rendered = await CreationRenderer.renderThumbnail(
                project: project,
                assets: assetMap,
                maxEdge: 480
            )
            guard !Task.isCancelled, let cgImage = rendered else { return }
            let wrote = await Self.writePNG(cgImage, to: destination)
            guard !Task.isCancelled, wrote, let self else { return }
            self.thumbnailRevisions[projectID, default: 0] += 1
        }
    }

    // MARK: - Helpers

    private func defaultTitle(for kind: CreationKind) -> String {
        switch kind {
        case .image: String(localized: "Untitled Image")
        case .video: String(localized: "Untitled Video")
        case .animation: String(localized: "Untitled Animation")
        }
    }

    private func firstMediaLink(in result: CallToolResult) -> ResourceLink? {
        for block in result.content {
            if case .resourceLink(let link) = block {
                return link
            }
        }
        return nil
    }

    private nonisolated static func decodeArgument<T: Decodable>(_ value: (any Encodable)?) -> T? {
        guard let value, let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private nonisolated static func titleFromPrompt(_ prompt: String?, fallback: String) -> String {
        guard let prompt else { return fallback }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let firstLine = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        if firstLine.count <= 42 { return firstLine }
        return String(firstLine.prefix(42)) + "…"
    }

    private nonisolated static func inferAssetKind(from url: URL) -> CreationAssetKind {
        if let type = UTType(filenameExtension: url.pathExtension) {
            if type.conforms(to: .audio) { return .audio }
            if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
            if type.conforms(to: .image) { return .image }
        }
        switch url.pathExtension.lowercased() {
        case "mp4", "mov", "m4v", "webm": return .video
        case "wav", "mp3", "m4a", "aac", "flac", "ogg": return .audio
        default: return .image
        }
    }

    private nonisolated static func mimeType(for url: URL, kind: CreationAssetKind) -> String {
        if let type = UTType(filenameExtension: url.pathExtension),
           let mime = type.preferredMIMEType {
            return mime
        }
        switch kind {
        case .image: return "image/png"
        case .video: return "video/mp4"
        case .audio: return "audio/wav"
        }
    }

    private nonisolated static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func populateMediaDimensions(
        url: URL,
        kind: CreationAssetKind,
        metadata: inout CreationAssetMetadata
    ) {
        guard kind == .image,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return
        }
        if let w = props[kCGImagePropertyPixelWidth] as? Int { metadata.width = w }
        if let h = props[kCGImagePropertyPixelHeight] as? Int { metadata.height = h }
    }

    @concurrent
    private nonisolated static func loadAVMediaInfo(
        url: URL,
        kind: CreationAssetKind
    ) async -> (duration: Double?, width: Int?, height: Int?) {
        let asset = AVURLAsset(url: url)
        var durationSeconds: Double?
        if let duration = try? await asset.load(.duration), duration.isNumeric {
            let sec = CMTimeGetSeconds(duration)
            if sec.isFinite && sec > 0 { durationSeconds = sec }
        }
        var width: Int?
        var height: Int?
        if kind == .video, let tracks = try? await asset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let naturalSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let transformed = naturalSize.applying(transform)
            width = Int(abs(transformed.width))
            height = Int(abs(transformed.height))
        }
        return (durationSeconds, width, height)
    }

    @concurrent
    private nonisolated static func writePNG(_ image: CGImage, to url: URL) async -> Bool {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}

nonisolated enum CreationStoreError: LocalizedError {
    case projectNotFound(String)
    case versionNotFound(String)
    case assetNotFound(String)
    case invalidOperation(String)

    var errorDescription: String? {
        switch self {
        case .projectNotFound(let id):
            "Creation project not found: \(id)"
        case .versionNotFound(let id):
            "Version snapshot not found: \(id)"
        case .assetNotFound(let id):
            "Creation asset not found: \(id)"
        case .invalidOperation(let message):
            message
        }
    }
}
