//
//  CreationUIComponents.swift
//  Cedar
//

import AppKit
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Live Thumbnail View

struct CreationThumbnailView: View {
    let projectID: UUID
    let kind: CreationKind

    @Environment(CreationStore.self) private var creationStore
    @State private var image: NSImage?

    private var thumbnailRevision: Int {
        creationStore.thumbnailRevisions[projectID] ?? 0
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: kind.systemImage)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .task(id: "\(projectID.uuidString)-\(thumbnailRevision)") {
            let url = creationStore.thumbnailURL(for: projectID)
            if FileManager.default.fileExists(atPath: url.path) {
                image = NSImage(contentsOf: url)
            } else if let project = creationStore.project(id: projectID) {
                creationStore.scheduleThumbnailRefresh(for: project)
            }
        }
    }
}

// MARK: - Chat Inline Project Card

struct CreationProjectCardView: View {
    let projectID: UUID
    var fallbackAspectRatio: CGFloat = 1.0

    @Environment(CreationStore.self) private var creationStore
    @Environment(GlobalStore.self) private var globalStore
    @State private var showingExport = false

    private var summary: CreationSummary? {
        creationStore.summaries.first(where: { $0.id == projectID })
    }

    private var isOpen: Bool {
        globalStore.activeCreationID == projectID && globalStore.isRightSidebarPresented
    }

    var body: some View {
        if let summary {
            let ratio = max(0.45, min(2.2, CGFloat(summary.canvasWidth) / CGFloat(max(1, summary.canvasHeight))))
            Button {
                globalStore.openCreation(projectID)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    CreationThumbnailView(projectID: projectID, kind: summary.kind)
                        .aspectRatio(ratio, contentMode: .fit)
                        .frame(maxWidth: 360, maxHeight: 300)
                        .clipped()

                    Divider()

                    HStack(spacing: 8) {
                        Image(systemName: summary.kind.systemImage)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(summary.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text("v\(summary.revision)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.surface)
                }
                .frame(maxWidth: 360)
                .clipShape(RoundedRectangle())
                .overlay {
                    RoundedRectangle()
                        .strokeBorder(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isOpen ? 1.5 : 1)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("\(summary.title), \(summary.kind.displayName)"))
            .contextMenu {
                Button("Open in Editor", systemImage: "sidebar.right") {
                    globalStore.openCreation(projectID)
                }
                Button("Export…", systemImage: "square.and.arrow.up") {
                    showingExport = true
                }
                Divider()
                Button("Delete Project", systemImage: "trash", role: .destructive) {
                    creationStore.deleteProject(id: projectID)
                }
            }
            .sheet(isPresented: $showingExport) {
                if let project = creationStore.project(id: projectID) {
                    CreationExportSheet(project: project)
                }
            }
        }
    }
}

// MARK: - Top-Right Creations List Popover

struct ThreadCreationsPopover: View {
    let thread: Thread?
    let workspaceProject: Project?
    let onDismiss: () -> Void

    @Environment(CreationStore.self) private var creationStore
    @Environment(GlobalStore.self) private var globalStore

    private var threadItems: [CreationSummary] {
        guard let thread else { return [] }
        return creationStore.threadProjects(for: thread.id)
    }

    private var otherItems: [CreationSummary] {
        let threadID = thread?.id
        let projectID = workspaceProject?.id
        return creationStore.summaries.filter { item in
            if let threadID, item.threadID == threadID { return false }
            if let projectID { return item.workspaceProjectID == projectID }
            return item.threadID == nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Creations")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach(CreationKind.allCases) { kind in
                        Button {
                            _ = creationStore.createProject(
                                title: "",
                                kind: kind,
                                threadID: thread?.id,
                                workspaceProjectID: workspaceProject?.id,
                                openInSidebar: true
                            )
                            onDismiss()
                        } label: {
                            Label(kind.displayName, systemImage: kind.systemImage)
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("New Creation")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            if threadItems.isEmpty && otherItems.isEmpty {
                ContentUnavailableView("No Creations", systemImage: "square.stack.3d.up")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    if !threadItems.isEmpty {
                        Section("This Chat") {
                            ForEach(threadItems) { item in
                                creationRow(item)
                            }
                        }
                    }
                    if !otherItems.isEmpty {
                        Section(workspaceProject != nil ? "Project" : "Standalone") {
                            ForEach(otherItems) { item in
                                creationRow(item)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 300, height: 340)
    }

    private func creationRow(_ item: CreationSummary) -> some View {
        let isActive = globalStore.activeCreationID == item.id && globalStore.isRightSidebarPresented
        return Button {
            globalStore.openCreation(item.id)
            onDismiss()
        } label: {
            HStack(spacing: 10) {
                CreationThumbnailView(projectID: item.id, kind: item.kind)
                    .frame(width: 42, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(.quaternary)
                    }

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .lineLimit(1)
                        .fontWeight(isActive ? .semibold : .regular)
                    HStack(spacing: 6) {
                        Text(item.kind.displayName)
                        Text("v\(item.revision)")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open", systemImage: "sidebar.right") {
                globalStore.openCreation(item.id)
                onDismiss()
            }
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive) {
                creationStore.deleteProject(id: item.id)
            }
        }
    }
}

// MARK: - Unified Right Sidebar (Creation Editor + File Preview)

struct RightSidebarView: View {
    let thread: Thread?

    @Environment(GlobalStore.self) private var globalStore
    @Environment(CreationStore.self) private var creationStore

    var body: some View {
        VStack(spacing: 0) {
            switch globalStore.rightSidebarContent {
            case .creation(let projectID):
                CreationEditorView(
                    projectID: projectID,
                    thread: thread,
                    onClose: { globalStore.closeRightSidebar() }
                )
            case .file(let url):
                VStack(spacing: 0) {
                    HStack {
                        if let activeCreation = globalStore.lastCreationID,
                           let summary = creationStore.summaries.first(where: { $0.id == activeCreation }) {
                            Button {
                                globalStore.openCreation(activeCreation)
                            } label: {
                                Label(summary.title, systemImage: summary.kind.systemImage)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.borderless)
                        }
                        Spacer()
                        Button("Close Sidebar", systemImage: "xmark") {
                            globalStore.closeRightSidebar()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .help("Close Sidebar")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider()
                    FileInspectorView(url: url)
                }
            case nil:
                VStack(spacing: 0) {
                    HStack {
                        Text("Editor")
                            .font(.headline)
                        Spacer()
                        Button("Close Sidebar", systemImage: "xmark") {
                            globalStore.closeRightSidebar()
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    Divider()
                    ContentUnavailableView("No Project Open", systemImage: "square.stack.3d.up")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(.background)
    }
}

// MARK: - Right Sidebar Resize Handle

struct RightSidebarResizeDivider: View {
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    @Binding var dragStartWidth: CGFloat?
    @Binding var sidebarWidth: CGFloat

    @State private var isHovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isHovering ? Color.accentColor.opacity(0.35) : Color.clear)
                .frame(width: 5)
            Divider()
        }
        .frame(width: 5)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize)
        .onHover { isHovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = currentWidth
                    }
                    let base = dragStartWidth ?? currentWidth
                    let proposed = base - value.translation.width
                    sidebarWidth = min(maxWidth, max(minWidth, proposed))
                }
                .onEnded { _ in
                    dragStartWidth = nil
                }
        )
    }
}

// MARK: - Color Picker Helper

struct CreationColorBinding {
    static func binding(
        get: @escaping () -> CreationColor,
        set: @escaping (CreationColor) -> Void
    ) -> Binding<Color> {
        Binding(
            get: { get().swiftUIColor },
            set: { newColor in
                let nsColor = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor.white
                set(CreationColor(
                    r: Double(nsColor.redComponent),
                    g: Double(nsColor.greenComponent),
                    b: Double(nsColor.blueComponent),
                    a: Double(nsColor.alphaComponent)
                ))
            }
        )
    }
}
