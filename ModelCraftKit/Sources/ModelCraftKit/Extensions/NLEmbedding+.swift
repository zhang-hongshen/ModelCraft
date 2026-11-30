//
//  NLEmbedding+.swift
//  ModelCraft
//
//  Created by Hongshen on 21/9/25.
//

import NaturalLanguage

extension NLEmbedding {
    
    public static func sentenceEmbedding(for text: String) -> [Double]? {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text) else { return nil }
        guard let embedding = NLEmbedding.sentenceEmbedding(for: language) else { return nil }
        return embedding.vector(for: text)
    }
    
}
