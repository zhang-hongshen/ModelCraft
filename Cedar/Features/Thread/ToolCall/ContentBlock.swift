//
//  ContentBlock.swift
//  Cedar
//
//  Created by Hongshen on 15/5/26.
//

import ModelCraftKit
import SwiftUI
import AppKit
import AVKit

struct ContentBlocksView: View {

    let result: CallToolResult

    var body: some View {

        VStack(alignment: .leading, spacing: 12) {

            ForEach(
                Array(result.content.enumerated()),
                id: \.offset
            ) { _, block in

                ContentBlockView(block: block)
            }
        }
    }
}

struct ContentBlockView: View {

    let block: ContentBlock

    var body: some View {

        switch block {

        case .text(let text):

            Text(text.text)

        case .image(let imageContent):

            if let data = Data(base64Encoded: imageContent.data),
               let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(image.aspectRatio, contentMode: .fit)
                    .frame(maxHeight: 300)
                    .cornerRadius()
                    .contextMenu {
                        CopyButton() { Pasteboard.setImage(image) }
                    }
            }

        case .resourceLink(let link):

            ResourceLinkBlock(link: link)

        case .embeddedResource(let resource):

            EmbeddedResourceBlock(resource: resource)

        case .audio(let audioContent):

            if let data = Data(base64Encoded: audioContent.data) {

                AudioPlayer(
                    data: data,
                    mimeType: audioContent.mimeType
                )
            }
        }
    }
}

struct ResourceLinkBlock: View {

    let link: ResourceLink

    @Environment(\.openURL) private var openURL

    var body: some View {
        if let mimeType = link.mimeType, mimeType.hasPrefix("image"),
           let image = NSImage(contentsOfFile: link.url.path()) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(image.aspectRatio, contentMode: .fit)
                .frame(maxHeight: 300)
                .cornerRadius()
                .fileContextMenu(link.url)
        } else if let mimeType = link.mimeType, mimeType.hasPrefix("video") {
            VideoPlayer(
                player: AVPlayer(url: link.url)
            )
            .frame(height: 300)
            .cornerRadius()
            .fileContextMenu(link.url)
        } else if let mimeType = link.mimeType, mimeType.hasPrefix("audio") {
            AudioPlayer(url: link.url)
                .fileContextMenu(link.url)
        } else if link.url.isFileURL {
            Button {
                openURL(link.url)
            } label: {
                Label(link.title, systemImage: "doc")
            }
            .buttonStyle(.link)
            .fileContextMenu(link.url)
        } else {
            Link(link.title, destination: link.url)
        }
    }
}

extension View {
    /// Copy and Show in Finder for a generated file shown in the thread.
    func fileContextMenu(_ url: URL) -> some View {
        contextMenu {
            CopyButton() { Pasteboard.setFile(url) }
            ShowInFinderButton(url: url)
        }
    }
}

struct EmbeddedResourceBlock: View {

    let resource: EmbeddedResource

    var body: some View {

        switch resource.resource {
            
        case .text(let textResource):
                
            Text(textResource.text)

        case .blob(let blobResource):
            Text(
                "Binary data (\(blobResource.mimeType ?? "unknown"))"
            )
        }
    }
}
