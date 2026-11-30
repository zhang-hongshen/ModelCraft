//
//  TextSplitter.swift
//  ModelCraft
//
//  Created by Hongshen on 11/4/24.
//

protocol TextSplitter {
    
    /// Split the given text into chunks/documents.
    /// - Parameter text: Input text.
    /// - Returns: An array of chunk strings.
    func createDocuments(_ text: String) -> [String]
}
