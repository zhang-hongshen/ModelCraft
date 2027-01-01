//
//  CreationEditorView.swift
//  Cedar
//

import AppKit
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI
import UniformTypeIdentifiers

struct CreationEditorView: View {
    let projectID: UUID
    let thread: Thread?
    let onClose: () -> Void

    @Environment(CreationStore.self) private var creationStore
    @Environment(GlobalStore.self) private var globalStore

    @State private var showingAssets = false
    @State private var showingVersions = false
    @State private var showingExport = false
    @State private var editingTitle = false
    @State private var draftTitle = ""

    private var project: CreationProject? {
        creationStore.project(id: projectID)
    }

    var body: some View {
        if let project {
            VStack(spacing: 0) {
                header(project)
                Divider()

                if let banner = creationStore.lastAgentUpdate,
                   banner.projectID == projectID,
                   Date.now.timeIntervalSince(banner.timestamp) < 12 {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(banner.summary)
                            .font(.caption)
                            .lineLimit(1)
                        Spacer()
                        Text("v\(banner.revision)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("Dismiss", systemImage: "xmark") {
                            creationStore.lastAgentUpdate = nil
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .font(.caption2)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.tint.opacity(0.08))
                    Divider()
                }

                HStack(spacing: 0) {
                    editorBody(project)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showingAssets {
                        Divider()
                        CreationAssetsPanel(project: project, thread: thread)
                            .frame(width: 240)
                    }
                }
            }
            .sheet(isPresented: $showingExport) {
                CreationExportSheet(project: project)
            }
            .alert("Rename Project", isPresented: $editingTitle) {
                TextField("Title", text: $draftTitle)
                Button("Cancel", role: .cancel) {}
                Button("Rename") {
                    let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    creationStore.updateProjectByUser(projectID, summary: String(localized: "Renamed project")) { p in
                        p.title = trimmed
                    }
                }
            }
        } else {
            ContentUnavailableView("Project Unavailable", systemImage: "exclamationmark.triangle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ project: CreationProject) -> some View {
        HStack(spacing: 8) {
            Image(systemName: project.kind.systemImage)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            Button {
                draftTitle = project.title
                editingTitle = true
            } label: {
                HStack(spacing: 4) {
                    Text(project.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text("v\(project.revision)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help(project.title)

            Spacer(minLength: 4)

            if let fileURL = globalStore.previewURL {
                Button("File Preview", systemImage: "doc.text.magnifyingglass") {
                    globalStore.openFilePreview(fileURL)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("File Preview")
            }

            Button("Undo", systemImage: "arrow.uturn.backward") {
                creationStore.undo(projectID: projectID)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!creationStore.canUndo(projectID: projectID))
            .help("Undo")

            Button("Redo", systemImage: "arrow.uturn.forward") {
                creationStore.redo(projectID: projectID)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(!creationStore.canRedo(projectID: projectID))
            .help("Redo")

            Button("Assets", systemImage: "photo.on.rectangle") {
                showingAssets.toggle()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(showingAssets ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .help("Assets")

            Button("Version History", systemImage: "clock.arrow.circlepath") {
                showingVersions.toggle()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Version History")
            .popover(isPresented: $showingVersions, arrowEdge: .bottom) {
                CreationVersionsPopover(projectID: projectID)
            }

            Button("Export", systemImage: "square.and.arrow.up") {
                showingExport = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Export")

            Button("Close", systemImage: "xmark") {
                onClose()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func editorBody(_ project: CreationProject) -> some View {
        switch project.content {
        case .image(let doc):
            ImageCreationEditorView(projectID: project.id, document: doc)
        case .video(let doc):
            VideoCreationEditorView(projectID: project.id, document: doc)
        case .animation(let doc):
            AnimationCreationEditorView(projectID: project.id, document: doc)
        }
    }
}

// MARK: - Assets Panel

struct CreationAssetsPanel: View {
    let project: CreationProject
    let thread: Thread?

    @Environment(CreationStore.self) private var creationStore
    @Environment(GlobalStore.self) private var globalStore

    @State private var scope: AssetScope = .project
    @State private var importerPresented = false
    @State private var inspectingAsset: CreationAsset?
    @State private var importError: String?

    enum AssetScope: String, CaseIterable, Identifiable {
        case project
        case library

        var id: String { rawValue }
        var title: LocalizedStringResource {
            switch self {
            case .project: "Used"
            case .library: "All"
            }
        }
    }

    private var displayedAssets: [CreationAsset] {
        switch scope {
        case .project:
            return creationStore.assets(for: project)
        case .library:
            return creationStore.assets
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Picker("Assets", selection: $scope) {
                    ForEach(AssetScope.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button("Import Asset", systemImage: "plus") {
                    importerPresented = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Import Asset")
            }
            .padding(8)

            Divider()

            if displayedAssets.isEmpty {
                ContentUnavailableView("No Assets", systemImage: "photo.on.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(displayedAssets) { asset in
                    assetRow(asset)
                }
                .listStyle(.inset)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            for url in urls {
                if let imported = try? creationStore.importAsset(
                    from: url,
                    threadID: thread?.id,
                    workspaceProjectID: thread?.project?.id,
                    isPinned: true
                ) {
                    creationStore.insertAsset(imported, into: project.id)
                }
            }
            return true
        }
        .fileImporter(
            isPresented: $importerPresented,
            allowedContentTypes: [.image, .movie, .audio],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    do {
                        let asset = try creationStore.importAsset(
                            from: url,
                            threadID: thread?.id,
                            workspaceProjectID: thread?.project?.id,
                            isPinned: true
                        )
                        creationStore.insertAsset(asset, into: project.id)
                    } catch {
                        importError = error.localizedDescription
                    }
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
        .popover(item: $inspectingAsset) { asset in
            assetMetadataPopover(asset)
        }
        .alert("Import Failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK") { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private func assetRow(_ asset: CreationAsset) -> some View {
        HStack(spacing: 8) {
            Group {
                if let url = creationStore.assetURL(for: asset.id), asset.kind != .audio {
                    FileThumbnail(url: url, frameWidth: 72)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                        Image(systemName: asset.kind.systemImage)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 38, height: 30)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(asset.filename)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    if let w = asset.metadata.width, let h = asset.metadata.height {
                        Text("\(w)×\(h)")
                    }
                    if let dur = asset.metadata.duration {
                        Text(String(format: "%.1fs", dur))
                    }
                    if asset.metadata.prompt != nil {
                        Image(systemName: "sparkles")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            Spacer(minLength: 0)

            Button("Insert", systemImage: "plus.circle") {
                creationStore.insertAsset(asset, into: project.id)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Insert into Project")

            Button("Info", systemImage: "info.circle") {
                inspectingAsset = asset
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Asset Details")
        }
        .contextMenu {
            Button("Insert into Project", systemImage: "plus.circle") {
                creationStore.insertAsset(asset, into: project.id)
            }
            Button(asset.isPinned ? "Unpin Asset" : "Pin Asset", systemImage: asset.isPinned ? "pin.slash" : "pin") {
                creationStore.togglePinAsset(id: asset.id)
            }
            if let url = creationStore.assetURL(for: asset.id) {
                ShowInFinderButton(url: url)
            }
        }
    }

    private func assetMetadataPopover(_ asset: CreationAsset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(asset.filename)
                .font(.headline)
                .lineLimit(2)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Text("Type").foregroundStyle(.secondary)
                    Text(asset.kind.displayName)
                }
                if let model = asset.metadata.modelID {
                    GridRow {
                        Text("Model").foregroundStyle(.secondary)
                        Text(verbatim: model).textSelection(.enabled)
                    }
                }
                if let seed = asset.metadata.seed {
                    GridRow {
                        Text("Seed").foregroundStyle(.secondary)
                        Text("\(seed)").monospacedDigit().textSelection(.enabled)
                    }
                }
                if let w = asset.metadata.width, let h = asset.metadata.height {
                    GridRow {
                        Text("Dimensions").foregroundStyle(.secondary)
                        Text("\(w) × \(h)").monospacedDigit()
                    }
                }
                if let dur = asset.metadata.duration {
                    GridRow {
                        Text("Duration").foregroundStyle(.secondary)
                        Text(String(format: "%.2fs", dur)).monospacedDigit()
                    }
                }
            }
            .font(.callout)

            if let prompt = asset.metadata.prompt, !prompt.isEmpty {
                Divider()
                Text("Prompt")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(prompt)
                        .font(.callout)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)

                if let thread, let model = globalStore.selectedModel {
                    Button("Regenerate Variant with Agent", systemImage: "sparkles") {
                        let request = String(localized: "Create a new variant of asset \(asset.filename) (prompt: \"\(prompt)\") and update creation project \"\(project.title)\" (\(project.id.uuidString)).")
                        let userMsg = Message(role: .user, content: request)
                        inspectingAsset = nil
                        Task {
                            try? await globalStore.sendMessage(model: model, thread: thread, message: userMsg)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

// MARK: - Version History Popover

struct CreationVersionsPopover: View {
    let projectID: UUID

    @Environment(CreationStore.self) private var creationStore
    @State private var checkpointSummary = ""
    @State private var restoreError: String?

    private var versions: [CreationVersionRecord] {
        creationStore.versions(for: projectID)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Checkpoint name", text: $checkpointSummary)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    let note = checkpointSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = creationStore.saveVersion(
                        projectID: projectID,
                        author: .user,
                        summary: note.isEmpty ? String(localized: "Manual checkpoint") : note
                    )
                    checkpointSummary = ""
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(10)

            Divider()

            if versions.isEmpty {
                ContentUnavailableView("No Versions", systemImage: "clock")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(versions) { record in
                    HStack(spacing: 8) {
                        Image(systemName: record.author.systemImage)
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("v\(record.revision)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                Text(record.summary)
                                    .font(.callout)
                                    .lineLimit(1)
                            }
                            Text(record.createdAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        Button("Restore") {
                            do {
                                _ = try creationStore.restoreVersion(projectID: projectID, versionID: record.id)
                            } catch {
                                restoreError = error.localizedDescription
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 330, height: 340)
        .alert("Restore Failed", isPresented: Binding(
            get: { restoreError != nil },
            set: { if !$0 { restoreError = nil } }
        )) {
            Button("OK") { restoreError = nil }
        } message: {
            Text(restoreError ?? "")
        }
    }
}

// MARK: - Export Sheet

struct CreationExportSheet: View {
    let project: CreationProject

    @Environment(\.dismiss) private var dismiss
    @Environment(CreationStore.self) private var creationStore

    @State private var format: CreationExportFormat
    @State private var scale: Double = 1.0
    @State private var jpegQuality: Double = 0.9
    @State private var fps: Double = 30
    @State private var isExporting = false
    @State private var progress: Double = 0
    @State private var exportedURL: URL?
    @State private var errorMessage: String?

    init(project: CreationProject) {
        self.project = project
        _format = State(initialValue: project.kind.supportedExportFormats.first ?? .png)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Export \(project.title)", systemImage: "square.and.arrow.up")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }

            Form {
                Picker("Format", selection: $format) {
                    ForEach(project.kind.supportedExportFormats) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                if format == .png || format == .jpeg {
                    Picker("Scale", selection: $scale) {
                        Text("1×").tag(1.0)
                        Text("2×").tag(2.0)
                        Text("3×").tag(3.0)
                    }
                    .pickerStyle(.segmented)
                }

                if format == .jpeg {
                    HStack {
                        Text("Quality")
                        Slider(value: $jpegQuality, in: 0.3...1.0)
                        Text("\(Int(round(jpegQuality * 100)))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }

                if format == .mp4 || format == .gif {
                    Picker("Frame Rate", selection: $fps) {
                        if format == .gif {
                            Text("10 fps").tag(10.0)
                            Text("15 fps").tag(15.0)
                            Text("20 fps").tag(20.0)
                        } else {
                            Text("24 fps").tag(24.0)
                            Text("30 fps").tag(30.0)
                            Text("60 fps").tag(60.0)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .formStyle(.grouped)
            .onChange(of: format) { _, newFormat in
                if newFormat == .gif && fps > 20 {
                    fps = 15
                } else if newFormat == .mp4 && fps < 24 {
                    fps = 30
                }
            }

            if isExporting {
                ProgressView(value: progress)
            }

            if let exportedURL {
                HStack {
                    Label(exportedURL.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                    Spacer()
                    ShowInFinderButton(url: exportedURL)
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    chooseDestinationAndExport()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isExporting)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func chooseDestinationAndExport() {
        let panel = NSSavePanel()
        let stem = project.title
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        panel.nameFieldStringValue = "\(stem.isEmpty ? "Creation" : stem).\(format.fileExtension)"
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [utType(for: format)]

        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isExporting = true
        progress = 0
        errorMessage = nil
        exportedURL = nil

        let options = CreationExportOptions(
            format: format,
            scale: scale,
            jpegQuality: jpegQuality,
            fps: fps
        )
        let assets = creationStore.assetURLMap()
        let projectSnapshot = project

        Task {
            do {
                try await CreationExporter.export(
                    project: projectSnapshot,
                    assets: assets,
                    options: options,
                    to: destination
                ) { value in
                    Task { @MainActor in
                        progress = value
                    }
                }
                isExporting = false
                exportedURL = destination
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func utType(for format: CreationExportFormat) -> UTType {
        switch format {
        case .png: .png
        case .jpeg: .jpeg
        case .svg: .svg
        case .mp4: .mpeg4Movie
        case .gif: .gif
        }
    }
}
