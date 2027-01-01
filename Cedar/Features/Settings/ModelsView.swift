//
//  ModelsView.swift
//  Cedar
//

import ModelCraftKit
import SwiftUI
import HuggingFace

struct ModelsView: View {
    @Environment(UserSettings.self) private var userSettings

    @State private var downloadedModelIDs: Set<String> = []
    @State private var downloadingModelID: String?
    @State private var downloadProgress: Double?
    @State private var deletingModelID: String?
    @State private var modelToDelete: String?
    @State private var errorMessage: String?

    private let imageModelID = "sdxl-turbo"
    private let videoModelIDs = ["minimax-h3", "ltx-video"]

    var body: some View {
        Form {
            ModelEvolutionSettings()

            Section("Image Generation Model") {
                modelRow(
                    id: imageModelID,
                    title: "Stable Diffusion XL Turbo",
                    selectedID: userSettings.imageGenerationModelID,
                    onSelect: { userSettings.imageGenerationModelID = imageModelID }
                )
            }

            Section("Video Generation Model") {
                modelRow(
                    id: videoModelIDs[0],
                    title: "MiniMax H3",
                    selectedID: userSettings.videoGenerationModelID,
                    onSelect: { userSettings.videoGenerationModelID = videoModelIDs[0] }
                )
                modelRow(
                    id: videoModelIDs[1],
                    title: "LTX Video",
                    selectedID: userSettings.videoGenerationModelID,
                    onSelect: { userSettings.videoGenerationModelID = videoModelIDs[1] }
                )
            }
        }
        .formStyle(.grouped)
        .task { refreshDownloadedModels() }
        .confirmationDialog(
            "Delete this model? Files in the shared cache may also be used by other apps.",
            isPresented: Binding(
                get: { modelToDelete != nil },
                set: { if !$0 { modelToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Model", role: .destructive) {
                guard let modelToDelete else { return }
                deleteModel(modelToDelete)
            }
            Button("Cancel", role: .cancel) { modelToDelete = nil }
        }
        .alert("Model Operation Failed", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func modelRow(
        id: String,
        title: LocalizedStringKey,
        selectedID: String,
        onSelect: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            if downloadedModelIDs.contains(id) {
                Button(action: onSelect) {
                    HStack {
                        Image(systemName: selectedID == id ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedID == id ? Color.primary : Color.secondary)
                        Text(title)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedID == id ? .isSelected : [])

                Spacer()

                if deletingModelID == id {
                    ProgressView().controlSize(.small)
                } else {
                    Button(role: .destructive) {
                        modelToDelete = id
                    } label: {
                        Label("Delete Model", systemImage: "trash")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Delete Model")
                    .disabled(downloadingModelID != nil || deletingModelID != nil)
                }
            } else if downloadingModelID == id {
                Text(title)
                if let downloadProgress {
                    ProgressView(value: downloadProgress)
                        .frame(maxWidth: 160)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(downloadProgress.map { "\(Int($0 * 100))%" } ?? "Downloading...")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                Text(title)
                Spacer()
                Button {
                    downloadModel(id)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(downloadingModelID != nil || deletingModelID != nil)
            }
        }
    }

    private func refreshDownloadedModels() {
        var installed = Set<String>()
        if StableDiffusionConfiguration.presetSDXLTurbo.isDownloaded() {
            installed.insert(imageModelID)
        }
        if isH3Downloaded {
            installed.insert(videoModelIDs[0])
        }
        if isLTXVideoDownloaded {
            installed.insert(videoModelIDs[1])
        }
        downloadedModelIDs = installed
    }

    private var isH3Downloaded: Bool {
        let configuration = H3Configuration.presetH3BaseFL2VA
        guard let indexFile = configuration.files[.transformerWeights] else { return false }
        guard let directory = try? HubCache.default.modelDirectory(id: configuration.id) else { return false }
        return FileManager.default.fileExists(atPath: directory.appending(path: indexFile).path)
    }

    private var isLTXVideoDownloaded: Bool {
        let configuration = LTXVideoConfiguration.ltxv2BDistilled
        guard let directory = try? HubCache.default.modelDirectory(id: configuration.id) else { return false }
        return [configuration.files[.transformerWeights], configuration.files[.vaeWeights]]
            .compactMap { $0 }
            .allSatisfy { FileManager.default.fileExists(atPath: directory.appending(path: $0).path) }
    }

    private func downloadModel(_ id: String) {
        downloadingModelID = id
        downloadProgress = nil
        Task {
            do {
                let updateProgress: @Sendable (Progress) -> Void = { progress in
                    let fractionCompleted = progress.fractionCompleted
                    Task { @MainActor in
                        guard downloadingModelID == id else { return }
                        downloadProgress = fractionCompleted
                    }
                }
                switch id {
                case "sdxl-turbo":
                    try await StableDiffusionConfiguration.presetSDXLTurbo.download(
                        progressHandler: updateProgress)
                case "minimax-h3":
                    try await H3Configuration.presetH3BaseFL2VA.download(
                        progressHandler: updateProgress)
                case "ltx-video":
                    try await LTXVideoConfiguration.ltxv2BDistilled.download(
                        progressHandler: updateProgress)
                default:
                    return
                }
                downloadedModelIDs.insert(id)
            } catch {
                errorMessage = error.localizedDescription
            }
            downloadingModelID = nil
            downloadProgress = nil
        }
    }

    private func deleteModel(_ id: String) {
        let repositoryID = switch id {
        case "sdxl-turbo": StableDiffusionConfiguration.presetSDXLTurbo.id
        case "minimax-h3": H3Configuration.presetH3BaseFL2VA.id
        case "ltx-video": LTXVideoConfiguration.ltxv2BDistilled.id
        default: ""
        }
        deletingModelID = id
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try ModelService.deleteModel(hub: .default, modelID: repositoryID)
                }.value
                downloadedModelIDs.remove(id)
                if userSettings.imageGenerationModelID == id {
                    userSettings.imageGenerationModelID = ""
                }
                if userSettings.videoGenerationModelID == id {
                    userSettings.videoGenerationModelID = videoModelIDs.first {
                        downloadedModelIDs.contains($0)
                    } ?? ""
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            deletingModelID = nil
            modelToDelete = nil
        }
    }
}


private struct ModelEvolutionSettings: View {
    @Environment(LocalModelStore.self) private var store

    private let evolution = ModelEvolution.shared
    @State private var errorMessage: String?

    var body: some View {
        Section("Model Evolution") {
            Toggle("Train locally while idle", isOn: Binding(
                get: { evolution.isEnabled }, set: { evolution.setEnabled($0) }))

            if managedModels.isEmpty {
                Text("No compatible local models")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(managedModels, id: \.id) { model in
                    DisclosureGroup {
                        versionControls(for: model.id)
                    } label: {
                        if evolution.trainingModelID == model.id {
                            Label(model.id, systemImage: "gearshape.2")
                        } else {
                            Text(model.id)
                        }
                    }
                }
            }

            if let error = evolution.errorMessage {
                Text(error).foregroundStyle(.secondary)
            }
        }
        .onChange(of: store.models, initial: true) {
            evolution.refresh(models: store.models)
        }
        .alert("Model Evolution", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var managedModels: [LocalModel] {
        store.models.filter { model in
            model.supportsEvolution || evolution.histories[model.id]?.versions.isEmpty == false
        }
    }

    @ViewBuilder
    private func versionControls(for modelID: String) -> some View {
        let history = evolution.histories[modelID]
        let versions = history?.versions ?? []

        if !versions.isEmpty {
            Picker("Active Version", selection: Binding<UUID?>(
                get: { evolution.histories[modelID]?.activeID },
                set: { id in perform { try evolution.useVersion(id, for: modelID) } }
            )) {
                Text("Base Model").tag(nil as UUID?)
                ForEach(versions) { version in
                    Text(version.createdAt, format: .dateTime.year().month().day().hour().minute().second())
                        .tag(Optional(version.id))
                }
            }
        }

        if history?.isPinned == true {
            Button("Resume Automatic Updates") {
                perform { try evolution.resumeUpdates(for: modelID) }
            }
        }

        if evolution.trainingModelID == modelID {
            ProgressView("Training and evaluating")
        } else if let evaluation = history?.lastEvaluation {
            LabeledContent("Last Evaluation") {
                if evaluation.passed {
                    Text("Passed")
                } else {
                    Text("Rejected")
                }
            }
            evaluationMetrics(evaluation)
        } else {
            LabeledContent("Status") {
                if evolution.isEnabled {
                    Text("Waiting for feedback and idle time")
                } else {
                    Text("Paused")
                }
            }
        }
    }

    private func evaluationMetrics(_ evaluation: ModelEvolution.Evaluation) -> some View {
        let before = evaluation.previousLoss.formatted(.number.precision(.fractionLength(3)))
        let after = evaluation.candidateLoss.formatted(.number.precision(.fractionLength(3)))
        let generalBefore = evaluation.previousGeneralLoss.formatted(.number.precision(.fractionLength(3)))
        let generalAfter = evaluation.candidateGeneralLoss.formatted(.number.precision(.fractionLength(3)))
        return Group {
            LabeledContent("Personalization Loss", value: "\(before) → \(after)")
            LabeledContent("General Capability Loss", value: "\(generalBefore) → \(generalAfter)")
            LabeledContent("Held-Out Answers", value: evaluation.heldOutCount.formatted())
        }
    }

    private func perform(_ operation: () throws -> Void) {
        do {
            try operation()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
