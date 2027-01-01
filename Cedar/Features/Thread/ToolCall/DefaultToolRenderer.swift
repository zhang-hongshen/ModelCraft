//
//  DefaultToolRenderer.swift
//  Cedar
//
//  Created by Hongshen on 15/5/26.
//

import ModelCraftKit
import SwiftUI
import MLXLMCommon


struct DefaultToolRenderer: View {

    let toolCall: ToolCall
    let result: CallToolResult?
    let status: ToolCallStatus

    @State private var isExpanded = false
    @Environment(\.openURL) private var openURL

    /// Text and embedded resources are model-facing output, so only media is worth expanding.
    private var mediaResult: CallToolResult? {
        guard let result else { return nil }
        let media = result.content.filter { block in
            switch block {
            case .image, .audio, .resourceLink: true
            case .text, .embeddedResource: false
            }
        }
        return media.isEmpty ? nil : CallToolResult(content: media)
    }

    /// Image files, such as screenshots, are shown as thumbnails beside the label rather than expanded.
    private var imageURLs: [URL]? {
        guard let mediaResult else { return nil }
        let urls = mediaResult.content.compactMap { block -> URL? in
            guard case .resourceLink(let link) = block, link.mimeType?.hasPrefix("image") == true else { return nil }
            return link.url
        }
        return urls.count == mediaResult.content.count ? urls : nil
    }

    /// Audio outputs from tools (such as vocal tuning) are shown inline so they can be played immediately.
    private var isAudioOnly: Bool {
        guard let mediaResult else { return false }
        return mediaResult.content.allSatisfy { block in
            switch block {
            case .audio: true
            case .resourceLink(let link): link.mimeType?.hasPrefix("audio") == true
            default: false
            }
        }
    }

    /// Connector queries, commands, and container logs can be expanded to inspect the exact statement and output.
    private var inspectableConnectorPayload: (statement: String?, output: String)? {
        guard Connector(toolName: toolCall.function.name) != nil, let result else { return nil }
        let statement = toolCall.function.arguments["sql"]?.stringValue
            ?? toolCall.function.arguments["command"]?.stringValue
            ?? toolCall.function.arguments["command"]?.arrayValue?.compactMap(\.stringValue).joined(separator: " ")
        let isLogCall = toolCall.function.name.hasSuffix("__get_container_logs")
        guard statement != nil || isLogCall else { return nil }
        let text = result.content.compactMap { block -> String? in
            guard case .text(let value) = block else { return nil }
            return value.text
        }.joined(separator: "\n")
        guard !text.isEmpty || statement != nil else { return nil }
        return (statement, text)
    }

    var body: some View {

        if let imageURLs {
            HStack(spacing: 8) {
                label
                ForEach(imageURLs, id: \.self) { url in
                    Button {
                        openURL(url)
                    } label: {
                        FileThumbnail(url: url, frameWidth: 96)
                            .frame(height: 28)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open Image")
                    .fileContextMenu(url)
                }
            }

        } else if let mediaResult, isAudioOnly {
            VStack(alignment: .leading, spacing: 8) {
                label
                ContentBlocksView(result: mediaResult)
            }

        } else if let mediaResult {
            DisclosureGroup(isExpanded: $isExpanded) {
                ContentBlocksView(result: mediaResult)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                label
            }

        } else if let payload = inspectableConnectorPayload {
            DisclosureGroup(isExpanded: $isExpanded) {
                ConnectorOutputView(statement: payload.statement, output: payload.output)
                    .padding(.top, 8)
            } label: {
                label
            }

        } else if result != nil {

            label

        } else {

            ToolStatusView(toolCall: toolCall, status: status)
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            ToolCallIcon(toolCall: toolCall)
            Text(toolCall.compactDescription(status))
        }
        .foregroundStyle(.secondary)
    }
}

private struct ConnectorOutputView: View {

    let statement: String?
    let output: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let statement, !statement.isEmpty {
                Text(verbatim: statement)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !output.isEmpty {
                ScrollView {
                    Text(verbatim: output)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }
}
