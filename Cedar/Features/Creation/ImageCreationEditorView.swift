//
//  ImageCreationEditorView.swift
//  Cedar
//

import CoreGraphics
import SwiftUI
import UniformTypeIdentifiers

struct ImageCreationEditorView: View {
    let projectID: UUID
    let document: ImageDocument

    @Environment(CreationStore.self) private var creationStore

    @State private var renderedImage: CGImage?
    @State private var zoom: CGFloat = 1.0
    @State private var dragStartPosition: CGPoint?
    @State private var imageImporterPresented = false

    private var selectedLayerID: UUID? {
        creationStore.selection(for: projectID).selectedLayerID
    }

    private var selectedLayer: ImageLayer? {
        guard let id = selectedLayerID else { return nil }
        return document.layers.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(spacing: 0) {
            canvasArea
                .frame(minHeight: 220, maxHeight: .infinity)

            Divider()

            HStack(spacing: 0) {
                layersList
                    .frame(width: 190)
                Divider()
                inspectorPanel
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 250)
        }
        .task(id: document) {
            let assets = creationStore.assetURLMap()
            let doc = document
            let cg = await Task.detached(priority: .userInitiated) {
                let longest = max(1, max(doc.canvas.width, doc.canvas.height))
                let scale = min(1.0, 1200.0 / longest)
                return CreationRenderer.renderImageDocument(doc, assets: assets, scale: scale)
            }.value
            if let cg {
                renderedImage = cg
            }
        }
        .fileImporter(
            isPresented: $imageImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first,
               let asset = try? creationStore.importAsset(from: url, kind: .image, isPinned: true) {
                creationStore.insertAsset(asset, into: projectID)
            }
        }
    }

    // MARK: - Interactive Canvas

    private var canvasArea: some View {
        GeometryReader { geo in
            let availableW = max(1, geo.size.width - 32)
            let availableH = max(1, geo.size.height - 32)
            let baseScale = min(
                availableW / max(1, document.canvas.width),
                availableH / max(1, document.canvas.height)
            )
            let displayScale = baseScale * zoom
            let displayW = document.canvas.width * displayScale
            let displayH = document.canvas.height * displayScale

            ZStack {
                Color.secondary.opacity(0.08)

                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        CheckerboardBackground()
                            .frame(width: displayW, height: displayH)

                        if let renderedImage {
                            Image(renderedImage, scale: 1, label: Text(CreationKind.image.displayName))
                                .resizable()
                                .interpolation(.high)
                                .frame(width: displayW, height: displayH)
                        }

                        if let layer = selectedLayer, layer.isVisible {
                            Rectangle()
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                .frame(
                                    width: max(4, layer.width * displayScale),
                                    height: max(4, layer.height * displayScale)
                                )
                                .rotationEffect(.degrees(layer.rotation))
                                .offset(
                                    x: layer.x * displayScale,
                                    y: layer.y * displayScale
                                )
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: displayW, height: displayH)
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                selectLayer(atCanvasPoint: CGPoint(
                                    x: value.location.x / max(0.001, displayScale),
                                    y: value.location.y / max(0.001, displayScale)
                                ))
                            }
                    )
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard let layer = selectedLayer, !layer.isLocked else { return }
                                if dragStartPosition == nil {
                                    dragStartPosition = CGPoint(x: layer.x, y: layer.y)
                                }
                                guard let start = dragStartPosition else { return }
                                let dx = value.translation.width / max(0.001, displayScale)
                                let dy = value.translation.height / max(0.001, displayScale)
                                updateLayer(layer.id, summary: String(localized: "Moved layer"), recordUndo: false) { l in
                                    l.x = round(start.x + dx)
                                    l.y = round(start.y + dy)
                                }
                            }
                            .onEnded { _ in
                                if let layer = selectedLayer, let start = dragStartPosition,
                                   (layer.x != start.x || layer.y != start.y) {
                                    let finalX = layer.x
                                    let finalY = layer.y
                                    updateLayer(layer.id, summary: String(localized: "Moved layer"), recordUndo: true) { l in
                                        l.x = finalX
                                        l.y = finalY
                                    }
                                }
                                dragStartPosition = nil
                            }
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                    .frame(
                        minWidth: geo.size.width,
                        minHeight: geo.size.height
                    )
                }
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                        zoom = max(0.25, zoom / 1.25)
                    }
                    Button("\(Int(round(zoom * 100)))%") {
                        zoom = 1.0
                    }
                    .font(.caption.monospacedDigit())
                    Button("Zoom In", systemImage: "plus.magnifyingglass") {
                        zoom = min(4.0, zoom * 1.25)
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(.regularMaterial, in: Capsule())
                .padding(10)
            }
        }
    }

    // MARK: - Layers List

    private var layersList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Layers")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Text", systemImage: "textformat") { addTextLayer() }
                    Button("Image…", systemImage: "photo") { imageImporterPresented = true }
                    Divider()
                    Button("Rectangle", systemImage: "rectangle") { addShapeLayer(.rectangle) }
                    Button("Rounded Rectangle", systemImage: "rectangle.roundedtop") { addShapeLayer(.roundedRectangle) }
                    Button("Ellipse", systemImage: "circle") { addShapeLayer(.ellipse) }
                    Button("Line", systemImage: "line.diagonal") { addShapeLayer(.line) }
                    Button("Arrow", systemImage: "arrow.right") { addShapeLayer(.arrow) }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Add Layer")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            List(selection: Binding(
                get: { selectedLayerID },
                set: { newID in
                    creationStore.updateSelection(for: projectID) { $0.selectedLayerID = newID }
                }
            )) {
                ForEach(document.layers.reversed()) { layer in
                    HStack(spacing: 6) {
                        Image(systemName: layer.kind.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(layer.name)
                            .font(.callout)
                            .lineLimit(1)
                            .opacity(layer.isVisible ? 1 : 0.45)
                        Spacer(minLength: 2)
                        Button(layer.isVisible ? "Hide" : "Show", systemImage: layer.isVisible ? "eye" : "eye.slash") {
                            updateLayer(layer.id, summary: String(localized: "Toggled visibility")) { $0.isVisible.toggle() }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .tag(layer.id)
                    .contextMenu {
                        Button("Move Up", systemImage: "arrow.up") { moveLayer(layer.id, delta: 1) }
                        Button("Move Down", systemImage: "arrow.down") { moveLayer(layer.id, delta: -1) }
                        Button(layer.isLocked ? "Unlock" : "Lock", systemImage: layer.isLocked ? "lock.open" : "lock") {
                            updateLayer(layer.id, summary: String(localized: "Toggled lock")) { $0.isLocked.toggle() }
                        }
                        Divider()
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            deleteLayer(layer.id)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Inspector

    private var inspectorPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let layer = selectedLayer {
                    layerInspector(layer)
                } else {
                    canvasInspector
                }
            }
            .padding(12)
        }
    }

    private var canvasInspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Canvas")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                numberField("W", value: document.canvas.width) { val in
                    updateDoc(summary: String(localized: "Resized canvas")) { $0.canvas.width = max(16, val) }
                }
                numberField("H", value: document.canvas.height) { val in
                    updateDoc(summary: String(localized: "Resized canvas")) { $0.canvas.height = max(16, val) }
                }
            }

            HStack {
                Toggle("Background", isOn: Binding(
                    get: { document.canvas.background != nil },
                    set: { hasBG in
                        updateDoc(summary: String(localized: "Updated background")) {
                            $0.canvas.background = hasBG ? .white : nil
                        }
                    }
                ))
                if let bg = document.canvas.background {
                    ColorPicker("", selection: CreationColorBinding.binding(
                        get: { bg },
                        set: { col in updateDoc(summary: String(localized: "Updated background")) { $0.canvas.background = col } }
                    ))
                    .labelsHidden()
                }
            }
        }
    }

    @ViewBuilder
    private func layerInspector(_ layer: ImageLayer) -> some View {
        HStack {
            TextField("Name", text: Binding(
                get: { layer.name },
                set: { name in updateLayer(layer.id, summary: String(localized: "Renamed layer")) { $0.name = name } }
            ))
            .textFieldStyle(.roundedBorder)

            Button("Move Up", systemImage: "arrow.up") { moveLayer(layer.id, delta: 1) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            Button("Move Down", systemImage: "arrow.down") { moveLayer(layer.id, delta: -1) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            Button("Delete Layer", systemImage: "trash", role: .destructive) { deleteLayer(layer.id) }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }

        HStack(spacing: 8) {
            numberField("X", value: layer.x) { val in updateLayer(layer.id) { $0.x = val } }
            numberField("Y", value: layer.y) { val in updateLayer(layer.id) { $0.y = val } }
            numberField("W", value: layer.width) { val in updateLayer(layer.id) { $0.width = max(1, val) } }
            numberField("H", value: layer.height) { val in updateLayer(layer.id) { $0.height = max(1, val) } }
        }

        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Text("Opacity").font(.caption).foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { layer.opacity },
                    set: { v in updateLayer(layer.id) { $0.opacity = v } }
                ), in: 0...1)
            }
            numberField("Rot", value: layer.rotation) { val in updateLayer(layer.id) { $0.rotation = val } }
                .frame(width: 82)
        }

        Picker("Blend", selection: Binding(
            get: { layer.blendMode },
            set: { mode in updateLayer(layer.id) { $0.blendMode = mode } }
        )) {
            ForEach(LayerBlendMode.allCases, id: \.self) { mode in
                Text(mode.rawValue.capitalized).tag(mode)
            }
        }
        .controlSize(.small)

        switch layer.kind {
        case .text(let content):
            Divider()
            TextField("Text", text: Binding(
                get: { content.text },
                set: { newText in
                    updateLayer(layer.id, summary: String(localized: "Edited text")) {
                        var copy = content; copy.text = newText; $0.kind = .text(copy)
                    }
                }
            ), axis: .vertical)
            .textFieldStyle(.roundedBorder)
            .lineLimit(1...3)

            HStack(spacing: 8) {
                numberField("Size", value: content.fontSize) { val in
                    updateLayer(layer.id) {
                        var copy = content; copy.fontSize = max(6, val); $0.kind = .text(copy)
                    }
                }
                Picker("Weight", selection: Binding(
                    get: { content.fontWeight },
                    set: { w in
                        updateLayer(layer.id) {
                            var copy = content; copy.fontWeight = w; $0.kind = .text(copy)
                        }
                    }
                )) {
                    ForEach(LayerFontWeight.allCases, id: \.self) { w in
                        Text(w.rawValue.capitalized).tag(w)
                    }
                }
                .labelsHidden()
                .controlSize(.small)

                ColorPicker("", selection: CreationColorBinding.binding(
                    get: { content.color },
                    set: { col in
                        updateLayer(layer.id) {
                            var copy = content; copy.color = col; $0.kind = .text(copy)
                        }
                    }
                ))
                .labelsHidden()
            }

            Picker("Alignment", selection: Binding(
                get: { content.alignment },
                set: { al in
                    updateLayer(layer.id) {
                        var copy = content; copy.alignment = al; $0.kind = .text(copy)
                    }
                }
            )) {
                Text("Leading").tag(TextLayerAlignment.leading)
                Text("Center").tag(TextLayerAlignment.center)
                Text("Trailing").tag(TextLayerAlignment.trailing)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

        case .shape(let content):
            Divider()
            HStack(spacing: 10) {
                ColorPicker("Fill", selection: CreationColorBinding.binding(
                    get: { content.fillColor ?? .accentBlue },
                    set: { col in
                        updateLayer(layer.id) {
                            var copy = content; copy.fillColor = col; $0.kind = .shape(copy)
                        }
                    }
                ))
                ColorPicker("Stroke", selection: CreationColorBinding.binding(
                    get: { content.strokeColor ?? .white },
                    set: { col in
                        updateLayer(layer.id) {
                            var copy = content
                            copy.strokeColor = col
                            if copy.strokeWidth == 0 { copy.strokeWidth = 3 }
                            $0.kind = .shape(copy)
                        }
                    }
                ))
                numberField("Width", value: content.strokeWidth) { val in
                    updateLayer(layer.id) {
                        var copy = content; copy.strokeWidth = max(0, val); $0.kind = .shape(copy)
                    }
                }
                .frame(width: 82)
            }
            if content.shape == .roundedRectangle {
                HStack {
                    Text("Radius").font(.caption).foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { content.cornerRadius },
                        set: { val in
                            updateLayer(layer.id) {
                                var copy = content; copy.cornerRadius = val; $0.kind = .shape(copy)
                            }
                        }
                    ), in: 0...120)
                }
            }

        case .image:
            Divider()
            adjustmentSlider("Brightness", value: layer.adjustments.brightness, range: -0.6...0.6) { v in
                updateLayer(layer.id) { $0.adjustments.brightness = v }
            }
            adjustmentSlider("Contrast", value: layer.adjustments.contrast, range: 0.2...2.0) { v in
                updateLayer(layer.id) { $0.adjustments.contrast = v }
            }
            adjustmentSlider("Saturation", value: layer.adjustments.saturation, range: 0...2.0) { v in
                updateLayer(layer.id) { $0.adjustments.saturation = v }
            }
            adjustmentSlider("Blur", value: layer.adjustments.blur, range: 0...25) { v in
                updateLayer(layer.id) { $0.adjustments.blur = v }
            }
        }
    }

    // MARK: - Controls & Mutations

    private func numberField(_ label: String, value: Double, onChange: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(label, value: Binding(get: { value }, set: onChange), format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .monospacedDigit()
        }
    }

    private func adjustmentSlider(
        _ title: LocalizedStringKey,
        value: Double,
        range: ClosedRange<Double>,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)
            Slider(value: Binding(get: { value }, set: onChange), in: range)
                .controlSize(.small)
            Text(String(format: "%.2f", value))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }

    private func selectLayer(atCanvasPoint pt: CGPoint) {
        for layer in document.layers.reversed() where layer.isVisible {
            let rect = CGRect(x: layer.x, y: layer.y, width: layer.width, height: layer.height)
            if rect.contains(pt) {
                creationStore.updateSelection(for: projectID) { $0.selectedLayerID = layer.id }
                return
            }
        }
        creationStore.updateSelection(for: projectID) { $0.selectedLayerID = nil }
    }

    private func addTextLayer() {
        let w = document.canvas.width * 0.65
        let h: Double = 110
        let layer = ImageLayer(
            name: String(localized: "Text"),
            kind: .text(TextLayerContent(text: String(localized: "Headline"), fontSize: 56, fontWeight: .bold, color: .white)),
            x: (document.canvas.width - w) * 0.5,
            y: document.canvas.height * 0.12,
            width: w,
            height: h
        )
        updateDoc(summary: String(localized: "Added text layer")) { $0.layers.append(layer) }
        creationStore.updateSelection(for: projectID) { $0.selectedLayerID = layer.id }
    }

    private func addShapeLayer(_ shape: VectorShapeKind) {
        let size = min(document.canvas.width, document.canvas.height) * 0.28
        let layer = ImageLayer(
            name: shape.rawValue.capitalized,
            kind: .shape(ShapeLayerContent(shape: shape, fillColor: .accentBlue)),
            x: (document.canvas.width - size) * 0.5,
            y: (document.canvas.height - size) * 0.5,
            width: size,
            height: shape == .line || shape == .arrow ? max(24, size * 0.2) : size
        )
        updateDoc(summary: String(localized: "Added shape layer")) { $0.layers.append(layer) }
        creationStore.updateSelection(for: projectID) { $0.selectedLayerID = layer.id }
    }

    private func moveLayer(_ id: UUID, delta: Int) {
        updateDoc(summary: String(localized: "Reordered layers")) { doc in
            guard let idx = doc.layers.firstIndex(where: { $0.id == id }) else { return }
            let target = idx + delta
            guard doc.layers.indices.contains(target) else { return }
            let item = doc.layers.remove(at: idx)
            doc.layers.insert(item, at: target)
        }
    }

    private func deleteLayer(_ id: UUID) {
        updateDoc(summary: String(localized: "Deleted layer")) { doc in
            doc.layers.removeAll { $0.id == id }
        }
        if selectedLayerID == id {
            creationStore.updateSelection(for: projectID) { $0.selectedLayerID = nil }
        }
    }

    private func updateDoc(
        summary: String,
        recordUndo: Bool = true,
        mutate: (inout ImageDocument) -> Void
    ) {
        creationStore.updateProjectByUser(projectID, summary: summary, recordUndo: recordUndo) { project in
            guard case .image(var doc) = project.content else { return }
            mutate(&doc)
            project.content = .image(doc)
        }
    }

    private func updateLayer(
        _ id: UUID,
        summary: String = String(localized: "Edited layer"),
        recordUndo: Bool = true,
        mutate: (inout ImageLayer) -> Void
    ) {
        updateDoc(summary: summary, recordUndo: recordUndo) { doc in
            guard let idx = doc.layers.firstIndex(where: { $0.id == id }) else { return }
            mutate(&doc.layers[idx])
        }
    }
}

struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 12
            let cols = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for r in 0..<rows {
                for c in 0..<cols where (r + c).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(c) * tile, y: CGFloat(r) * tile, width: tile, height: tile)
                    context.fill(Path(rect), with: .color(.secondary.opacity(0.14)))
                }
            }
        }
        .background(.background)
    }
}
