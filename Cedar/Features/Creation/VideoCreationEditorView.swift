//
//  VideoCreationEditorView.swift
//  Cedar
//

import AVFoundation
import CoreGraphics
import SwiftUI

struct VideoCreationEditorView: View {
    let projectID: UUID
    let document: VideoDocument

    @Environment(CreationStore.self) private var creationStore

    @State private var playhead: Double = 0
    @State private var isPlaying = false
    @State private var previewImage: CGImage?
    @State private var playbackTask: Task<Void, Never>?
    @State private var audioPlayer: AVPlayer?

    private var selectedClipID: UUID? {
        creationStore.selection(for: projectID).selectedClipID
    }

    private var selectedSceneID: UUID? {
        creationStore.selection(for: projectID).selectedSceneID
    }

    private var selectedClip: (trackIndex: Int, clipIndex: Int, clip: VideoClip)? {
        guard let id = selectedClipID else { return nil }
        for (tIdx, track) in document.tracks.enumerated() {
            if let cIdx = track.clips.firstIndex(where: { $0.id == id }) {
                return (tIdx, cIdx, track.clips[cIdx])
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            previewArea
                .frame(minHeight: 190, maxHeight: .infinity)

            transportBar
            Divider()

            sceneStrip
            Divider()

            timelineArea
                .frame(height: 165)

            Divider()

            inspectorArea
                .frame(height: 150)
        }
        .onAppear {
            playhead = creationStore.selection(for: projectID).playheadTime
        }
        .onDisappear {
            stopPlayback()
        }
        .task(id: "\(document.hashValue)-\(Int(round(playhead * 20)))") {
            let assets = creationStore.assetURLMap()
            let doc = document
            let t = playhead
            let longest = max(1, max(doc.canvas.width, doc.canvas.height))
            let scale = min(1.0, 720.0 / longest)
            if let cg = await CreationRenderer.renderVideoFrame(doc, at: t, assets: assets, scale: scale) {
                previewImage = cg
            }
        }
    }

    // MARK: - Preview & Transport

    private var previewArea: some View {
        ZStack {
            Color.black.opacity(0.9)
            if let previewImage {
                Image(previewImage, scale: 1, label: Text(CreationKind.video.displayName))
                    .resizable()
                    .aspectRatio(document.canvas.aspectRatio, contentMode: .fit)
                    .padding(12)
            } else {
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var transportBar: some View {
        HStack(spacing: 10) {
            Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
                if isPlaying {
                    stopPlayback()
                } else {
                    startPlayback()
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            Text("\(formatTime(playhead)) / \(formatTime(document.totalDuration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Slider(
                value: Binding(
                    get: { min(playhead, document.totalDuration) },
                    set: { newValue in
                        playhead = newValue
                        creationStore.updateSelection(for: projectID) { $0.playheadTime = newValue }
                    }
                ),
                in: 0...max(0.5, document.totalDuration)
            )
            .controlSize(.small)

            Button("Add Text", systemImage: "textformat.alt") {
                addTextOverlayClip()
            }
            .controlSize(.small)

            Button("Split", systemImage: "scissors") {
                splitSelectedClipAtPlayhead()
            }
            .controlSize(.small)
            .disabled(selectedClip == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Scenes Strip

    private var sceneStrip: some View {
        HStack(spacing: 8) {
            Text("Scenes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(document.scenes) { scene in
                        let isSelected = selectedSceneID == scene.id
                        Button {
                            let start = document.sceneStartTime(for: scene.id)
                            playhead = start
                            creationStore.updateSelection(for: projectID) {
                                $0.selectedSceneID = scene.id
                                $0.playheadTime = start
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(scene.name)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                Text(String(format: "%.1fs", scene.duration))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete Scene", systemImage: "trash", role: .destructive) {
                                updateDoc(summary: String(localized: "Deleted scene")) { doc in
                                    doc.scenes.removeAll { $0.id == scene.id }
                                }
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)

            Button("Add Scene", systemImage: "plus") {
                let scene = VideoScene(name: String(localized: "Scene \(document.scenes.count + 1)"), duration: 4.0)
                updateDoc(summary: String(localized: "Added scene")) { $0.scenes.append(scene) }
                creationStore.updateSelection(for: projectID) { $0.selectedSceneID = scene.id }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Add Scene")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Multi-Track Timeline

    private var timelineArea: some View {
        let pixelsPerSecond: CGFloat = 56
        let timelineWidth = max(360, CGFloat(document.totalDuration + 2) * pixelsPerSecond)

        return ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(document.tracks) { track in
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: track.kind.systemImage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(track.name)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            if track.kind == .audio {
                                Button(track.isMuted ? "Unmute" : "Mute", systemImage: track.isMuted ? "speaker.slash" : "speaker.wave.2") {
                                    updateTrack(track.id) { $0.isMuted.toggle() }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .font(.caption2)
                            } else {
                                Button(track.isVisible ? "Hide" : "Show", systemImage: track.isVisible ? "eye" : "eye.slash") {
                                    updateTrack(track.id) { $0.isVisible.toggle() }
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .font(.caption2)
                            }
                        }
                        .frame(width: 84, alignment: .leading)

                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.quaternary.opacity(0.6))
                                .frame(width: timelineWidth, height: 34)

                            ForEach(track.clips) { clip in
                                VideoTimelineClipBlock(
                                    clip: clip,
                                    trackKind: track.kind,
                                    isSelected: selectedClipID == clip.id,
                                    pixelsPerSecond: pixelsPerSecond,
                                    onSelect: {
                                        creationStore.updateSelection(for: projectID) { $0.selectedClipID = clip.id }
                                    },
                                    onMove: { newStart in
                                        updateClip(clip.id, summary: String(localized: "Moved clip")) { $0.startTime = max(0, newStart) }
                                    },
                                    onDelete: {
                                        deleteClip(clip.id)
                                    }
                                )
                            }

                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: 1.5, height: 36)
                                .offset(x: CGFloat(playhead) * pixelsPerSecond)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    // MARK: - Inspector

    private var inspectorArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let info = selectedClip {
                    let clip = info.clip
                    HStack {
                        TextField("Clip Name", text: Binding(
                            get: { clip.name },
                            set: { val in updateClip(clip.id) { $0.name = val } }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)

                        Button("Delete Clip", systemImage: "trash", role: .destructive) {
                            deleteClip(clip.id)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }

                    HStack(spacing: 8) {
                        numberField("Start", value: clip.startTime) { v in updateClip(clip.id) { $0.startTime = max(0, v) } }
                        numberField("Duration", value: clip.duration) { v in updateClip(clip.id) { $0.duration = max(0.1, v) } }
                        numberField("In", value: clip.sourceIn) { v in updateClip(clip.id) { $0.sourceIn = max(0, v) } }
                    }

                    HStack(spacing: 12) {
                        if case .audio = clip.kind {
                            HStack(spacing: 6) {
                                Text("Volume").font(.caption).foregroundStyle(.secondary)
                                Slider(value: Binding(
                                    get: { clip.volume },
                                    set: { v in updateClip(clip.id) { $0.volume = v } }
                                ), in: 0...2)
                                .controlSize(.small)
                            }
                        } else if case .video = clip.kind {
                            HStack(spacing: 6) {
                                Text("Volume").font(.caption).foregroundStyle(.secondary)
                                Slider(value: Binding(
                                    get: { clip.volume },
                                    set: { v in updateClip(clip.id) { $0.volume = v } }
                                ), in: 0...2)
                                .controlSize(.small)
                            }
                        }

                        Picker("Fade Out", selection: Binding(
                            get: { clip.transitionOut.kind },
                            set: { k in
                                updateClip(clip.id) {
                                    $0.transitionOut = VideoTransition(kind: k, duration: k == .none ? 0 : 0.5)
                                }
                            }
                        )) {
                            Text("None").tag(VideoTransitionKind.none)
                            Text("Fade").tag(VideoTransitionKind.fade)
                            Text("Dissolve").tag(VideoTransitionKind.crossDissolve)
                        }
                        .controlSize(.small)
                    }

                    if case .text(let txt) = clip.kind {
                        TextField("Overlay Text", text: Binding(
                            get: { txt.text },
                            set: { val in
                                updateClip(clip.id) {
                                    var copy = txt; copy.text = val; $0.kind = .text(copy)
                                }
                            }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 10) {
                        Text("Timeline")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        numberField("W", value: document.canvas.width) { v in
                            updateDoc(summary: String(localized: "Resized video")) { $0.canvas.width = max(16, v) }
                        }.frame(width: 90)
                        numberField("H", value: document.canvas.height) { v in
                            updateDoc(summary: String(localized: "Resized video")) { $0.canvas.height = max(16, v) }
                        }.frame(width: 90)
                        numberField("FPS", value: document.fps) { v in
                            updateDoc(summary: String(localized: "Updated FPS")) { $0.fps = max(1, min(60, v)) }
                        }.frame(width: 82)
                    }
                }
            }
            .padding(12)
        }
    }

    // MARK: - Playback & Actions

    private func startPlayback() {
        stopPlayback()
        isPlaying = true
        let startPlayhead = playhead >= document.totalDuration - 0.05 ? 0 : playhead
        playhead = startPlayhead

        let assets = creationStore.assetURLMap()
        let doc = document
        playbackTask = Task { @MainActor in
            if let audio = await CreationRenderer.buildAudioComposition(for: doc, assets: assets) {
                let item = AVPlayerItem(asset: audio.composition)
                item.audioMix = audio.audioMix
                let player = AVPlayer(playerItem: item)
                await player.seek(to: CMTime(seconds: startPlayhead, preferredTimescale: 600))
                audioPlayer = player
                player.play()
            }

            let startedAt = Date.now
            let stepNs: UInt64 = 66_666_667 // ~15fps live preview scrub
            while !Task.isCancelled && isPlaying {
                let elapsed = Date.now.timeIntervalSince(startedAt)
                let current = startPlayhead + elapsed
                if current >= doc.totalDuration {
                    playhead = doc.totalDuration
                    stopPlayback()
                    break
                }
                playhead = current
                try? await Task.sleep(nanoseconds: stepNs)
            }
        }
    }

    private func stopPlayback() {
        isPlaying = false
        playbackTask?.cancel()
        playbackTask = nil
        audioPlayer?.pause()
        audioPlayer = nil
    }

    private func addTextOverlayClip() {
        let clip = VideoClip(
            name: String(localized: "Caption"),
            kind: .text(TextLayerContent(
                text: String(localized: "Subtitle"),
                fontSize: 44,
                fontWeight: .semibold,
                color: .white,
                backgroundColor: CreationColor(r: 0, g: 0, b: 0, a: 0.45)
            )),
            startTime: playhead,
            duration: 3.0
        )
        updateDoc(summary: String(localized: "Added text overlay")) { doc in
            if let idx = doc.tracks.firstIndex(where: { $0.kind == .overlay }) {
                doc.tracks[idx].clips.append(clip)
            } else {
                doc.tracks.append(VideoTrack(name: "Overlay", kind: .overlay, clips: [clip]))
            }
        }
        creationStore.updateSelection(for: projectID) { $0.selectedClipID = clip.id }
    }

    private func splitSelectedClipAtPlayhead() {
        guard let info = selectedClip else { return }
        let clip = info.clip
        guard playhead > clip.startTime + 0.1, playhead < clip.endTime - 0.1 else { return }
        updateDoc(summary: String(localized: "Split clip")) { doc in
            guard doc.tracks.indices.contains(info.trackIndex),
                  let cIdx = doc.tracks[info.trackIndex].clips.firstIndex(where: { $0.id == clip.id }) else { return }
            var first = doc.tracks[info.trackIndex].clips[cIdx]
            let firstDur = playhead - first.startTime
            let secondDur = first.duration - firstDur
            let second = VideoClip(
                sceneID: first.sceneID,
                name: "\(first.name) (2)",
                kind: first.kind,
                startTime: playhead,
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
            doc.tracks[info.trackIndex].clips[cIdx] = first
            doc.tracks[info.trackIndex].clips.insert(second, at: cIdx + 1)
        }
    }

    private func deleteClip(_ id: UUID) {
        updateDoc(summary: String(localized: "Deleted clip")) { doc in
            for idx in doc.tracks.indices {
                doc.tracks[idx].clips.removeAll { $0.id == id }
            }
        }
        if selectedClipID == id {
            creationStore.updateSelection(for: projectID) { $0.selectedClipID = nil }
        }
    }

    private func updateTrack(_ id: UUID, mutate: (inout VideoTrack) -> Void) {
        updateDoc(summary: String(localized: "Updated track")) { doc in
            guard let idx = doc.tracks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&doc.tracks[idx])
        }
    }

    private func updateClip(_ id: UUID, summary: String = String(localized: "Edited clip"), mutate: (inout VideoClip) -> Void) {
        updateDoc(summary: summary) { doc in
            for tIdx in doc.tracks.indices {
                if let cIdx = doc.tracks[tIdx].clips.firstIndex(where: { $0.id == id }) {
                    mutate(&doc.tracks[tIdx].clips[cIdx])
                    return
                }
            }
        }
    }

    private func updateDoc(summary: String, mutate: (inout VideoDocument) -> Void) {
        creationStore.updateProjectByUser(projectID, summary: summary) { project in
            guard case .video(var doc) = project.content else { return }
            mutate(&doc)
            project.content = .video(doc)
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

    private func formatTime(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = seconds.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }
}

private struct VideoTimelineClipBlock: View {
    let clip: VideoClip
    let trackKind: VideoTrackKind
    let isSelected: Bool
    let pixelsPerSecond: CGFloat
    let onSelect: () -> Void
    let onMove: (Double) -> Void
    let onDelete: () -> Void

    @State private var dragDeltaX: CGFloat = 0

    private var tint: Color {
        switch trackKind {
        case .video: .blue
        case .overlay: .purple
        case .audio: .green
        }
    }

    var body: some View {
        let width = max(24, CGFloat(clip.duration) * pixelsPerSecond)
        let xOffset = max(0, CGFloat(clip.startTime) * pixelsPerSecond + dragDeltaX)

        HStack(spacing: 4) {
            Text(clip.name)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(width: width, height: 28)
        .background(tint.opacity(isSelected ? 0.36 : 0.22), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(isSelected ? tint : tint.opacity(0.45), lineWidth: isSelected ? 1.5 : 1)
        }
        .offset(x: xOffset)
        .onTapGesture(perform: onSelect)
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    dragDeltaX = value.translation.width
                }
                .onEnded { value in
                    let deltaSec = Double(value.translation.width / pixelsPerSecond)
                    dragDeltaX = 0
                    onMove(clip.startTime + deltaSec)
                }
        )
        .contextMenu {
            Button("Delete Clip", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }
}
