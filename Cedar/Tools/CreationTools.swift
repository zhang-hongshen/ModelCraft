//
//  CreationTools.swift
//  Cedar
//

import Foundation
import ImageIO
import MLXLMCommon
@preconcurrency import ModelCraftKit
import SwiftData
import UniformTypeIdentifiers

nonisolated enum CreationTools {
    static let toolNames: Set<String> = [
        "list_creations",
        "create_creation",
        "read_creation",
        "edit_creation",
        "manage_creation_assets",
        "render_creation_preview",
        "manage_creation_versions",
        "export_creation",
    ]

    static let allTools: [HostTool] = [
        listCreations,
        createCreation,
        readCreation,
        editCreation,
        manageCreationAssets,
        renderCreationPreview,
        manageCreationVersions,
        exportCreation,
    ]

    // MARK: - 1. list_creations

    private static let listCreations: HostTool = {
        let schema = Self.makeListCreations(threadID: nil).schema
        return HostTool(
            name: "list_creations",
            schema: { schema },
            isReadOnly: true,
            activity: .checkModelCraft,
            icon: "square.stack.3d.up",
            running: "Listing creation projects",
            completed: "Listed creation projects",
            failed: "Listing creation projects failed"
        ) { call, context in
            let ids = await Self.resolveContextIDs(
                toolMessageID: context.toolMessageID,
                projectID: context.projectID
            )
            let result = try await call.execute(with: Self.makeListCreations(threadID: ids.threadID))
            return (result.toolResult, false)
        }
    }()

    private static func makeListCreations(threadID: UUID?) -> Tool<ListCreationsInput, ListCreationsOutput> {
        Tool(
            name: "list_creations",
            description: "List editable creation projects (image, video, animation) in Cedar, including the currently open project in the right-hand editor sidebar and its active selection/playhead time. Read-only; use this to find a project_id before calling read_creation, edit_creation, render_creation_preview, or export_creation.",
            parameters: [
                .optional("scope", type: .string, description: "`current_thread` (default) lists projects in this conversation; `all` lists all saved creation projects.", extraProperties: ["enum": ["current_thread", "all"]]),
                .optional("kind", type: .string, description: "Optional filter by project kind.", extraProperties: ["enum": CreationKind.allCases.map(\.rawValue)]),
            ]
        ) { input in
            await MainActor.run {
                let store = CreationStore.shared
                let scope = input.scope ?? "current_thread"
                var items = scope == "all" || threadID == nil
                    ? store.summaries
                    : store.summaries.filter { $0.threadID == threadID }
                if let kind = input.kind {
                    items = items.filter { $0.kind == kind }
                }
                let activeID = GlobalStore.shared.activeCreationID
                let activeSelection = activeID.map { store.selection(for: $0) }
                return ListCreationsOutput(
                    activeProjectID: activeID?.uuidString,
                    activeSelection: activeSelection,
                    projects: items.map(CreationSummaryOutput.init)
                )
            }
        }
    }

    // MARK: - 2. create_creation

    private static let createCreation: HostTool = {
        let schema = Self.makeCreateCreation(messageID: nil, threadID: nil, workspaceProjectID: nil).schema
        return HostTool(
            name: "create_creation",
            schema: { schema },
            isReadOnly: false,
            activity: .createImage,
            icon: "wand.and.stars",
            running: "Creating an editable project",
            completed: "Created an editable project",
            failed: "Creating project failed"
        ) { call, context in
            let ids = await Self.resolveContextIDs(
                toolMessageID: context.toolMessageID,
                projectID: context.projectID
            )
            let result = try await call.execute(
                with: Self.makeCreateCreation(
                    messageID: ids.messageID,
                    threadID: ids.threadID,
                    workspaceProjectID: ids.workspaceProjectID
                )
            )
            return (result.toolResult, false)
        }
    }()

    private static func makeCreateCreation(
        messageID: UUID?,
        threadID: UUID?,
        workspaceProjectID: UUID?
    ) -> Tool<CreateCreationInput, CreationMutationOutput> {
        Tool(
            name: "create_creation",
            description: "Create a new editable creation project (`image`, `video`, or `animation`) and open it in Cedar's right-hand visual editor sidebar. Use this for building layered graphics, multi-scene videos, or 2D keyframe animations that remain editable by both the user and the assistant. Optionally seed it with an existing asset_id or local media file path. Use edit_creation next to add layers, scenes, clips, elements, or keyframes.",
            parameters: [
                .required("kind", type: .string, description: "Type of editable project to create.", extraProperties: ["enum": CreationKind.allCases.map(\.rawValue)]),
                .required("title", type: .string, description: "Short descriptive title for the project."),
                .optional("width", type: .int, description: "Canvas width in pixels. Defaults to 1024 for image, 1280 for video, 1080 for animation."),
                .optional("height", type: .int, description: "Canvas height in pixels. Defaults to 1024 for image, 720 for video, 1080 for animation."),
                .optional("background_hex", type: .string, description: "Canvas background color in `#RRGGBB` or `#RRGGBBAA` hex, or `transparent` for no fill."),
                .optional("duration", type: .double, description: "For `animation`, total timeline duration in seconds (default 4.0)."),
                .optional("fps", type: .double, description: "For `video` or `animation`, frames per second (default 30)."),
                .optional("initial_asset_id", type: .string, description: "Optional asset_id from manage_creation_assets to insert as the initial image/video content."),
                .optional("initial_file_path", type: .string, description: "Optional local file path (such as a generated image/video/audio file) to import as an independent asset and insert into the new project."),
            ]
        ) { input in
            try await MainActor.run {
                let store = CreationStore.shared
                let defaultCanvas: CreationCanvas
                switch input.kind {
                case .image:
                    defaultCanvas = CreationCanvas(width: Double(input.width ?? 1024), height: Double(input.height ?? 1024), background: .white)
                case .video:
                    defaultCanvas = CreationCanvas(width: Double(input.width ?? 1280), height: Double(input.height ?? 720), background: .black)
                case .animation:
                    defaultCanvas = CreationCanvas(width: Double(input.width ?? 1080), height: Double(input.height ?? 1080), background: .darkCanvas)
                }

                var canvas = defaultCanvas
                if let bgHex = input.backgroundHex {
                    if bgHex.lowercased() == "transparent" || bgHex.lowercased() == "none" {
                        canvas.background = nil
                    } else if let parsed = CreationColor(hex: bgHex) {
                        canvas.background = parsed
                    }
                }

                var initialAsset: CreationAsset?
                if let assetID = input.initialAssetID {
                    initialAsset = store.asset(id: assetID)
                } else if let rawPath = input.initialFilePath, !rawPath.isEmpty {
                    let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
                    initialAsset = try store.importAsset(
                        from: url,
                        threadID: threadID,
                        workspaceProjectID: workspaceProjectID
                    )
                }

                let content: CreationContent
                switch input.kind {
                case .image:
                    var layers: [ImageLayer] = []
                    if let asset = initialAsset, asset.kind == .image {
                        if input.width == nil, let w = asset.metadata.width { canvas.width = Double(w) }
                        if input.height == nil, let h = asset.metadata.height { canvas.height = Double(h) }
                        layers.append(ImageLayer(
                            name: asset.filename,
                            kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fill)),
                            x: 0, y: 0, width: canvas.width, height: canvas.height
                        ))
                    }
                    content = .image(ImageDocument(canvas: canvas, layers: layers))

                case .video:
                    var scenes: [VideoScene] = []
                    var videoClips: [VideoClip] = []
                    var audioClips: [VideoClip] = []
                    if let asset = initialAsset {
                        let dur = max(0.5, asset.metadata.duration ?? 5.0)
                        switch asset.kind {
                        case .video:
                            let scene = VideoScene(name: "Scene 1", duration: dur)
                            scenes.append(scene)
                            videoClips.append(VideoClip(sceneID: scene.id, name: asset.filename, kind: .video(assetID: asset.id), startTime: 0, duration: dur))
                        case .image:
                            let scene = VideoScene(name: "Scene 1", duration: 3.0)
                            scenes.append(scene)
                            videoClips.append(VideoClip(sceneID: scene.id, name: asset.filename, kind: .image(assetID: asset.id), startTime: 0, duration: 3.0))
                        case .audio:
                            audioClips.append(VideoClip(name: asset.filename, kind: .audio(assetID: asset.id), startTime: 0, duration: dur))
                        }
                    }
                    content = .video(VideoDocument(
                        canvas: canvas,
                        fps: input.fps ?? 30,
                        scenes: scenes,
                        tracks: [
                            VideoTrack(name: "Video", kind: .video, clips: videoClips),
                            VideoTrack(name: "Overlay", kind: .overlay),
                            VideoTrack(name: "Audio", kind: .audio, clips: audioClips),
                        ]
                    ))

                case .animation:
                    var elements: [AnimationElement] = []
                    if let asset = initialAsset, asset.kind == .image {
                        elements.append(AnimationElement(
                            name: asset.filename,
                            kind: .image(ImageLayerContent(assetID: asset.id, contentMode: .fit)),
                            base: AnimationTransformState(
                                x: canvas.width * 0.5,
                                y: canvas.height * 0.5,
                                width: canvas.width * 0.6,
                                height: canvas.height * 0.6
                            )
                        ))
                    }
                    content = .animation(AnimationDocument(
                        canvas: canvas,
                        duration: input.duration ?? 4.0,
                        fps: input.fps ?? 30,
                        isLooping: true,
                        elements: elements
                    ))
                }

                let project = store.createProject(
                    title: input.title,
                    kind: input.kind,
                    threadID: threadID,
                    workspaceProjectID: workspaceProjectID,
                    sourceMessageID: messageID,
                    content: content,
                    author: .agent,
                    openInSidebar: true
                )

                return CreationMutationOutput(
                    projectID: project.id.uuidString,
                    title: project.title,
                    kind: project.kind,
                    revision: project.revision,
                    conflictDetected: false,
                    appliedOperations: 1,
                    createdIDs: [:]
                )
            }
        }
    }

    // MARK: - 3. read_creation

    private static let readCreation = HostTool(
        Tool<ReadCreationInput, ReadCreationOutput>(
            name: "read_creation",
            description: "Read the complete editable state of a creation project, including its current revision number, canvas, layers/scenes/tracks/clips/elements/keyframes, referenced asset metadata, current user selection/playhead in the right-hand editor, and recent version history. Omit `project_id` to inspect whichever creation project is currently open in the right-hand editor sidebar.",
            parameters: [
                .optional("project_id", type: .string, description: "Creation project UUID from list_creations or create_creation. Omit to read the project currently open in the right-hand editor."),
            ]
        ) { input in
            try await MainActor.run {
                let store = CreationStore.shared
                let project = try Self.resolveProject(idString: input.projectID, store: store)
                let selection = store.selection(for: project.id)
                let assets = store.assets(for: project)
                let versions = Array(store.versions(for: project.id).prefix(20))
                return ReadCreationOutput(
                    project: project,
                    selection: selection,
                    referencedAssets: assets,
                    recentVersions: versions
                )
            }
        },
        isReadOnly: true,
        activity: .checkModelCraft,
        icon: "doc.text.magnifyingglass",
        running: "Reading creation project",
        completed: "Read creation project",
        failed: "Reading creation project failed"
    )

    // MARK: - 4. edit_creation

    private static let editCreation = HostTool(
        Tool<EditCreationInput, CreationMutationOutput>(
            name: "edit_creation",
            description: """
                Apply one or more structured edits to an editable creation project (`image`, `video`, or `animation`) and sync them immediately to the right-hand visual editor sidebar with automatic version history snapshots.
                Call `read_creation` first when modifying existing layers, clips, or elements to obtain exact IDs and the current `revision`.
                Supported `op` values:
                - Common: `rename`, `set_canvas`
                - Image: `add_layer`, `update_layer`, `delete_layer`, `reorder_layers`
                - Video: `add_scene`, `update_scene`, `delete_scene`, `add_clip`, `update_clip`, `delete_clip`, `split_clip`, `set_track`
                - Animation: `set_timeline`, `add_element`, `update_element`, `delete_element`, `set_keyframe`, `delete_keyframe`
                When adding a new layer, scene, clip, or element, you may supply `client_key` to reference its newly created UUID in the returned `created_ids` map (or in subsequent operations within the same call using `target_id` = that `client_key`).
                After visual edits, call `render_creation_preview` if you want to visually verify the rendered result.
            """,
            parameters: [
                .optional("project_id", type: .string, description: "Creation project UUID. Omit to edit the project currently open in the right-hand editor sidebar."),
                .optional("expected_revision", type: .int, description: "Last revision observed from read_creation. If the user edited concurrently, a pre-overwrite snapshot is automatically preserved."),
                .optional("summary", type: .string, description: "Short human-readable summary of this edit for the version history (e.g. 'Add headline text and adjust contrast')."),
                .required(
                    "operations",
                    type: .array(elementType: .object(properties: Self.operationParameters)),
                    description: "Ordered list of semantic edit operations to apply atomically."
                ),
            ]
        ) { input in
            try await MainActor.run {
                let store = CreationStore.shared
                let targetProject = try Self.resolveProject(idString: input.projectID, store: store)
                let summary = input.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? input.summary!
                    : "Agent edited project (\(input.operations.count) ops)"
                var createdIDs: [String: String] = [:]

                let outcome = try store.applyAgentEdit(
                    projectID: targetProject.id,
                    expectedRevision: input.expectedRevision,
                    summary: summary,
                    openInSidebar: true
                ) { project in
                    for op in input.operations {
                        try Self.apply(operation: op, to: &project, createdIDs: &createdIDs)
                    }
                }

                return CreationMutationOutput(
                    projectID: outcome.project.id.uuidString,
                    title: outcome.project.title,
                    kind: outcome.project.kind,
                    revision: outcome.project.revision,
                    conflictDetected: outcome.conflictDetected,
                    appliedOperations: input.operations.count,
                    createdIDs: createdIDs
                )
            }
        },
        isReadOnly: false,
        activity: .changeModelCraft,
        icon: "slider.horizontal.3",
        running: "Editing creation project",
        completed: "Updated creation project",
        failed: "Editing creation project failed"
    )

    private static var operationParameters: [ToolParameter] {
        [
            .required("op", type: .string, description: "Operation name.", extraProperties: [
                "enum": [
                    "rename", "set_canvas",
                    "add_layer", "update_layer", "delete_layer", "reorder_layers",
                    "add_scene", "update_scene", "delete_scene",
                    "add_clip", "update_clip", "delete_clip", "split_clip", "set_track",
                    "set_timeline", "add_element", "update_element", "delete_element",
                    "set_keyframe", "delete_keyframe",
                ]
            ]),
            .optional("client_key", type: .string, description: "Optional alias for a newly created entity so later ops in the same call can reference it via target_id."),
            .optional("target_id", type: .string, description: "UUID (or client_key) of the layer, scene, track, clip, element, or keyframe to modify or delete."),
            .optional("parent_id", type: .string, description: "Optional parent group UUID/client_key for animation elements, or scene UUID/client_key for video clips."),
            .optional("track_kind", type: .string, description: "Video track kind (`video`, `overlay`, `audio`).", extraProperties: ["enum": ["video", "overlay", "audio"]]),
            .optional("title", type: .string, description: "New project title (for `rename`) or entity name."),
            .optional("name", type: .string, description: "Layer, scene, clip, track, or element name."),
            .optional("item_kind", type: .string, description: "Sub-kind: `image`, `text`, `shape`, `group`, `video`, `audio`.", extraProperties: ["enum": ["image", "text", "shape", "group", "video", "audio"]]),
            .optional("asset_id", type: .string, description: "Independent asset_id from manage_creation_assets."),
            .optional("x", type: .double, description: "X position in canvas pixels (top-left for image layers, center for animation elements)."),
            .optional("y", type: .double, description: "Y position in canvas pixels."),
            .optional("width", type: .double, description: "Width in canvas pixels."),
            .optional("height", type: .double, description: "Height in canvas pixels."),
            .optional("scale_x", type: .double, description: "Horizontal scale factor for animation elements."),
            .optional("scale_y", type: .double, description: "Vertical scale factor for animation elements."),
            .optional("rotation", type: .double, description: "Rotation angle in degrees."),
            .optional("opacity", type: .double, description: "Opacity from 0.0 to 1.0."),
            .optional("blend_mode", type: .string, description: "Image layer blend mode.", extraProperties: ["enum": LayerBlendMode.allCases.map(\.rawValue)]),
            .optional("is_visible", type: .bool, description: "Visibility flag."),
            .optional("is_locked", type: .bool, description: "Lock flag."),
            .optional("is_muted", type: .bool, description: "Track mute flag for video tracks."),
            .optional("text", type: .string, description: "Text content for text layers/clips/elements."),
            .optional("font_name", type: .string, description: "Font name or `System`."),
            .optional("font_size", type: .double, description: "Font size in points."),
            .optional("font_weight", type: .string, description: "Font weight.", extraProperties: ["enum": LayerFontWeight.allCases.map(\.rawValue)]),
            .optional("alignment", type: .string, description: "Text alignment.", extraProperties: ["enum": TextLayerAlignment.allCases.map(\.rawValue)]),
            .optional("color_hex", type: .string, description: "Primary text or fill color in `#RRGGBB` or `#RRGGBBAA` (or `transparent`)."),
            .optional("background_hex", type: .string, description: "Background color in `#RRGGBB`, `#RRGGBBAA`, or `transparent`."),
            .optional("stroke_hex", type: .string, description: "Stroke color in `#RRGGBB`, `#RRGGBBAA`, or `transparent`."),
            .optional("stroke_width", type: .double, description: "Stroke width in pixels."),
            .optional("shape", type: .string, description: "Vector shape kind.", extraProperties: ["enum": VectorShapeKind.allCases.map(\.rawValue)]),
            .optional("corner_radius", type: .double, description: "Corner radius in pixels for rounded rectangles."),
            .optional("brightness", type: .double, description: "Image layer brightness (-1.0 to 1.0, default 0)."),
            .optional("contrast", type: .double, description: "Image layer contrast (0.0 to 2.0, default 1.0)."),
            .optional("saturation", type: .double, description: "Image layer saturation (0.0 to 2.0, default 1.0)."),
            .optional("blur", type: .double, description: "Image layer Gaussian blur radius (0 to 50)."),
            .optional("layer_ids", type: .array(elementType: .string), description: "Ordered list of all layer UUIDs (bottom to top) for `reorder_layers`."),
            .optional("start_time", type: .double, description: "Clip start time on the timeline in seconds."),
            .optional("duration", type: .double, description: "Clip, scene, or animation timeline duration in seconds."),
            .optional("source_in", type: .double, description: "Source media trim-in offset in seconds."),
            .optional("split_time", type: .double, description: "Timeline timestamp in seconds at which to split a clip (`split_clip`)."),
            .optional("volume", type: .double, description: "Audio/video clip volume multiplier (0.0 to 2.0)."),
            .optional("transition_in", type: .string, description: "Clip fade-in transition kind.", extraProperties: ["enum": VideoTransitionKind.allCases.map(\.rawValue)]),
            .optional("transition_out", type: .string, description: "Clip or scene fade-out transition kind.", extraProperties: ["enum": VideoTransitionKind.allCases.map(\.rawValue)]),
            .optional("transition_duration", type: .double, description: "Transition duration in seconds."),
            .optional("notes", type: .string, description: "Scene notes / storyboard description."),
            .optional("fps", type: .double, description: "Timeline frame rate for animation or video."),
            .optional("is_looping", type: .bool, description: "Animation looping flag."),
            .optional("time", type: .double, description: "Keyframe timestamp in seconds (for `set_keyframe`)."),
            .optional("property", type: .string, description: "Animated property name (for `set_keyframe`).", extraProperties: ["enum": AnimationProperty.allCases.map(\.rawValue)]),
            .optional("number_value", type: .double, description: "Numeric value for a numeric keyframe."),
            .optional("easing", type: .string, description: "Easing curve (`linear`, `easeIn`, `easeOut`, `easeInOut`, `spring`, or `cubicBezier`)."),
            .optional("bezier", type: .array(elementType: .double), description: "Four control point numbers `[x1, y1, x2, y2]` when `easing` is `cubicBezier`."),
        ]
    }

    // MARK: - 5. manage_creation_assets

    private static let manageCreationAssets: HostTool = {
        let schema = Self.makeManageAssets(threadID: nil, workspaceProjectID: nil).schema
        return HostTool(
            name: "manage_creation_assets",
            schema: { schema },
            isReadOnly: false,
            activity: .changeModelCraft,
            icon: "photo.on.rectangle",
            running: "Managing creation assets",
            completed: "Updated creation assets",
            failed: "Managing creation assets failed"
        ) { call, context in
            let ids = await Self.resolveContextIDs(
                toolMessageID: context.toolMessageID,
                projectID: context.projectID
            )
            let result = try await call.execute(with: Self.makeManageAssets(threadID: ids.threadID, workspaceProjectID: ids.workspaceProjectID))
            return (result.toolResult, false)
        }
    }()

    private static func makeManageAssets(
        threadID: UUID?,
        workspaceProjectID: UUID?
    ) -> Tool<ManageAssetsInput, ManageAssetsOutput> {
        Tool(
            name: "manage_creation_assets",
            description: "List independent media assets (images, videos, audio generated by models or imported from disk) or import a local file path into Cedar's creation asset store so it can be referenced by creation projects via `asset_id`.",
            parameters: [
                .required("action", type: .string, description: "`list` returns stored assets and their generation metadata; `import` copies a local file into the content-addressed asset store.", extraProperties: ["enum": ["list", "import"]]),
                .optional("kind", type: .string, description: "Optional asset kind filter (`image`, `video`, `audio`).", extraProperties: ["enum": CreationAssetKind.allCases.map(\.rawValue)]),
                .optional("file_path", type: .string, description: "Required for `import`: absolute local path of the image, video, or audio file to import."),
                .optional("prompt", type: .string, description: "Optional generation prompt metadata to attach when importing."),
                .optional("model_id", type: .string, description: "Optional model identifier metadata to attach when importing."),
                .optional("project_id", type: .string, description: "Optional creation project UUID to also insert the imported asset into immediately."),
            ]
        ) { input in
            try await MainActor.run {
                let store = CreationStore.shared
                switch input.action {
                case "list":
                    var list = store.assets
                    if let kind = input.kind {
                        list = list.filter { $0.kind == kind }
                    }
                    return ManageAssetsOutput(importedAsset: nil, assets: Array(list.prefix(60)))

                case "import":
                    guard let rawPath = input.filePath, !rawPath.isEmpty else {
                        throw CreationStoreError.invalidOperation("file_path is required when action is import.")
                    }
                    let url = URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath).standardizedFileURL
                    let asset = try store.importAsset(
                        from: url,
                        kind: input.kind,
                        metadata: CreationAssetMetadata(
                            prompt: input.prompt,
                            modelID: input.modelID,
                            sourceTool: "manage_creation_assets"
                        ),
                        threadID: threadID,
                        workspaceProjectID: workspaceProjectID,
                        isPinned: true
                    )
                    if let pid = input.projectID, let uuid = UUID(uuidString: pid) {
                        store.insertAsset(asset, into: uuid)
                    }
                    return ManageAssetsOutput(importedAsset: asset, assets: [])

                default:
                    throw CreationStoreError.invalidOperation("Unknown action: \(input.action)")
                }
            }
        }
    }

    // MARK: - 6. render_creation_preview

    private static let renderCreationPreview: HostTool = {
        let schema = Tool<RenderPreviewInput, RenderPreviewOutput>(
            name: "render_creation_preview",
            description: "Render a creation project (or a specific timestamp of a video/animation project) to a PNG image so you can visually inspect layout, text legibility, alignment, colors, and animation frames. Read-only; does not modify the project.",
            parameters: [
                .optional("project_id", type: .string, description: "Creation project UUID. Omit to render the project currently open in the right-hand editor."),
                .optional("time", type: .double, description: "Timestamp in seconds for video or animation projects (defaults to the current playhead time or 0)."),
                .optional("max_edge", type: .int, description: "Maximum pixel dimension along the longest edge (default 768)."),
            ]
        ) { _ in
            RenderPreviewOutput(projectID: "", revision: 0, time: 0, previewPath: "")
        }.schema

        return HostTool(
            name: "render_creation_preview",
            schema: { schema },
            isReadOnly: true,
            activity: .checkModelCraft,
            icon: "eye",
            running: "Rendering creation preview",
            completed: "Rendered creation preview",
            failed: "Rendering preview failed"
        ) { call, _ in
            let data = try JSONEncoder().encode(call.function.arguments)
            let input = try JSONDecoder().decode(RenderPreviewInput.self, from: data)
            let (project, assets, time) = try await MainActor.run {
                let store = CreationStore.shared
                let project = try Self.resolveProject(idString: input.projectID, store: store)
                let selTime = input.time ?? store.selection(for: project.id).playheadTime
                return (project, store.assetURLMap(), selTime)
            }

            let canvas = project.content.canvas
            let maxEdge = Double(max(128, min(1536, input.maxEdge ?? 768)))
            let scale = min(1.0, maxEdge / max(1, max(canvas.width, canvas.height)))
            guard let cgImage = await CreationRenderer.renderImage(
                project: project,
                assets: assets,
                at: time,
                scale: scale
            ) else {
                throw CreationExportError.renderFailed
            }

            let previewDir = FileManager.default.temporaryDirectory
                .appending(path: "ModelCraftCreationPreviews", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
            let previewURL = previewDir.appending(path: "\(project.id.uuidString)-v\(project.revision)-\(UUID().uuidString).png")
            guard let dest = CGImageDestinationCreateWithURL(previewURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CreationExportError.ioFailed("Could not create PNG destination")
            }
            CGImageDestinationAddImage(dest, cgImage, nil)
            guard CGImageDestinationFinalize(dest) else {
                throw CreationExportError.ioFailed("Could not write preview PNG")
            }

            let info = RenderPreviewOutput(
                projectID: project.id.uuidString,
                revision: project.revision,
                time: time,
                previewPath: previewURL.path
            )
            let infoJSON = String(data: try JSONEncoder().encode(info), encoding: .utf8) ?? "{}"
            let result = CallToolResult(content: [
                .text(TextContent(text: infoJSON)),
                .resourceLink(ResourceLink(url: previewURL, mimeType: "image/png")),
            ])
            return (result.toolResult, result.isError)
        }
    }()

    // MARK: - 7. manage_creation_versions

    private static let manageCreationVersions = HostTool(
        Tool<ManageVersionsInput, ManageVersionsOutput>(
            name: "manage_creation_versions",
            description: "Inspect version history, save a named checkpoint, or non-destructively restore a previous version of a creation project. Restoring writes the chosen snapshot as a new latest revision so no history is lost.",
            parameters: [
                .required("action", type: .string, description: "`list` shows saved versions; `save` creates a checkpoint; `restore` restores `version_id` as a new revision.", extraProperties: ["enum": ["list", "save", "restore"]]),
                .optional("project_id", type: .string, description: "Creation project UUID. Omit for the currently open project."),
                .optional("version_id", type: .string, description: "Required for `restore`: UUID of the version record from `list`."),
                .optional("summary", type: .string, description: "Optional checkpoint description when `action` is `save`."),
            ]
        ) { input in
            try await MainActor.run {
                let store = CreationStore.shared
                let project = try Self.resolveProject(idString: input.projectID, store: store)
                switch input.action {
                case "list":
                    return ManageVersionsOutput(
                        projectID: project.id.uuidString,
                        currentRevision: project.revision,
                        versions: store.versions(for: project.id)
                    )
                case "save":
                    let note = input.summary?.isEmpty == false ? input.summary! : "Agent checkpoint"
                    _ = store.saveVersion(projectID: project.id, author: .agent, summary: note)
                    return ManageVersionsOutput(
                        projectID: project.id.uuidString,
                        currentRevision: project.revision,
                        versions: store.versions(for: project.id)
                    )
                case "restore":
                    guard let vidString = input.versionID, let vid = UUID(uuidString: vidString) else {
                        throw CreationStoreError.invalidOperation("Valid version_id is required for restore.")
                    }
                    let restored = try store.restoreVersion(projectID: project.id, versionID: vid, author: .agent)
                    GlobalStore.shared.openCreation(restored.id)
                    return ManageVersionsOutput(
                        projectID: restored.id.uuidString,
                        currentRevision: restored.revision,
                        versions: store.versions(for: restored.id)
                    )
                default:
                    throw CreationStoreError.invalidOperation("Unknown action: \(input.action)")
                }
            }
        },
        isReadOnly: false,
        activity: .changeModelCraft,
        icon: "clock.arrow.circlepath",
        running: "Managing creation versions",
        completed: "Updated creation versions",
        failed: "Version operation failed"
    )

    // MARK: - 8. export_creation

    private static let exportCreation: HostTool = {
        let schema = Tool<ExportCreationInput, ExportCreationOutput>(
            name: "export_creation",
            description: "Export an editable creation project to a fixed artifact file (`png`, `jpeg`, `svg` for images; `mp4`, `gif` for videos; `mp4`, `gif`, `svg` for animations). Exporting never mutates or flattens the original editable project. Returns the exported file path.",
            parameters: [
                .optional("project_id", type: .string, description: "Creation project UUID. Omit to export the project currently open in the right-hand editor."),
                .required("format", type: .string, description: "Target fixed export format.", extraProperties: ["enum": CreationExportFormat.allCases.map(\.rawValue)]),
                .optional("output_path", type: .string, description: "Optional destination file path. Defaults to ~/Downloads/<sanitized-title>.<ext>."),
                .optional("scale", type: .double, description: "Resolution scale multiplier (e.g. 1.0 or 2.0). Defaults to 1.0."),
                .optional("quality", type: .double, description: "JPEG compression quality (0.1 to 1.0, default 0.9)."),
                .optional("fps", type: .double, description: "Frames per second for MP4 or GIF export (default 30 for MP4, 15 for GIF)."),
            ]
        ) { _ in
            ExportCreationOutput(projectID: "", format: "", outputPath: "", byteSize: 0)
        }.schema

        return HostTool(
            name: "export_creation",
            schema: { schema },
            isReadOnly: false,
            activity: .createImage,
            icon: "square.and.arrow.up",
            running: "Exporting creation project",
            completed: "Exported creation project",
            failed: "Export failed"
        ) { call, _ in
            let data = try JSONEncoder().encode(call.function.arguments)
            let input = try JSONDecoder().decode(ExportCreationInput.self, from: data)
            let (project, assets) = try await MainActor.run {
                let store = CreationStore.shared
                let project = try Self.resolveProject(idString: input.projectID, store: store)
                return (project, store.assetURLMap())
            }

            let destinationURL: URL
            if let raw = input.outputPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                destinationURL = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
            } else {
                let sanitized = project.title
                    .replacingOccurrences(of: "/", with: "-")
                    .replacingOccurrences(of: ":", with: "-")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let stem = sanitized.isEmpty ? "Creation" : sanitized
                destinationURL = URL.downloadsDirectory
                    .appending(path: "\(stem).\(input.format.fileExtension)")
            }

            let options = CreationExportOptions(
                format: input.format,
                scale: input.scale ?? 1.0,
                jpegQuality: input.quality ?? 0.9,
                fps: input.fps ?? (input.format == .gif ? 15 : 30)
            )
            try await CreationExporter.export(
                project: project,
                assets: assets,
                options: options,
                to: destinationURL
            )

            let attrs = try? FileManager.default.attributesOfItem(atPath: destinationURL.path)
            let byteSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let output = ExportCreationOutput(
                projectID: project.id.uuidString,
                format: input.format.rawValue,
                outputPath: destinationURL.path,
                byteSize: byteSize
            )
            let jsonText = String(data: try JSONEncoder().encode(output), encoding: .utf8) ?? "{}"
            let mime: String = switch input.format {
            case .png: "image/png"
            case .jpeg: "image/jpeg"
            case .svg: "image/svg+xml"
            case .mp4: "video/mp4"
            case .gif: "image/gif"
            }
            let result = CallToolResult(content: [
                .text(TextContent(text: jsonText)),
                .resourceLink(ResourceLink(url: destinationURL, mimeType: mime)),
            ])
            return (result.toolResult, result.isError)
        }
    }()

    // MARK: - Context & Mutation Helpers

    @MainActor
    private static func resolveContextIDs(
        toolMessageID: PersistentIdentifier?,
        projectID: PersistentIdentifier?
    ) -> (messageID: UUID?, threadID: UUID?, workspaceProjectID: UUID?) {
        let modelContext = ModelContainer.shared.mainContext
        var messageUUID: UUID?
        var threadUUID: UUID?
        var workspaceUUID: UUID?
        if let mid = toolMessageID,
           let message: ModelCraftKit.Message = modelContext.registeredModel(for: mid) {
            messageUUID = message.id
            threadUUID = message.thread?.id
            workspaceUUID = message.thread?.project?.id
        }
        if workspaceUUID == nil, let pid = projectID,
           let project = modelContext.model(for: pid) as? Project {
            workspaceUUID = project.id
        }
        return (messageUUID, threadUUID, workspaceUUID)
    }

    @MainActor
    private static func resolveProject(idString: String?, store: CreationStore) throws -> CreationProject {
        if let raw = idString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let uuid = UUID(uuidString: raw), let project = store.project(id: uuid) else {
                throw CreationStoreError.projectNotFound(raw)
            }
            return project
        }
        if let activeID = GlobalStore.shared.activeCreationID, let project = store.project(id: activeID) {
            return project
        }
        throw CreationStoreError.invalidOperation("No project_id provided and no creation project is currently open in the right-hand editor.")
    }

    private static func resolveUUID(_ raw: String?, createdIDs: [String: String]) -> UUID? {
        guard let raw else { return nil }
        if let mapped = createdIDs[raw] {
            return UUID(uuidString: mapped)
        }
        return UUID(uuidString: raw)
    }

    private static func parseColor(_ raw: String?) -> CreationColor? {
        guard let raw else { return nil }
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "transparent" || lowered == "none" || lowered == "clear" {
            return nil
        }
        return CreationColor(hex: raw)
    }

    private static func apply(
        operation op: CreationEditOperation,
        to project: inout CreationProject,
        createdIDs: inout [String: String]
    ) throws {
        switch op.op {
        case "rename":
            if let title = op.title ?? op.name, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                project.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            }

        case "set_canvas":
            var canvas = project.content.canvas
            if let w = op.width { canvas.width = max(16, w) }
            if let h = op.height { canvas.height = max(16, h) }
            if let bg = op.backgroundHex {
                canvas.background = parseColor(bg)
            }
            project.content.canvas = canvas

        // MARK: Image Operations
        case "add_layer":
            guard case .image(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("add_layer requires an image project.")
            }
            let itemKind = op.itemKind ?? (op.assetID != nil ? "image" : (op.text != nil ? "text" : "shape"))
            let layerKind: ImageLayerKind
            switch itemKind {
            case "image":
                guard let assetID = op.assetID else {
                    throw CreationStoreError.invalidOperation("add_layer with item_kind=image requires asset_id.")
                }
                layerKind = .image(ImageLayerContent(assetID: assetID, contentMode: .fill))
            case "text":
                layerKind = .text(TextLayerContent(
                    text: op.text ?? "Text",
                    fontName: op.fontName ?? "System",
                    fontSize: op.fontSize ?? 52,
                    fontWeight: op.fontWeight.flatMap(LayerFontWeight.init(rawValue:)) ?? .bold,
                    color: parseColor(op.colorHex) ?? .white,
                    alignment: op.alignment.flatMap(TextLayerAlignment.init(rawValue:)) ?? .center,
                    backgroundColor: parseColor(op.backgroundHex),
                    strokeColor: parseColor(op.strokeHex),
                    strokeWidth: op.strokeWidth ?? 0
                ))
            default:
                layerKind = .shape(ShapeLayerContent(
                    shape: op.shape.flatMap(VectorShapeKind.init(rawValue:)) ?? .roundedRectangle,
                    fillColor: parseColor(op.colorHex) ?? .accentBlue,
                    strokeColor: parseColor(op.strokeHex),
                    strokeWidth: op.strokeWidth ?? 0,
                    cornerRadius: op.cornerRadius ?? 16
                ))
            }

            let w = op.width ?? (itemKind == "text" ? doc.canvas.width * 0.7 : doc.canvas.width * 0.4)
            let h = op.height ?? (itemKind == "text" ? 120 : doc.canvas.height * 0.4)
            let layer = ImageLayer(
                name: op.name ?? op.title ?? itemKind.capitalized,
                kind: layerKind,
                x: op.x ?? (doc.canvas.width - w) * 0.5,
                y: op.y ?? (doc.canvas.height - h) * 0.5,
                width: w,
                height: h,
                rotation: op.rotation ?? 0,
                opacity: op.opacity ?? 1,
                blendMode: op.blendMode.flatMap(LayerBlendMode.init(rawValue:)) ?? .normal,
                isVisible: op.isVisible ?? true,
                isLocked: op.isLocked ?? false,
                adjustments: ImageAdjustments(
                    brightness: op.brightness ?? 0,
                    contrast: op.contrast ?? 1,
                    saturation: op.saturation ?? 1,
                    blur: op.blur ?? 0
                )
            )
            doc.layers.append(layer)
            if let key = op.clientKey { createdIDs[key] = layer.id.uuidString }
            project.content = .image(doc)

        case "update_layer":
            guard case .image(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("update_layer requires an image project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs),
                  let idx = doc.layers.firstIndex(where: { $0.id == id }) else {
                throw CreationStoreError.invalidOperation("Layer not found: \(op.targetID ?? "nil")")
            }
            var layer = doc.layers[idx]
            if let name = op.name ?? op.title { layer.name = name }
            if let x = op.x { layer.x = x }
            if let y = op.y { layer.y = y }
            if let w = op.width { layer.width = max(1, w) }
            if let h = op.height { layer.height = max(1, h) }
            if let rot = op.rotation { layer.rotation = rot }
            if let alpha = op.opacity { layer.opacity = min(1, max(0, alpha)) }
            if let blend = op.blendMode.flatMap(LayerBlendMode.init(rawValue:)) { layer.blendMode = blend }
            if let vis = op.isVisible { layer.isVisible = vis }
            if let lock = op.isLocked { layer.isLocked = lock }
            if let b = op.brightness { layer.adjustments.brightness = min(1, max(-1, b)) }
            if let c = op.contrast { layer.adjustments.contrast = min(2, max(0, c)) }
            if let s = op.saturation { layer.adjustments.saturation = min(2, max(0, s)) }
            if let blur = op.blur { layer.adjustments.blur = min(50, max(0, blur)) }

            switch layer.kind {
            case .image(var img):
                if let aid = op.assetID { img.assetID = aid }
                layer.kind = .image(img)
            case .text(var txt):
                if let t = op.text { txt.text = t }
                if let f = op.fontName { txt.fontName = f }
                if let fs = op.fontSize { txt.fontSize = max(6, fs) }
                if let fw = op.fontWeight.flatMap(LayerFontWeight.init(rawValue:)) { txt.fontWeight = fw }
                if let al = op.alignment.flatMap(TextLayerAlignment.init(rawValue:)) { txt.alignment = al }
                if let col = op.colorHex, let parsed = parseColor(col) { txt.color = parsed }
                if let bg = op.backgroundHex { txt.backgroundColor = parseColor(bg) }
                if let st = op.strokeHex { txt.strokeColor = parseColor(st) }
                if let sw = op.strokeWidth { txt.strokeWidth = max(0, sw) }
                layer.kind = .text(txt)
            case .shape(var shp):
                if let sk = op.shape.flatMap(VectorShapeKind.init(rawValue:)) { shp.shape = sk }
                if let col = op.colorHex { shp.fillColor = parseColor(col) }
                if let st = op.strokeHex { shp.strokeColor = parseColor(st) }
                if let sw = op.strokeWidth { shp.strokeWidth = max(0, sw) }
                if let cr = op.cornerRadius { shp.cornerRadius = max(0, cr) }
                layer.kind = .shape(shp)
            }
            doc.layers[idx] = layer
            project.content = .image(doc)

        case "delete_layer":
            guard case .image(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("delete_layer requires an image project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid layer target_id.")
            }
            doc.layers.removeAll { $0.id == id }
            project.content = .image(doc)

        case "reorder_layers":
            guard case .image(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("reorder_layers requires an image project.")
            }
            guard let ids = op.layerIDs else {
                throw CreationStoreError.invalidOperation("reorder_layers requires layer_ids.")
            }
            let byID = Dictionary(uniqueKeysWithValues: doc.layers.map { ($0.id, $0) })
            var reordered: [ImageLayer] = []
            var seen: Set<UUID> = []
            for raw in ids {
                if let uuid = resolveUUID(raw, createdIDs: createdIDs), let layer = byID[uuid], !seen.contains(uuid) {
                    reordered.append(layer)
                    seen.insert(uuid)
                }
            }
            for layer in doc.layers where !seen.contains(layer.id) {
                reordered.append(layer)
            }
            doc.layers = reordered
            project.content = .image(doc)

        // MARK: Video Operations
        case "add_scene":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("add_scene requires a video project.")
            }
            let transition = VideoTransition(
                kind: op.transitionOut.flatMap(VideoTransitionKind.init(rawValue:)) ?? .none,
                duration: op.transitionDuration ?? 0.5
            )
            let scene = VideoScene(
                name: op.name ?? op.title ?? "Scene \(doc.scenes.count + 1)",
                notes: op.notes,
                duration: op.duration ?? 5.0,
                transitionOut: transition
            )
            doc.scenes.append(scene)
            if let key = op.clientKey { createdIDs[key] = scene.id.uuidString }
            project.content = .video(doc)

        case "update_scene":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("update_scene requires a video project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs),
                  let idx = doc.scenes.firstIndex(where: { $0.id == id }) else {
                throw CreationStoreError.invalidOperation("Scene not found.")
            }
            if let name = op.name ?? op.title { doc.scenes[idx].name = name }
            if let notes = op.notes { doc.scenes[idx].notes = notes }
            if let dur = op.duration { doc.scenes[idx].duration = max(0.1, dur) }
            if let tr = op.transitionOut.flatMap(VideoTransitionKind.init(rawValue:)) {
                doc.scenes[idx].transitionOut = VideoTransition(kind: tr, duration: op.transitionDuration ?? 0.5)
            }
            project.content = .video(doc)

        case "delete_scene":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("delete_scene requires a video project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid scene target_id.")
            }
            doc.scenes.removeAll { $0.id == id }
            project.content = .video(doc)

        case "add_clip":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("add_clip requires a video project.")
            }
            let kindStr = op.itemKind ?? (op.text != nil ? "text" : "video")
            let clipKind: VideoClipKind
            let defaultTrackKind: VideoTrackKind
            switch kindStr {
            case "video":
                guard let aid = op.assetID else { throw CreationStoreError.invalidOperation("video clip requires asset_id.") }
                clipKind = .video(assetID: aid)
                defaultTrackKind = .video
            case "image":
                guard let aid = op.assetID else { throw CreationStoreError.invalidOperation("image clip requires asset_id.") }
                clipKind = .image(assetID: aid)
                defaultTrackKind = .video
            case "audio":
                guard let aid = op.assetID else { throw CreationStoreError.invalidOperation("audio clip requires asset_id.") }
                clipKind = .audio(assetID: aid)
                defaultTrackKind = .audio
            default:
                clipKind = .text(TextLayerContent(
                    text: op.text ?? "Caption",
                    fontName: op.fontName ?? "System",
                    fontSize: op.fontSize ?? 44,
                    fontWeight: op.fontWeight.flatMap(LayerFontWeight.init(rawValue:)) ?? .bold,
                    color: parseColor(op.colorHex) ?? .white,
                    alignment: op.alignment.flatMap(TextLayerAlignment.init(rawValue:)) ?? .center,
                    backgroundColor: parseColor(op.backgroundHex) ?? CreationColor(r: 0, g: 0, b: 0, a: 0.45)
                ))
                defaultTrackKind = .overlay
            }

            let targetTrackKind = op.trackKind.flatMap(VideoTrackKind.init(rawValue:)) ?? defaultTrackKind
            let trackIdx: Int
            if let existing = doc.tracks.firstIndex(where: { $0.kind == targetTrackKind }) {
                trackIdx = existing
            } else {
                doc.tracks.append(VideoTrack(name: targetTrackKind.rawValue.capitalized, kind: targetTrackKind))
                trackIdx = doc.tracks.count - 1
            }

            let defaultStart = doc.tracks[trackIdx].clips.map(\.endTime).max() ?? 0
            let clip = VideoClip(
                sceneID: resolveUUID(op.parentID, createdIDs: createdIDs),
                name: op.name ?? op.title ?? kindStr.capitalized,
                kind: clipKind,
                startTime: op.startTime ?? defaultStart,
                duration: op.duration ?? 4.0,
                sourceIn: op.sourceIn ?? 0,
                volume: op.volume ?? 1.0,
                opacity: op.opacity ?? 1.0,
                x: op.x,
                y: op.y,
                width: op.width,
                height: op.height,
                transitionIn: VideoTransition(
                    kind: op.transitionIn.flatMap(VideoTransitionKind.init(rawValue:)) ?? .none,
                    duration: op.transitionDuration ?? 0.5
                ),
                transitionOut: VideoTransition(
                    kind: op.transitionOut.flatMap(VideoTransitionKind.init(rawValue:)) ?? .none,
                    duration: op.transitionDuration ?? 0.5
                )
            )
            doc.tracks[trackIdx].clips.append(clip)
            if let key = op.clientKey { createdIDs[key] = clip.id.uuidString }
            project.content = .video(doc)

        case "update_clip":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("update_clip requires a video project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid clip target_id.")
            }
            var found = false
            for tIdx in doc.tracks.indices {
                if let cIdx = doc.tracks[tIdx].clips.firstIndex(where: { $0.id == id }) {
                    var clip = doc.tracks[tIdx].clips[cIdx]
                    if let name = op.name ?? op.title { clip.name = name }
                    if let st = op.startTime { clip.startTime = max(0, st) }
                    if let dur = op.duration { clip.duration = max(0.1, dur) }
                    if let sin = op.sourceIn { clip.sourceIn = max(0, sin) }
                    if let vol = op.volume { clip.volume = min(2, max(0, vol)) }
                    if let alpha = op.opacity { clip.opacity = min(1, max(0, alpha)) }
                    if let x = op.x { clip.x = x }
                    if let y = op.y { clip.y = y }
                    if let w = op.width { clip.width = w }
                    if let h = op.height { clip.height = h }
                    if let trIn = op.transitionIn.flatMap(VideoTransitionKind.init(rawValue:)) {
                        clip.transitionIn = VideoTransition(kind: trIn, duration: op.transitionDuration ?? 0.5)
                    }
                    if let trOut = op.transitionOut.flatMap(VideoTransitionKind.init(rawValue:)) {
                        clip.transitionOut = VideoTransition(kind: trOut, duration: op.transitionDuration ?? 0.5)
                    }
                    if case .text(var txt) = clip.kind {
                        if let t = op.text { txt.text = t }
                        if let fs = op.fontSize { txt.fontSize = max(6, fs) }
                        if let col = op.colorHex, let parsed = parseColor(col) { txt.color = parsed }
                        if let bg = op.backgroundHex { txt.backgroundColor = parseColor(bg) }
                        clip.kind = .text(txt)
                    }
                    doc.tracks[tIdx].clips[cIdx] = clip
                    found = true
                    break
                }
            }
            guard found else { throw CreationStoreError.invalidOperation("Clip not found.") }
            project.content = .video(doc)

        case "delete_clip":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("delete_clip requires a video project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid clip target_id.")
            }
            for tIdx in doc.tracks.indices {
                doc.tracks[tIdx].clips.removeAll { $0.id == id }
            }
            project.content = .video(doc)

        case "split_clip":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("split_clip requires a video project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs),
                  let splitTime = op.splitTime else {
                throw CreationStoreError.invalidOperation("split_clip requires target_id and split_time.")
            }
            for tIdx in doc.tracks.indices {
                if let cIdx = doc.tracks[tIdx].clips.firstIndex(where: { $0.id == id }) {
                    var first = doc.tracks[tIdx].clips[cIdx]
                    guard splitTime > first.startTime + 0.1, splitTime < first.endTime - 0.1 else {
                        throw CreationStoreError.invalidOperation("split_time must fall inside clip bounds.")
                    }
                    let firstDur = splitTime - first.startTime
                    let secondDur = first.duration - firstDur
                    let second = VideoClip(
                        sceneID: first.sceneID,
                        name: "\(first.name) (2)",
                        kind: first.kind,
                        startTime: splitTime,
                        duration: secondDur,
                        sourceIn: first.sourceIn + firstDur,
                        volume: first.volume,
                        opacity: first.opacity,
                        x: first.x,
                        y: first.y,
                        width: first.width,
                        height: first.height,
                        transitionIn: .none,
                        transitionOut: first.transitionOut
                    )
                    first.duration = firstDur
                    first.transitionOut = .none
                    doc.tracks[tIdx].clips[cIdx] = first
                    doc.tracks[tIdx].clips.insert(second, at: cIdx + 1)
                    if let key = op.clientKey { createdIDs[key] = second.id.uuidString }
                    break
                }
            }
            project.content = .video(doc)

        case "set_track":
            guard case .video(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("set_track requires a video project.")
            }
            let targetIdx: Int?
            if let id = resolveUUID(op.targetID, createdIDs: createdIDs) {
                targetIdx = doc.tracks.firstIndex(where: { $0.id == id })
            } else if let tk = op.trackKind.flatMap(VideoTrackKind.init(rawValue:)) {
                targetIdx = doc.tracks.firstIndex(where: { $0.kind == tk })
            } else {
                targetIdx = nil
            }
            guard let idx = targetIdx else {
                throw CreationStoreError.invalidOperation("Track not found.")
            }
            if let name = op.name { doc.tracks[idx].name = name }
            if let muted = op.isMuted { doc.tracks[idx].isMuted = muted }
            if let vis = op.isVisible { doc.tracks[idx].isVisible = vis }
            if let lock = op.isLocked { doc.tracks[idx].isLocked = lock }
            project.content = .video(doc)

        // MARK: Animation Operations
        case "set_timeline":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("set_timeline requires an animation project.")
            }
            if let dur = op.duration { doc.duration = max(0.2, dur) }
            if let fps = op.fps { doc.fps = max(1, min(60, fps)) }
            if let loop = op.isLooping { doc.isLooping = loop }
            project.content = .animation(doc)

        case "add_element":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("add_element requires an animation project.")
            }
            let itemKind = op.itemKind ?? (op.assetID != nil ? "image" : (op.text != nil ? "text" : "shape"))
            let elKind: AnimationElementKind
            var fillColor = parseColor(op.colorHex)
            let strokeColor = parseColor(op.strokeHex)
            switch itemKind {
            case "image":
                guard let aid = op.assetID else { throw CreationStoreError.invalidOperation("image element requires asset_id.") }
                elKind = .image(ImageLayerContent(assetID: aid, contentMode: .fit))
            case "text":
                let col = fillColor ?? .white
                fillColor = col
                elKind = .text(TextLayerContent(
                    text: op.text ?? "Motion",
                    fontName: op.fontName ?? "System",
                    fontSize: op.fontSize ?? 56,
                    fontWeight: op.fontWeight.flatMap(LayerFontWeight.init(rawValue:)) ?? .bold,
                    color: col,
                    alignment: op.alignment.flatMap(TextLayerAlignment.init(rawValue:)) ?? .center,
                    backgroundColor: parseColor(op.backgroundHex),
                    strokeColor: strokeColor,
                    strokeWidth: op.strokeWidth ?? 0
                ))
            case "group":
                elKind = .group
            default:
                let col = fillColor ?? .accentBlue
                fillColor = col
                elKind = .shape(ShapeLayerContent(
                    shape: op.shape.flatMap(VectorShapeKind.init(rawValue:)) ?? .roundedRectangle,
                    fillColor: col,
                    strokeColor: strokeColor,
                    strokeWidth: op.strokeWidth ?? 0,
                    cornerRadius: op.cornerRadius ?? 20
                ))
            }

            let element = AnimationElement(
                parentID: resolveUUID(op.parentID, createdIDs: createdIDs),
                name: op.name ?? op.title ?? itemKind.capitalized,
                kind: elKind,
                isVisible: op.isVisible ?? true,
                isLocked: op.isLocked ?? false,
                base: AnimationTransformState(
                    x: op.x ?? doc.canvas.width * 0.5,
                    y: op.y ?? doc.canvas.height * 0.5,
                    width: op.width ?? (itemKind == "text" ? 480 : 240),
                    height: op.height ?? (itemKind == "text" ? 120 : 240),
                    scaleX: op.scaleX ?? 1,
                    scaleY: op.scaleY ?? 1,
                    rotation: op.rotation ?? 0,
                    opacity: op.opacity ?? 1,
                    cornerRadius: op.cornerRadius ?? 20,
                    fillColor: fillColor,
                    strokeColor: strokeColor
                )
            )
            doc.elements.append(element)
            if let key = op.clientKey { createdIDs[key] = element.id.uuidString }
            project.content = .animation(doc)

        case "update_element":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("update_element requires an animation project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs),
                  let idx = doc.elements.firstIndex(where: { $0.id == id }) else {
                throw CreationStoreError.invalidOperation("Element not found.")
            }
            var el = doc.elements[idx]
            if let name = op.name ?? op.title { el.name = name }
            if let vis = op.isVisible { el.isVisible = vis }
            if let lock = op.isLocked { el.isLocked = lock }
            if let x = op.x { el.base.x = x }
            if let y = op.y { el.base.y = y }
            if let w = op.width { el.base.width = max(1, w) }
            if let h = op.height { el.base.height = max(1, h) }
            if let sx = op.scaleX { el.base.scaleX = sx }
            if let sy = op.scaleY { el.base.scaleY = sy }
            if let rot = op.rotation { el.base.rotation = rot }
            if let alpha = op.opacity { el.base.opacity = min(1, max(0, alpha)) }
            if let cr = op.cornerRadius { el.base.cornerRadius = max(0, cr) }
            if let col = op.colorHex { el.base.fillColor = parseColor(col) }
            if let st = op.strokeHex { el.base.strokeColor = parseColor(st) }

            switch el.kind {
            case .text(var txt):
                if let t = op.text { txt.text = t }
                if let fs = op.fontSize { txt.fontSize = max(6, fs) }
                if let col = op.colorHex, let parsed = parseColor(col) { txt.color = parsed }
                el.kind = .text(txt)
            case .shape(var shp):
                if let sk = op.shape.flatMap(VectorShapeKind.init(rawValue:)) { shp.shape = sk }
                if let col = op.colorHex { shp.fillColor = parseColor(col) }
                if let st = op.strokeHex { shp.strokeColor = parseColor(st) }
                if let sw = op.strokeWidth { shp.strokeWidth = max(0, sw) }
                if let cr = op.cornerRadius { shp.cornerRadius = max(0, cr) }
                el.kind = .shape(shp)
            default:
                break
            }
            doc.elements[idx] = el
            project.content = .animation(doc)

        case "delete_element":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("delete_element requires an animation project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid element target_id.")
            }
            doc.elements.removeAll { $0.id == id || $0.parentID == id }
            project.content = .animation(doc)

        case "set_keyframe":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("set_keyframe requires an animation project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs),
                  let idx = doc.elements.firstIndex(where: { $0.id == id }),
                  let propName = op.property,
                  let property = AnimationProperty(rawValue: propName),
                  let time = op.time else {
                throw CreationStoreError.invalidOperation("set_keyframe requires target_id, property, and time.")
            }

            let value: AnimationKeyframeValue
            if property.isColor {
                guard let color = parseColor(op.colorHex) else {
                    throw CreationStoreError.invalidOperation("Color keyframe requires color_hex.")
                }
                value = .color(color)
            } else {
                guard let num = op.numberValue else {
                    throw CreationStoreError.invalidOperation("Numeric keyframe requires number_value.")
                }
                value = .number(num)
            }

            let easing: AnimationEasing
            if op.easing?.lowercased() == "cubicbezier", let b = op.bezier, b.count == 4 {
                easing = .cubicBezier(x1: b[0], y1: b[1], x2: b[2], y2: b[3])
            } else if let name = op.easing {
                easing = AnimationEasing.fromName(name)
            } else {
                easing = .easeInOut
            }

            let clampedTime = max(0, min(doc.duration, time))
            if let existingIdx = doc.elements[idx].keyframes.firstIndex(where: {
                $0.property == property && abs($0.time - clampedTime) < 0.015
            }) {
                doc.elements[idx].keyframes[existingIdx].value = value
                doc.elements[idx].keyframes[existingIdx].easing = easing
                if let key = op.clientKey { createdIDs[key] = doc.elements[idx].keyframes[existingIdx].id.uuidString }
            } else {
                let kf = AnimationKeyframe(time: clampedTime, property: property, value: value, easing: easing)
                doc.elements[idx].keyframes.append(kf)
                doc.elements[idx].keyframes.sort { $0.time < $1.time }
                if let key = op.clientKey { createdIDs[key] = kf.id.uuidString }
            }
            project.content = .animation(doc)

        case "delete_keyframe":
            guard case .animation(var doc) = project.content else {
                throw CreationStoreError.invalidOperation("delete_keyframe requires an animation project.")
            }
            guard let id = resolveUUID(op.targetID, createdIDs: createdIDs) else {
                throw CreationStoreError.invalidOperation("Invalid keyframe target_id.")
            }
            for idx in doc.elements.indices {
                doc.elements[idx].keyframes.removeAll { $0.id == id }
            }
            project.content = .animation(doc)

        default:
            throw CreationStoreError.invalidOperation("Unsupported operation: \(op.op)")
        }
    }
}

// MARK: - Tool Input / Output Models

private nonisolated struct ListCreationsInput: Codable, Sendable {
    let scope: String?
    let kind: CreationKind?
}

private nonisolated struct CreationSummaryOutput: Codable, Sendable {
    let projectID: String
    let title: String
    let kind: CreationKind
    let revision: Int
    let canvasWidth: Int
    let canvasHeight: Int
    let updatedAt: Date

    init(_ summary: CreationSummary) {
        self.projectID = summary.id.uuidString
        self.title = summary.title
        self.kind = summary.kind
        self.revision = summary.revision
        self.canvasWidth = summary.canvasWidth
        self.canvasHeight = summary.canvasHeight
        self.updatedAt = summary.updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case title, kind, revision
        case canvasWidth = "canvas_width"
        case canvasHeight = "canvas_height"
        case updatedAt = "updated_at"
    }
}

private nonisolated struct ListCreationsOutput: Codable, Sendable {
    let activeProjectID: String?
    let activeSelection: CreationEditorSelection?
    let projects: [CreationSummaryOutput]

    enum CodingKeys: String, CodingKey {
        case activeProjectID = "active_project_id"
        case activeSelection = "active_selection"
        case projects
    }
}

private nonisolated struct CreateCreationInput: Codable, Sendable {
    let kind: CreationKind
    let title: String
    let width: Int?
    let height: Int?
    let backgroundHex: String?
    let duration: Double?
    let fps: Double?
    let initialAssetID: String?
    let initialFilePath: String?

    enum CodingKeys: String, CodingKey {
        case kind, title, width, height, duration, fps
        case backgroundHex = "background_hex"
        case initialAssetID = "initial_asset_id"
        case initialFilePath = "initial_file_path"
    }
}

private nonisolated struct ReadCreationInput: Codable, Sendable {
    let projectID: String?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
    }
}

private nonisolated struct ReadCreationOutput: Codable, Sendable {
    let project: CreationProject
    let selection: CreationEditorSelection
    let referencedAssets: [CreationAsset]
    let recentVersions: [CreationVersionRecord]

    enum CodingKeys: String, CodingKey {
        case project, selection
        case referencedAssets = "referenced_assets"
        case recentVersions = "recent_versions"
    }
}

private nonisolated struct CreationEditOperation: Codable, Sendable {
    let op: String
    let clientKey: String?
    let targetID: String?
    let parentID: String?
    let trackKind: String?
    let title: String?
    let name: String?
    let itemKind: String?
    let assetID: String?
    let x: Double?
    let y: Double?
    let width: Double?
    let height: Double?
    let scaleX: Double?
    let scaleY: Double?
    let rotation: Double?
    let opacity: Double?
    let blendMode: String?
    let isVisible: Bool?
    let isLocked: Bool?
    let isMuted: Bool?
    let text: String?
    let fontName: String?
    let fontSize: Double?
    let fontWeight: String?
    let alignment: String?
    let colorHex: String?
    let backgroundHex: String?
    let strokeHex: String?
    let strokeWidth: Double?
    let shape: String?
    let cornerRadius: Double?
    let brightness: Double?
    let contrast: Double?
    let saturation: Double?
    let blur: Double?
    let layerIDs: [String]?
    let startTime: Double?
    let duration: Double?
    let sourceIn: Double?
    let splitTime: Double?
    let volume: Double?
    let transitionIn: String?
    let transitionOut: String?
    let transitionDuration: Double?
    let notes: String?
    let fps: Double?
    let isLooping: Bool?
    let time: Double?
    let property: String?
    let numberValue: Double?
    let easing: String?
    let bezier: [Double]?

    enum CodingKeys: String, CodingKey {
        case op, title, name, x, y, width, height, rotation, opacity, text, alignment, shape
        case brightness, contrast, saturation, blur, duration, volume, notes, fps, time, property, easing, bezier
        case clientKey = "client_key"
        case targetID = "target_id"
        case parentID = "parent_id"
        case trackKind = "track_kind"
        case itemKind = "item_kind"
        case assetID = "asset_id"
        case scaleX = "scale_x"
        case scaleY = "scale_y"
        case blendMode = "blend_mode"
        case isVisible = "is_visible"
        case isLocked = "is_locked"
        case isMuted = "is_muted"
        case fontName = "font_name"
        case fontSize = "font_size"
        case fontWeight = "font_weight"
        case colorHex = "color_hex"
        case backgroundHex = "background_hex"
        case strokeHex = "stroke_hex"
        case strokeWidth = "stroke_width"
        case cornerRadius = "corner_radius"
        case layerIDs = "layer_ids"
        case startTime = "start_time"
        case sourceIn = "source_in"
        case splitTime = "split_time"
        case transitionIn = "transition_in"
        case transitionOut = "transition_out"
        case transitionDuration = "transition_duration"
        case isLooping = "is_looping"
        case numberValue = "number_value"
    }
}

private nonisolated struct EditCreationInput: Codable, Sendable {
    let projectID: String?
    let expectedRevision: Int?
    let summary: String?
    let operations: [CreationEditOperation]

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case expectedRevision = "expected_revision"
        case summary, operations
    }
}

private nonisolated struct CreationMutationOutput: Codable, Sendable {
    let projectID: String
    let title: String
    let kind: CreationKind
    let revision: Int
    let conflictDetected: Bool
    let appliedOperations: Int
    let createdIDs: [String: String]

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case title, kind, revision
        case conflictDetected = "conflict_detected"
        case appliedOperations = "applied_operations"
        case createdIDs = "created_ids"
    }
}

private nonisolated struct ManageAssetsInput: Codable, Sendable {
    let action: String
    let kind: CreationAssetKind?
    let filePath: String?
    let prompt: String?
    let modelID: String?
    let projectID: String?

    enum CodingKeys: String, CodingKey {
        case action, kind, prompt
        case filePath = "file_path"
        case modelID = "model_id"
        case projectID = "project_id"
    }
}

private nonisolated struct ManageAssetsOutput: Codable, Sendable {
    let importedAsset: CreationAsset?
    let assets: [CreationAsset]

    enum CodingKeys: String, CodingKey {
        case importedAsset = "imported_asset"
        case assets
    }
}

private nonisolated struct RenderPreviewInput: Codable, Sendable {
    let projectID: String?
    let time: Double?
    let maxEdge: Int?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case time
        case maxEdge = "max_edge"
    }
}

private nonisolated struct RenderPreviewOutput: Codable, Sendable {
    let projectID: String
    let revision: Int
    let time: Double
    let previewPath: String

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case revision, time
        case previewPath = "preview_path"
    }
}

private nonisolated struct ManageVersionsInput: Codable, Sendable {
    let action: String
    let projectID: String?
    let versionID: String?
    let summary: String?

    enum CodingKeys: String, CodingKey {
        case action, summary
        case projectID = "project_id"
        case versionID = "version_id"
    }
}

private nonisolated struct ManageVersionsOutput: Codable, Sendable {
    let projectID: String
    let currentRevision: Int
    let versions: [CreationVersionRecord]

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case currentRevision = "current_revision"
        case versions
    }
}

private nonisolated struct ExportCreationInput: Codable, Sendable {
    let projectID: String?
    let format: CreationExportFormat
    let outputPath: String?
    let scale: Double?
    let quality: Double?
    let fps: Double?

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case format, scale, quality, fps
        case outputPath = "output_path"
    }
}

private nonisolated struct ExportCreationOutput: Codable, Sendable {
    let projectID: String
    let format: String
    let outputPath: String
    let byteSize: Int64

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case format
        case outputPath = "output_path"
        case byteSize = "byte_size"
    }
}
