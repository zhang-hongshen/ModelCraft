//
//  FileThumbnail.swift
//  Cedar
//
//  Created by Hongshen on 2/4/24.
//

import ModelCraftKit
import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

struct FileThumbnail: View {
    
    let url: URL
    @State private var previewImage: NSImage? = nil
    
    var frameWidth: CGFloat = 80
    
    var image: Image {
        if let previewImage {
            Image(nsImage: previewImage)
        } else {
            Image(systemName: systemImageName(for: url))
        }
    }
    
    var body: some View {
        image.resizable()
            .aspectRatio(contentMode: .fit)
            .task(id: url) {
                previewImage = nil
                if let cgImage = await Self.generateThumbnail(
                    at: url,
                    size: CGSize(width: frameWidth, height: frameWidth)
                ) {
                    previewImage = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: cgImage.width, height: cgImage.height)
                    )
                }
            }
    }
}

extension FileThumbnail {
    @concurrent
    private nonisolated static func generateThumbnail(
        at url: URL,
        size: CGSize
    ) async -> CGImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: 1,
            representationTypes: .all
        )
        return try? await QLThumbnailGenerator.shared
            .generateBestRepresentation(for: request)
            .cgImage
    }
    
    func systemImageName(for url: URL) -> String {
        
        if url.hasDirectoryPath {
            return "folder"
        }
        
        guard let type = UTType(filenameExtension: url.pathExtension) else {
            return "document"
        }
        
        if type.conforms(to: .image) {
            return "photo"
        }
        
        if type.conforms(to: .movie) || type.conforms(to: .video) {
            return "video"
        }
        
        if type.conforms(to: .audio) {
            return "waveform"
        }
        
        if type.conforms(to: .pdf) {
            return "richtext.page"
        }
        
        if type.conforms(to: .plainText) || type.conforms(to: .text) {
            return "text.document"
        }
        
        if type.conforms(to: .json) {
            return "curlybraces"
        }
        
        if type.conforms(to: .spreadsheet) {
            return "tablecells"
        }
        
        if type.conforms(to: .presentation) {
            return "display"
        }
        
        return "document"
    }
}
    
#Preview {
    FileThumbnail(url: URL(fileURLWithPath: "1231"))
}
