//
//  AnimationCreationEditorView.swift
//  Cedar
//

import CoreGraphics
import SwiftUI

struct AnimationCreationEditorView: View {
    let projectID: UUID
    let document: AnimationDocument

    @Environment(CreationStore.self) private var creationStore

    @State private var playhead: Double = 0
    @State private var isPlaying = false
    @State private var renderedFrame: CGImage?
    @State private var playbackTask: Task<Void, Never>?
    @State private var dragOrigin: CGPoint?
    @State private var selectedEasingPreset: EasingPreset = .easeInOut

    private enum EasingPreset: String, CaseIterable, Identifiable {
        case linear
        case easeIn
        case easeOut
        case easeInOut
        case spring

        var id: String { rawValue }

        var easing: AnimationEasing {
            switch self {
            case .linear: .linear
            case .easeIn: .easeIn
            case .easeOut: .easeOut
            case .easeInOut: .easeInOut
            case .spring: .spring
            }
        }

        var title: String { easing.displayName }
    }

    private var selectedElementID: UUID? {
        creationStore.selection(for: projectID).selectedElementID
    }

    private var selectedElement: AnimationElement? {
        guard let id = selectedElementID else { return nil }
        return document.elements.first(where: { $0.id == id })
    }

    var body: some View {
        VStack(spacing: 0) {
            stageCanvas
                .frame(minHeight: 200, maxHeight: .infinity)

            transportBar
            Divider()

            keyframeTimeline
                .frame(height: 120)

            Divider()

            HStack(spacing: 0) {
                elementsList
                    .frame(width: 175)
                Divider()
                propertyInspector
                    .frame(maxWidth: .infinity)
            }
            .frame(height: 220)
        }
        .onAppear {
            playhead = min(document.duration, creationStore.selection(for: projectID).playheadTime)
        }
        .onDisappear {
            stopPlayback()
        }
        .task(id: "\(document.hashValue)-\(Int(round(playhead * 60)))") {
            renderCurrentFrame()
        }
    }

    // MARK: - Stage Canvas

    private var stageCanvas: some View {
        GeometryReader { geo in
            let availW = max(1, geo.size.width - 24)
            let availH = max(1, geo.size.height - 24)
            let scale = min(
                availW / max(1, document.canvas.width),
                availH / max(1, document.canvas.height)
            )
            let w = document.canvas.width * scale
            let h = document.canvas.height * scale

            ZStack {
                Color.secondary.opacity(0.08)

                ZStack(alignment: .topLeading) {
                    if let renderedFrame {
                        Image(renderedFrame, scale: 1, label: Text(CreationKind.animation.displayName))
                            .resizable()
                            .frame(width: w, height: h)
                    } else {
                        Rectangle().fill(.black.opacity(0.85))
                            .frame(width: w, height: h)
                    }

                    if let el = selectedElement, el.isVisible {
                        let state = CreationRenderer.evaluateElement(el, at: playhead)
                        Rectangle()
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .frame(
                                width: max(8, state.width * state.scaleX * scale),
                                height: max(8, state.height * state.scaleY * scale)
                            )
                            .rotationEffect(.degrees(state.rotation))
                            .position(x: state.x * scale, y: state.y * scale)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: w, height: h)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture().onEnded { value in
                        let canvasPt = CGPoint(x: value.location.x / max(0.001, scale), y: value.location.y / max(0.001, scale))
                        selectElement(at: canvasPt)
                    }
                )
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard let el = selectedElement, !el.isLocked else { return }
                            let current = CreationRenderer.evaluateElement(el, at: playhead)
                            if dragOrigin == nil {
                                dragOrigin = CGPoint(x: current.x, y: current.y)
                            }
                            guard let origin = dragOrigin else { return }
                            let nx = round(origin.x + value.translation.width / max(0.001, scale))
                            let ny = round(origin.y + value.translation.height / max(0.001, scale))
                            setEvaluatedNumber(elementID: el.id, property: .x, value: nx, recordUndo: false)
                            setEvaluatedNumber(elementID: el.id, property: .y, value: ny, recordUndo: false)
                        }
                        .onEnded { _ in
                            if let el = selectedElement, dragOrigin != nil {
                                let final = CreationRenderer.evaluateElement(el, at: playhead)
                                setEvaluatedNumber(elementID: el.id, property: .x, value: final.x, recordUndo: true)
                                setEvaluatedNumber(elementID: el.id, property: .y, value: final.y, recordUndo: true)
                            }
                            dragOrigin = nil
                        }
                )
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: - Transport Bar

    private var transportBar: some View {
        HStack(spacing: 10) {
            Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                if isPlaying { stopPlayback() } else { startPlayback() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            Button("Loop", systemImage: "repeat") {
                updateDoc(summary: String(localized: "Toggled loop")) { $0.isLooping.toggle() }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(document.isLooping ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

            Text(String(format: "%.2fs / %.2fs", playhead, document.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Slider(
                value: Binding(
                    get: { min(playhead, document.duration) },
                    set: { t in
                        playhead = t
                        creationStore.updateSelection(for: projectID) { $0.playheadTime = t }
                    }
                ),
                in: 0...max(0.2, document.duration)
            )
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Keyframe Timeline

    private var keyframeTimeline: some View {
        VStack(spacing: 0) {
            if let el = selectedElement {
                let props = animatedProperties(for: el)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if props.isEmpty {
                            HStack {
                                Text(el.name).font(.caption.weight(.semibold))
                                Spacer()
                                Button("Add Position Keyframe", systemImage: "diamond") {
                                    let state = CreationRenderer.evaluateElement(el, at: playhead)
                                    upsertKeyframe(elementID: el.id, property: .x, value: .number(state.x))
                                    upsertKeyframe(elementID: el.id, property: .y, value: .number(state.y))
                                }
                                .controlSize(.small)
                            }
                            .padding(.vertical, 12)
                        } else {
                            ForEach(props) { prop in
                                HStack(spacing: 8) {
                                    Text(prop.displayName)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 72, alignment: .leading)

                                    GeometryReader { geo in
                                        let width = max(1, geo.size.width)
                                        let frames = el.keyframes.filter { $0.property == prop }
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(.quaternary)
                                                .frame(height: 4)

                                            Rectangle()
                                                .fill(Color.accentColor.opacity(0.65))
                                                .frame(width: 1.5, height: 18)
                                                .offset(x: CGFloat(playhead / max(0.01, document.duration)) * width)

                                            ForEach(frames) { kf in
                                                let posX = CGFloat(kf.time / max(0.01, document.duration)) * width
                                                Button {
                                                    playhead = kf.time
                                                    creationStore.updateSelection(for: projectID) { $0.playheadTime = kf.time }
                                                } label: {
                                                    Image(systemName: "diamond.fill")
                                                        .font(.caption2)
                                                        .foregroundStyle(abs(kf.time - playhead) < 0.03 ? Color.accentColor : .orange)
                                                }
                                                .buttonStyle(.plain)
                                                .offset(x: max(0, posX - 5))
                                                .contextMenu {
                                                    Button("Delete Keyframe", systemImage: "trash", role: .destructive) {
                                                        deleteKeyframe(elementID: el.id, keyframeID: kf.id)
                                                    }
                                                }
                                            }
                                        }
                                        .frame(height: 20)
                                    }
                                    .frame(height: 20)
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            } else {
                ContentUnavailableView("Keyframes", systemImage: "diamond")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Elements List

    private var elementsList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Elements")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("Text", systemImage: "textformat") { addTextElement() }
                    Button("Rounded Rect", systemImage: "rectangle.roundedtop") { addShapeElement(.roundedRectangle) }
                    Button("Ellipse", systemImage: "circle") { addShapeElement(.ellipse) }
                    Button("Group", systemImage: "square.stack.3d.up") { addGroupElement() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Add Element")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            Divider()

            List(selection: Binding(
                get: { selectedElementID },
                set: { id in creationStore.updateSelection(for: projectID) { $0.selectedElementID = id } }
            )) {
                ForEach(document.elements) { el in
                    HStack(spacing: 6) {
                        Image(systemName: el.kind.systemImage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        Text(el.name)
                            .font(.callout)
                            .lineLimit(1)
                            .opacity(el.isVisible ? 1 : 0.45)
                        Spacer(minLength: 2)
                        Button(el.isVisible ? "Hide" : "Show", systemImage: el.isVisible ? "eye" : "eye.slash") {
                            updateElement(el.id) { $0.isVisible.toggle() }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                    .tag(el.id)
                    .contextMenu {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            deleteElement(el.id)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Property & Keyframe Inspector

    private var propertyInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let el = selectedElement {
                    let state = CreationRenderer.evaluateElement(el, at: playhead)
                    HStack {
                        TextField("Name", text: Binding(
                            get: { el.name },
                            set: { v in updateElement(el.id) { $0.name = v } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                        Picker("Easing", selection: $selectedEasingPreset) {
                            ForEach(EasingPreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 110)

                        Button("Delete Element", systemImage: "trash", role: .destructive) {
                            deleteElement(el.id)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }

                    keyframeNumberRow("X", element: el, property: .x, value: state.x)
                    keyframeNumberRow("Y", element: el, property: .y, value: state.y)
                    keyframeNumberRow("Scale", element: el, property: .scaleX, value: state.scaleX) { val in
                        setEvaluatedNumber(elementID: el.id, property: .scaleX, value: val)
                        setEvaluatedNumber(elementID: el.id, property: .scaleY, value: val)
                    }
                    keyframeNumberRow("Rotation", element: el, property: .rotation, value: state.rotation)
                    keyframeNumberRow("Opacity", element: el, property: .opacity, value: state.opacity)

                    if case .text(let txt) = el.kind {
                        TextField("Text", text: Binding(
                            get: { txt.text },
                            set: { val in
                                updateElement(el.id) {
                                    var copy = txt; copy.text = val; $0.kind = .text(copy)
                                }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    }

                    if case .shape = el.kind {
                        HStack {
                            ColorPicker("Fill", selection: CreationColorBinding.binding(
                                get: { state.fillColor ?? .accentBlue },
                                set: { col in
                                    updateElement(el.id) { element in
                                        element.base.fillColor = col
                                        if case .shape(var shp) = element.kind {
                                            shp.fillColor = col
                                            element.kind = .shape(shp)
                                        }
                                    }
                                }
                            ))
                            Button("Keyframe Color", systemImage: "diamond") {
                                upsertKeyframe(
                                    elementID: el.id,
                                    property: .fillColor,
                                    value: .color(state.fillColor ?? .accentBlue)
                                )
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                        }
                    }
                } else {
                    Text("Timeline")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        numberField("Duration", value: document.duration) { v in
                            updateDoc(summary: String(localized: "Updated duration")) { $0.duration = max(0.2, v) }
                        }
                        numberField("FPS", value: document.fps) { v in
                            updateDoc(summary: String(localized: "Updated FPS")) { $0.fps = max(1, min(60, v)) }
                        }
                    }
                    HStack(spacing: 8) {
                        numberField("W", value: document.canvas.width) { v in
                            updateDoc(summary: String(localized: "Resized canvas")) { $0.canvas.width = max(16, v) }
                        }
                        numberField("H", value: document.canvas.height) { v in
                            updateDoc(summary: String(localized: "Resized canvas")) { $0.canvas.height = max(16, v) }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    private func keyframeNumberRow(
        _ label: String,
        element: AnimationElement,
        property: AnimationProperty,
        value: Double,
        customSet: ((Double) -> Void)? = nil
    ) -> some View {
        let hasKFHere = element.keyframes.contains { $0.property == property && abs($0.time - playhead) < 0.03 }
        return HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)
            TextField(label, value: Binding(
                get: { value },
                set: { newValue in
                    if let customSet {
                        customSet(newValue)
                    } else {
                        setEvaluatedNumber(elementID: element.id, property: property, value: newValue)
                    }
                }
            ), format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .monospacedDigit()

            Button(hasKFHere ? "Remove Keyframe" : "Add Keyframe", systemImage: hasKFHere ? "diamond.fill" : "diamond") {
                if let existing = element.keyframes.first(where: { $0.property == property && abs($0.time - playhead) < 0.03 }) {
                    deleteKeyframe(elementID: element.id, keyframeID: existing.id)
                } else {
                    upsertKeyframe(elementID: element.id, property: property, value: .number(value))
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(hasKFHere ? Color.accentColor : .secondary)
        }
    }

    // MARK: - Playback & Mutations

    private func renderCurrentFrame() {
        let assets = creationStore.assetURLMap()
        let longest = max(1, max(document.canvas.width, document.canvas.height))
        let scale = min(1.0, 720.0 / longest)
        if let cg = CreationRenderer.renderAnimationFrame(document, at: playhead, assets: assets, scale: scale) {
            renderedFrame = cg
        }
    }

    private func startPlayback() {
        stopPlayback()
        isPlaying = true
        if playhead >= document.duration - 0.02 {
            playhead = 0
        }
        let fps = max(10, min(60, document.fps))
        let stepNs = UInt64(1_000_000_000 / fps)

        playbackTask = Task { @MainActor in
            var lastTick = Date.now
            while !Task.isCancelled && isPlaying {
                let now = Date.now
                let dt = now.timeIntervalSince(lastTick)
                lastTick = now
                var next = playhead + dt
                if next >= document.duration {
                    if document.isLooping {
                        next = next.truncatingRemainder(dividingBy: max(0.2, document.duration))
                    } else {
                        playhead = document.duration
                        stopPlayback()
                        break
                    }
                }
                playhead = next
                try? await Task.sleep(nanoseconds: stepNs)
            }
        }
    }

    private func stopPlayback() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
    }

    private func selectElement(at pt: CGPoint) {
        for el in document.elements.reversed() where el.isVisible {
            let state = CreationRenderer.evaluateElement(el, at: playhead)
            let w = state.width * abs(state.scaleX)
            let h = state.height * abs(state.scaleY)
            let rect = CGRect(x: state.x - w * 0.5, y: state.y - h * 0.5, width: w, height: h)
            if rect.contains(pt) {
                creationStore.updateSelection(for: projectID) { $0.selectedElementID = el.id }
                return
            }
        }
        creationStore.updateSelection(for: projectID) { $0.selectedElementID = nil }
    }

    private func animatedProperties(for element: AnimationElement) -> [AnimationProperty] {
        let present = Set(element.keyframes.map(\.property))
        return AnimationProperty.allCases.filter { present.contains($0) }
    }

    private func addTextElement() {
        let el = AnimationElement(
            name: String(localized: "Title"),
            kind: .text(TextLayerContent(text: String(localized: "Motion Title"), fontSize: 58, fontWeight: .bold, color: .white)),
            base: AnimationTransformState(
                x: document.canvas.width * 0.5,
                y: document.canvas.height * 0.5,
                width: document.canvas.width * 0.7,
                height: 120,
                fillColor: .white
            )
        )
        updateDoc(summary: String(localized: "Added text element")) { $0.elements.append(el) }
        creationStore.updateSelection(for: projectID) { $0.selectedElementID = el.id }
    }

    private func addShapeElement(_ shape: VectorShapeKind) {
        let el = AnimationElement(
            name: shape.rawValue.capitalized,
            kind: .shape(ShapeLayerContent(shape: shape, fillColor: .accentBlue)),
            base: AnimationTransformState(
                x: document.canvas.width * 0.5,
                y: document.canvas.height * 0.5,
                width: 240,
                height: 240,
                cornerRadius: 24,
                fillColor: .accentBlue
            )
        )
        updateDoc(summary: String(localized: "Added shape element")) { $0.elements.append(el) }
        creationStore.updateSelection(for: projectID) { $0.selectedElementID = el.id }
    }

    private func addGroupElement() {
        let el = AnimationElement(
            name: String(localized: "Group"),
            kind: .group,
            base: AnimationTransformState(x: document.canvas.width * 0.5, y: document.canvas.height * 0.5, width: 300, height: 300)
        )
        updateDoc(summary: String(localized: "Added group")) { $0.elements.append(el) }
        creationStore.updateSelection(for: projectID) { $0.selectedElementID = el.id }
    }

    private func deleteElement(_ id: UUID) {
        updateDoc(summary: String(localized: "Deleted element")) { doc in
            doc.elements.removeAll { $0.id == id || $0.parentID == id }
        }
        if selectedElementID == id {
            creationStore.updateSelection(for: projectID) { $0.selectedElementID = nil }
        }
    }

    private func setEvaluatedNumber(
        elementID: UUID,
        property: AnimationProperty,
        value: Double,
        recordUndo: Bool = true
    ) {
        updateDoc(summary: String(localized: "Edited element"), recordUndo: recordUndo) { doc in
            guard let idx = doc.elements.firstIndex(where: { $0.id == elementID }) else { return }
            let hasPropertyKeyframes = doc.elements[idx].keyframes.contains { $0.property == property }
            if hasPropertyKeyframes {
                if let kfIdx = doc.elements[idx].keyframes.firstIndex(where: {
                    $0.property == property && abs($0.time - playhead) < 0.03
                }) {
                    doc.elements[idx].keyframes[kfIdx].value = .number(value)
                } else {
                    let kf = AnimationKeyframe(
                        time: playhead,
                        property: property,
                        value: .number(value),
                        easing: selectedEasingPreset.easing
                    )
                    doc.elements[idx].keyframes.append(kf)
                    doc.elements[idx].keyframes.sort { $0.time < $1.time }
                }
            } else {
                switch property {
                case .x: doc.elements[idx].base.x = value
                case .y: doc.elements[idx].base.y = value
                case .width: doc.elements[idx].base.width = max(1, value)
                case .height: doc.elements[idx].base.height = max(1, value)
                case .scaleX: doc.elements[idx].base.scaleX = value
                case .scaleY: doc.elements[idx].base.scaleY = value
                case .rotation: doc.elements[idx].base.rotation = value
                case .opacity: doc.elements[idx].base.opacity = max(0, min(1, value))
                case .cornerRadius: doc.elements[idx].base.cornerRadius = max(0, value)
                case .fillColor, .strokeColor: break
                }
            }
        }
    }

    private func upsertKeyframe(elementID: UUID, property: AnimationProperty, value: AnimationKeyframeValue) {
        updateElement(elementID, summary: String(localized: "Added keyframe")) { el in
            if let idx = el.keyframes.firstIndex(where: { $0.property == property && abs($0.time - playhead) < 0.03 }) {
                el.keyframes[idx].value = value
                el.keyframes[idx].easing = selectedEasingPreset.easing
            } else {
                el.keyframes.append(AnimationKeyframe(
                    time: playhead,
                    property: property,
                    value: value,
                    easing: selectedEasingPreset.easing
                ))
                el.keyframes.sort { $0.time < $1.time }
            }
        }
    }

    private func deleteKeyframe(elementID: UUID, keyframeID: UUID) {
        updateElement(elementID, summary: String(localized: "Deleted keyframe")) { el in
            el.keyframes.removeAll { $0.id == keyframeID }
        }
    }

    private func updateElement(
        _ id: UUID,
        summary: String = String(localized: "Edited element"),
        mutate: (inout AnimationElement) -> Void
    ) {
        updateDoc(summary: summary) { doc in
            guard let idx = doc.elements.firstIndex(where: { $0.id == id }) else { return }
            mutate(&doc.elements[idx])
        }
    }

    private func updateDoc(
        summary: String,
        recordUndo: Bool = true,
        mutate: (inout AnimationDocument) -> Void
    ) {
        creationStore.updateProjectByUser(projectID, summary: summary, recordUndo: recordUndo) { project in
            guard case .animation(var doc) = project.content else { return }
            mutate(&doc)
            project.content = .animation(doc)
        }
    }

    private func numberField(_ label: String, value: Double, onChange: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, value: Binding(get: { value }, set: onChange), format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .monospacedDigit()
        }
    }
}
