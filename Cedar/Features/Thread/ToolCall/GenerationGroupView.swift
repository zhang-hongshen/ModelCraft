import ModelCraftKit
import SwiftUI
import UniformTypeIdentifiers

struct GenerationGroupCard: View {
    let message: Message
    let group: GenerationGroup

    @State private var isBrowsing = false
    @State private var selectionError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isBrowsing = true
            } label: {
                HStack {
                    Text(group.displayName).font(.headline)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(group.items) { item in
                    Button {
                        do {
                            try message.selectGenerationItem(item.id)
                            isBrowsing = true
                        } catch {
                            selectionError = error.localizedDescription
                        }
                    } label: {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(.quaternary)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if let url = item.url {
                                    if item.request.kind == .image {
                                        GenerationImageTile(url: url)
                                            .fileContextMenu(url)
                                    } else {
                                        FileThumbnail(url: url, frameWidth: 512)
                                            .fileContextMenu(url)
                                    }
                                } else {
                                    VStack(spacing: 8) {
                                        if item.status == .generating {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Image(systemName: item.status.symbol)
                                        }
                                        Text(item.progressDescription).font(.callout)
                                    }
                                    .multilineTextAlignment(.center)
                                    .padding(8)
                                }
                            }
                            .clipShape(.rect(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.request.prompt))
                    .accessibilityValue(Text(item.progressDescription))
                }
            }
        }
        .frame(maxWidth: 600, alignment: .leading)
        .alert("Generation Group Error", isPresented: Binding(
            get: { selectionError != nil }, set: { if !$0 { selectionError = nil } }
        )) {
            Button("OK") { selectionError = nil }
        } message: {
            Text(selectionError ?? "")
        }
        .sheet(isPresented: $isBrowsing) {
            GenerationGroupBrowser(message: message)
        }
    }
}

private struct GenerationImageTile: View {
    let url: URL
    @State private var image: NSImage?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else if unavailable {
                ContentUnavailableView("Media Unavailable", systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: url) {
            image = NSImage(contentsOf: url)
            unavailable = image == nil
        }
    }
}

private struct GenerationGroupBrowser: View {
    let message: Message

    @Environment(\.dismiss) private var dismiss
    @Environment(CreationStore.self) private var creationStore
    @Environment(GlobalStore.self) private var globalStore
    @State private var exportSelection: Set<UUID> = []
    @State private var exportFiles: [(URL, String)] = []
    @FocusState private var isItemListFocused: Bool
    @State private var isChoosingDestination = false
    @State private var isExporting = false
    @State private var editingItem: GenerationItem?
    @State private var deletingItem: GenerationItem?
    @State private var isRenaming = false
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        if let group = message.generationGroup {
            let selected = group.items.first { $0.id == group.selectedItemID }
            let completed = group.items.filter { $0.status == .completed && $0.url != nil }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(group.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Button("Rename Group", systemImage: "pencil") {
                        name = group.name
                        isRenaming = true
                    }
                    .labelStyle(.iconOnly)
                    .help("Rename Group")

                    Spacer()

                    Menu("Export", systemImage: "square.and.arrow.up") {
                        Button("Select All") { exportSelection = Set(completed.map(\.id)) }
                        Button("Clear Selection") { exportSelection.removeAll() }
                            .disabled(exportSelection.isEmpty)
                        Divider()
                        Button("Export Selected…") {
                            chooseDestination(for: completed.filter { exportSelection.contains($0.id) }, in: group)
                        }
                        .disabled(!completed.contains { exportSelection.contains($0.id) })
                        Button("Export All…") { chooseDestination(for: completed, in: group) }
                    }
                    .disabled(completed.isEmpty || isExporting)

                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(12)

                Divider()

                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let selected {
                            GenerationMediaPreview(item: selected)
                                .id(selected.id)
                                .focusable()
                                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                                    let step = press.key == .leftArrow || press.key == .upArrow ? -1 : 1
                                    moveSelection(step, in: group)
                                    return .handled
                                }
                            Divider()
                            itemControls(selected, in: group)
                        } else {
                            ContentUnavailableView("No Media", systemImage: "photo.on.rectangle.angled")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(minWidth: 400)

                    Divider()

                    itemList(group)
                        .focused($isItemListFocused)
                        .frame(width: 260)
                }
            }
            .frame(minWidth: 720, idealWidth: 880, minHeight: 460, idealHeight: 580)
            .defaultFocus($isItemListFocused, true)
            .alert("Rename Group", isPresented: $isRenaming) {
                TextField("Group Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { perform { try message.renameGenerationGroup(to: name) } }
            }
            .alert("Delete Generation?", isPresented: Binding(
                get: { deletingItem != nil },
                set: { if !$0 { deletingItem = nil } }
            ), presenting: deletingItem) { item in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    perform {
                        try message.deleteGenerationItem(item.id)
                        exportSelection.remove(item.id)
                    }
                }
            }
            .alert("Generation Group Error", isPresented: Binding(
                get: { error != nil },
                set: { if !$0 { error = nil } }
            )) {
                Button("OK") { error = nil }
            } message: {
                Text(error ?? "")
            }
            .sheet(item: $editingItem) { item in
                GenerationVariantEditor(prompt: item.request.prompt) { prompt in
                    try message.addGenerationVersion(of: item.id, prompt: prompt)
                }
            }
            .fileImporter(isPresented: $isChoosingDestination, allowedContentTypes: [.folder]) { result in
                let files = exportFiles
                exportFiles = []
                perform {
                    let directory = try result.get()
                    isExporting = true
                    Task {
                        defer { isExporting = false }
                        do {
                            try await Self.export(files, to: directory)
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    private func itemList(_ group: GenerationGroup) -> some View {
        ScrollViewReader { proxy in
            List(selection: Binding(
                get: { group.selectedItemID },
                set: { id in if let id { perform { try message.selectGenerationItem(id) } } }
            )) {
                ForEach(group.items) { item in
                    HStack(spacing: 8) {
                        GenerationThumbnail(item: item)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.request.prompt)
                                .lineLimit(2)
                            if item.status != .completed {
                                Text(item.progressDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Toggle("Select for Export", isOn: Binding(
                            get: { exportSelection.contains(item.id) },
                            set: { checked in
                                if checked {
                                    exportSelection.insert(item.id)
                                } else {
                                    exportSelection.remove(item.id)
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .help("Select for Export")
                        .disabled(item.status != .completed || item.url == nil)
                    }
                    .tag(item.id)
                    .id(item.id)
                    .contextMenu { itemActions(item, in: group) }
                }
            }
            .listStyle(.inset)
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                moveSelection(press.key == .leftArrow ? -1 : 1, in: group)
                return .handled
            }
            .onChange(of: group.selectedItemID, initial: true) {
                if let id = group.selectedItemID { proxy.scrollTo(id) }
            }
        }
    }

    private func itemControls(_ item: GenerationItem, in group: GenerationGroup) -> some View {
        HStack(spacing: 12) {
            Button("Previous", systemImage: "chevron.left") { moveSelection(-1, in: group) }
                .disabled(group.items.first?.id == item.id)
            Button("Next", systemImage: "chevron.right") { moveSelection(1, in: group) }
                .disabled(group.items.last?.id == item.id)
            Divider().frame(height: 18)
            Text(item.request.prompt)
                .lineLimit(2)
                .help(item.request.prompt)
            Spacer(minLength: 0)
            Menu("Generation Actions", systemImage: "ellipsis.circle") {
                itemActions(item, in: group)
            }
            .menuIndicator(.hidden)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(12)
    }

    @ViewBuilder
    private func itemActions(_ item: GenerationItem, in group: GenerationGroup) -> some View {
        if item.status.isPending {
            Button("Cancel Generation", systemImage: "stop.circle") {
                perform { try message.cancelGenerationItem(item.id) }
            }
        } else {
            if item.status == .failed || item.status == .cancelled {
                Button("Retry", systemImage: "arrow.clockwise") {
                    perform { try message.retryGenerationItem(item.id) }
                }
            }
            Button("Generate Again", systemImage: "arrow.triangle.2.circlepath") {
                perform { try message.addGenerationVersion(of: item.id, prompt: item.request.prompt) }
            }
        }
        Button("Create Variant…", systemImage: "square.and.pencil") { editingItem = item }

        if item.status == .completed, item.url != nil {
            Button("Edit as Creation Project", systemImage: "wand.and.stars") {
                perform {
                    _ = try creationStore.promoteGenerationItem(item, from: message)
                    dismiss()
                }
            }
            Button("Add to Creation Assets", systemImage: "photo.badge.plus") {
                perform {
                    _ = try creationStore.importGenerationItemAsAsset(
                        item,
                        from: message,
                        into: globalStore.activeCreationID
                    )
                }
            }
            Button("Export…", systemImage: "square.and.arrow.up") { chooseDestination(for: [item], in: group) }
                .disabled(isExporting)
        }

        Divider()
        Button(role: .destructive) { deletingItem = item } label: {
            Label("Delete", systemImage: "trash")
        }
    }

    private func moveSelection(_ step: Int, in group: GenerationGroup) {
        guard let index = group.items.firstIndex(where: { $0.id == group.selectedItemID }),
              group.items.indices.contains(index + step) else { return }
        perform { try message.selectGenerationItem(group.items[index + step].id) }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func chooseDestination(for items: [GenerationItem], in group: GenerationGroup) {
        let ids = Set(items.map(\.id))
        exportFiles = group.items.enumerated().compactMap { index, item in
            guard ids.contains(item.id), let url = item.url else { return nil }
            let number = String(format: "%03d", index + 1)
            let label = item.request.kind == .image ? String(localized: "Image") : String(localized: "Video")
            return (url, "\(label) \(number)")
        }
        isChoosingDestination = !exportFiles.isEmpty
    }

    // File copies stay off the main actor, including large movies.
    @concurrent
    private nonisolated static func export(_ files: [(URL, String)], to directory: URL) async throws {
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        for (index, file) in files.enumerated() {
            let (source, name) = file
            var suffix = 1
            while true {
                let stem = suffix == 1 ? name : "\(name) (\(suffix))"
                let destination = directory.appending(path: stem).appendingPathExtension(source.pathExtension)
                do {
                    try manager.copyItem(at: source, to: destination)
                    break
                } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                    suffix += 1
                } catch {
                    throw ExportFailure(exported: index, total: files.count, underlying: error)
                }
            }
        }
    }

    private nonisolated struct ExportFailure: LocalizedError {
        let exported: Int
        let total: Int
        let underlying: Error

        var errorDescription: String? {
            String(localized: "Exported \(exported) of \(total) files. \(underlying.localizedDescription)")
        }
    }
}

private struct GenerationThumbnail: View {
    let item: GenerationItem

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            if let url = item.url {
                FileThumbnail(url: url, frameWidth: 92)
                    .id(url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if item.request.kind == .video {
                    HStack(spacing: 3) {
                        Image(systemName: "play.fill")
                        if let seconds = item.videoDuration ?? item.request.duration.map(Double.init) {
                            Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                                .monospacedDigit()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(3)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 4))
                    .padding(3)
                }
            } else {
                Group {
                    if item.status == .generating {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: item.status.symbol)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 78, height: 54)
        .clipShape(.rect(cornerRadius: 6))
        .accessibilityLabel(item.request.kind == .image ? Text("Image") : Text("Video"))
    }
}

private struct GenerationMediaPreview: View {
    let item: GenerationItem

    @State private var image: NSImage?
    @State private var loadedImageURL: URL?
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.92))
            if let url = item.url {
                if item.request.kind == .video {
                    GeneratedVideoView(url: url)
                        .id(url)
                } else if let image {
                    imagePreview(image)
                } else if loadedImageURL == url {
                    ContentUnavailableView("Media Unavailable", systemImage: "photo.badge.exclamationmark")
                        .foregroundStyle(.white)
                } else {
                    ProgressView().controlSize(.small).tint(.white)
                }
            } else {
                VStack(spacing: 12) {
                    if item.status == .generating {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: item.status.symbol).font(.largeTitle)
                    }
                    Text(item.progressDescription).font(.headline)
                    if let error = item.error {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.75))
                            .textSelection(.enabled)
                    }
                }
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding()
            }
        }
        .task(id: item.url) {
            if item.request.kind == .image, let url = item.url {
                image = NSImage(contentsOf: url)
                loadedImageURL = url
            }
        }
    }

    private func imagePreview(_ image: NSImage) -> some View {
        GeometryReader { geometry in
            let fit = min(geometry.size.width / max(1, image.size.width),
                          geometry.size.height / max(1, image.size.height))
            let scale = fit * clampedZoom(zoom * magnification)
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: image.size.width * scale, height: image.size.height * scale)
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
                    .accessibilityLabel(Text(item.request.prompt))
            }
            .simultaneousGesture(MagnifyGesture()
                .updating($magnification) { value, scale, _ in scale = value.magnification }
                .onEnded { zoom = clampedZoom(zoom * $0.magnification) })
        }
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 10) {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = clampedZoom(zoom / 1.25) }
                    .disabled(zoom == 1)
                Button("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") { zoom = 1 }
                    .disabled(zoom == 1)
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = clampedZoom(zoom * 1.25) }
                    .disabled(zoom == 8)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.white)
            .padding(8)
            .background(.black.opacity(0.75), in: Capsule())
            .padding()
        }
    }

    private func clampedZoom(_ value: CGFloat) -> CGFloat { min(8, max(1, value)) }
}

private extension GenerationGroup {
    var displayName: String { name.isEmpty ? String(localized: "Generation Group") : name }
}
