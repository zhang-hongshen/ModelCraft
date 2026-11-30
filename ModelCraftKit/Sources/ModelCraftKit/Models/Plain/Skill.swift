//
//  Skill.swift
//  ModelCraft
//
//  Created by Hongshen on 8/3/26.
//

import Foundation

public struct Skill: Identifiable, Codable {
    public let id: UUID

    public let name: String
    public let description: String
    public let location: URL
    public let body: String?

    public init(name: String, description: String, location: URL, body: String?) {
        self.id = UUID()
        self.name = name
        self.description = description
        self.location = location
        self.body = body
    }
}
