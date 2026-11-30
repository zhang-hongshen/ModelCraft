//
//  CallToolResult.swift
//  ModelCraft
//
//  Created by Hongshen on 26/1/26.
//


import Foundation

/// Represents the result of a tool call
public struct CallToolResult: Codable {
    
    /// The primary content blocks returned by the tool (Text, Image, etc.).
    public var content: [ContentBlock]
    
    /// Optional structured data for machine-to-machine communication.
    public var structuredContent: Value?
    
    /// Indicates if the tool execution encountered an error.
    public var isError: Bool

    // Custom coding keys to handle the underscore and dynamic fields
    enum CodingKeys: String, CodingKey {
        case content, structuredContent, isError
    }
    
    public init?(json: String) {
        guard let data = json.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8) else { return nil }
        do {
            self = try JSONDecoder().decode(CallToolResult.self, from: data)
        } catch {
            return nil
        }
    }
    
    public init(content: [ContentBlock] = [], structuredContent: Value? = nil, isError: Bool = false) {
        self.content = content
        self.structuredContent = structuredContent
        self.isError = isError
    }
    
    public static func success(content: [ContentBlock] = []) -> CallToolResult {
        return self.success(content: content, structuredContent: nil)
    }
    
    public static func success(content: [ContentBlock] = [], structuredContent: Value? = nil) -> CallToolResult {
        return CallToolResult(content: content, structuredContent: structuredContent, isError: false)
    }
    
    public static func error(_ error: Error) -> CallToolResult{
        return self.error(error.localizedDescription)
    }
    
    public static func error(_ error: String) -> CallToolResult{
        return CallToolResult(content: [.text(TextContent(text: error))], isError: true)
    }
    
}

/// Content Block types
public enum ContentBlock: Codable {
    case text(TextContent)
    case image(ImageContent)
    case audio(AudioContent)
    case resourceLink(ResourceLink)
    case embeddedResource(EmbeddedResource)

    enum CodingKeys: String, CodingKey {
        case type
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(ContentType.self, forKey: .type)
        switch type {
        case .text: self = .text(try TextContent(from: decoder))
        case .image: self = .image(try ImageContent(from: decoder))
        case .audio: self = .audio(try AudioContent(from: decoder))
        case .resourceLink: self = .resourceLink(try ResourceLink(from: decoder))
        case .embeddedResource: self = .embeddedResource(try EmbeddedResource(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let content): try container.encode(content)
        case .image(let content): try container.encode(content)
        case .audio(let content): try container.encode(content)
        case .resourceLink(let content): try container.encode(content)
        case .embeddedResource(let content): try container.encode(content)
        }
    }
}

public enum ContentType: String, Codable {
    case text, image, audio
    case embeddedResource = "resource"
    case resourceLink =  "resource_link"
}

public struct Annotations: Codable {
    public let audience: [MessageRole]?
    public let priority: Int?
    public let lastModified: String?
    
    public init(audience: [MessageRole]? = nil, priority: Int? = nil, lastModified: String? = nil) {
        self.audience = audience
        self.priority = priority
        self.lastModified = lastModified
    }
}

// Individual content structures
public struct TextContent: Codable {
    public var type: ContentType
    public let text: String
    public let annotations: Annotations?
    
    public init(text: String, annotations: Annotations? = nil) {
        self.type = .text
        self.text = text
        self.annotations = annotations
    }
}

public struct ImageContent: Codable {
    public let type: ContentType
    public let data: String
    public let mimeType: String
    public let annotations: Annotations?
    
    public init(data: String, mimeType: String, annotations: Annotations? = nil) {
        self.type = .image
        self.data = data
        self.mimeType = mimeType
        self.annotations = annotations
    }
    
}

public struct AudioContent: Codable {
    public let type: ContentType
    public let data: String
    public let mimeType: String
    public let annotations: Annotations?
    
    public init(data: String, mimeType: String, annotations: Annotations? = nil) {
        self.type = .audio
        self.data = data
        self.mimeType = mimeType
        self.annotations = annotations
    }
}

public struct ResourceLink: Codable {
    public let type: ContentType
    public let name: String
    public let title: String
    public let url: URL
    public let description: String?
    public let mimeType: String?
    public let annotations: Annotations?
    public let size: Int?

    public init(name: String = "", title: String = "", url: URL, description: String? = nil,
         mimeType: String? = nil, annotations: Annotations? = nil, size: Int? = nil) {
        self.type = .resourceLink
        self.name = name
        self.title = title
        self.url = url
        self.description = description
        self.mimeType = mimeType
        self.annotations = annotations
        self.size = size
    }
    
}

public struct EmbeddedResource: Codable {
    public let type: ContentType
    public let resource: Resource
    public let annotations: Annotations?
    
    public init(resource: Resource, annotations: Annotations? = nil) {
        self.type = .embeddedResource
        self.resource = resource
        self.annotations = annotations
    }
}

public enum Resource: Codable {
    case text(TextResourceContent)
    case blob(BlobResourceContent)
}

public struct TextResourceContent: Codable {
    public let url: URL
    public let text: String
    public let mimeType: String?
    
    public init(url: URL, text: String, mimeType: String? = nil) {
        self.url = url
        self.text = text
        self.mimeType = mimeType
    }
}

public struct BlobResourceContent: Codable {
    public let url: URL
    public let blob: String
    public let mimeType: String?
    
    public init(url: URL, blob: String, mimeType: String? = nil) {
        self.url = url
        self.blob = blob
        self.mimeType = mimeType
    }
}
