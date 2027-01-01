//
//  ImageGenerationToolRenderer.swift
//  Cedar
//
//  Created by Hongshen on 15/5/26.
//

import ModelCraftKit
import SwiftUI
import MLXLMCommon

struct ImageGenerationToolRenderer: View {

    private static let maximumImageWidth: CGFloat = 384

    let toolCall: ToolCall
    let result: CallToolResult?
    let status: ToolCallStatus
    let progress: StableDiffusionProgress?
    let message: ModelCraftKit.Message?

    @Environment(CreationStore.self) private var creationStore

    init(
        toolCall: ToolCall,
        result: CallToolResult?,
        status: ToolCallStatus,
        progress: StableDiffusionProgress?,
        message: ModelCraftKit.Message? = nil
    ) {
        self.toolCall = toolCall
        self.result = result
        self.status = status
        self.progress = progress
        self.message = message
    }

    var body: some View {

        switch status {

        case .running:

            imageLayout(ImageGeneratingView(progress: progress))

        case .completed:

            if let message,
               let summary = creationStore.summary(forSourceMessageID: message.id) {
                CreationProjectCardView(projectID: summary.id)
            } else if let result {
                imageLayout(ContentBlocksView(result: result))
            }

        default:

            ToolStatusView(toolCall: toolCall, status: status)
        }
    }

    private func imageLayout<Content: View>(_ content: Content) -> some View {
        let latentSize = StableDiffusionEvaluator.shared.defaultParameters.latentSize
        let aspectRatio = CGFloat(latentSize[1]) / CGFloat(latentSize[0])

        return content
            .aspectRatio(aspectRatio, contentMode: .fit)
            .frame(maxWidth: Self.maximumImageWidth)
    }
}

struct ImageGeneratingView: View {

    let progress: StableDiffusionProgress?

    @State private var shimmerActive = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let s = min(w, h)
            let corner = s * 0.065
            let pad = s * 0.09
            let spacingMain = s * 0.055
            let badge = s * 0.26
            let gridStep = s * 0.072
            let blurAmount = s * 0.2
            let glowEnd = max(w, h) * 0.62
            let hairline = s * 0.003

            ZStack {
                LinearGradient(
                    colors: [
                        Color.secondary.opacity(0.14),
                        Color.secondary.opacity(0.07),
                        Color.secondary.opacity(0.11)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(glow(endRadius: glowEnd, startRadius: s * 0.02))
                    .blur(radius: blurAmount)
                    .opacity(0.85)

                GridPattern(step: gridStep, lineWidth: gridStep * 0.04)
                    .opacity(0.1)

                ShimmerOverlay(width: w, height: h)

                VStack(spacing: spacingMain) {
                    ZStack {
                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: badge, height: badge)

                        Circle()
                            .strokeBorder(.secondary.opacity(0.25), lineWidth: hairline)
                            .frame(width: badge, height: badge)

                        Image(systemName: "wand.and.stars")
                            .font(.title)
                            .fontWeight(.semibold)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.primary, .secondary)
                            .minimumScaleFactor(0.35)
                            .frame(width: badge * 0.62, height: badge * 0.62)
                    }
                }
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: hairline)
            }
            .overlay(alignment: .top) {
                Text(progress?.localizedDescription ?? String(localized: "Loading image model..."))
                    .font(.headline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .padding(.top, pad)
            }
        }
        .onAppear {
            shimmerActive = true
        }
    }

    private func glow(endRadius: CGFloat, startRadius: CGFloat) -> RadialGradient {
        RadialGradient(
            colors: [
                Color.primary.opacity(0.18),
                Color.primary.opacity(0.05),
                .clear
            ],
            center: .center,
            startRadius: startRadius,
            endRadius: endRadius
        )
    }
    
    @ViewBuilder
    private func GridPattern(step: CGFloat, lineWidth: CGFloat) -> some View {
        Canvas { context, size in
            var path = Path()
            stride(from: 0, through: size.width, by: step).forEach { x in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            stride(from: 0, through: size.height, by: step).forEach { y in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(path, with: .color(.secondary), lineWidth: lineWidth)
        }
    }

    @ViewBuilder
    func ShimmerOverlay(width w: CGFloat, height h: CGFloat) -> some View {
        let band = w * 0.52
        let travel = w + band * 2
        let bandColor = Color.secondary.opacity(0.28)

        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: bandColor, location: 0.45),
                .init(color: bandColor.opacity(0.85), location: 0.55),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(width: band, height: h * 1.35)
        .rotationEffect(.degrees(-12))
        .offset(x: shimmerActive ? travel * 0.5 : -travel * 0.5)
        .position(x: w * 0.5, y: h * 0.5)
        .blendMode(.overlay)
        .allowsHitTesting(false)
        .animation(
            .linear(duration: 2.4).repeatForever(autoreverses: false),
            value: shimmerActive
        )
    }
}

#if DEBUG
#Preview("Image generation", traits: .preview) {
    let toolCall = ToolCall(function: .init(
        name: ToolNames.textToImage,
        arguments: ["prompt": "A horse"]
    ))
    let image = PreviewResources.png.url
    let result = CallToolResult(content: [
        .resourceLink(ResourceLink(url: image, mimeType: "image/png"))
    ])

    ScrollView {
        VStack {
            ImageGenerationToolRenderer(
                toolCall: toolCall,
                result: nil,
                status: .running,
                progress: .generating(completed: 1, total: 2))
            ImageGenerationToolRenderer(
                toolCall: toolCall,
                result: result,
                status: .completed,
                progress: nil)
        }
        .padding()
    }
    .environment(CreationStore.shared)
}
#endif
