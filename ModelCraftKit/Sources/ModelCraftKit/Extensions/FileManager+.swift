//
//  FileManager+.swift
//  ModelCraft
//
//  Created by Hongshen on 21/2/24.
//

import Foundation

extension FileManager {
    
    public func fileExists(at: URL) -> Bool {
        return self.fileExists(atPath: at.path())
    }
    
    public func createDirectoryIfNotExists(at: URL) throws {
        if !fileExists(at: at) {
            try createDirectory(at: at, withIntermediateDirectories: true)
        }
    }

    public func moveDirectory(at source: URL, to destination: URL) throws {
        let source = source.standardizedFileURL
        let destination = destination.standardizedFileURL

        guard source != destination else { return }

        try createDirectoryIfNotExists(at: destination.deletingLastPathComponent())
        try moveItem(at: source, to: destination)
    }
    
}
