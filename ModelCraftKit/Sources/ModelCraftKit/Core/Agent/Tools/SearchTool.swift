//
//  SearchTool.swift
//  ModelCraft
//
//  Created by Hongshen on 26/1/26.
//

import Foundation
import SwiftData
import MapKit

import MLXLMCommon

enum SearchTool {
    
    static let allTools: [any ToolProtocol] = [
        searchMap, searchProjects
    ]
    
    static func searchMap(query: String, useCurrentLocation: Bool = false, numOfResults: Int) async throws -> [MapPlace] {
        try Task.checkCancellation()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if useCurrentLocation, let userLoc = LocationManager.shared.currentLocation?.coordinate {
            print("latitude:,\(userLoc.latitude) longitude:\(userLoc.longitude)")
            let span = MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
            request.region = MKCoordinateRegion(center: userLoc, span: span)
        }
        
        let search = MKLocalSearch(request: request)
        let response = try await withTaskCancellationHandler {
            try await search.start()
        } onCancel: {
            search.cancel()
        }
        try Task.checkCancellation()
        let items = response.mapItems.prefix(numOfResults)
        
        if items.isEmpty {
            return []
        }
        
        return items.map { item in
            var distanceInMeters: Double? = nil
            if let userLocation = LocationManager.shared.currentLocation,
               let itemLocation = item.placemark.location {
                distanceInMeters = userLocation.distance(from: itemLocation)
            }
            
            return MapPlace(
                name: item.name ?? "Unknown",
                address: item.placemark.title ?? "Unknown Address",
                latitude: item.placemark.coordinate.latitude,
                longitude: item.placemark.coordinate.longitude,
                distanceInMeters: distanceInMeters,
                phoneNumber: item.phoneNumber,
                website: item.url?.absoluteString
            )
        }
    }
    
    static let searchMap = Tool<SearchMapInput, SearchMapOutput>(
        name: "search_map",
        description: "Search Apple Maps for real-world places such as businesses, restaurants, landmarks, or addresses. Returns matching names, addresses, coordinates, and available contact details; distance is available when current-location search is enabled. It only finds physical locations; it cannot look up products, specifications, prices, news, or other general information.",
        parameters: [
            .required("query", type: .string, description: "A place name, category, address, or natural-language location query. Include a city or area when the search is not near the user."),
            .required("useCurrentLocation", type: .bool, description: "Set to true if the user implies their current location. Set to false if a specific city or remote location is mentioned."),
            .optional("numOfResults",
                      type: .int,
                      description: "The maximum number of results to return. Defaults to 5 if not specified.")
        
        ]
    ) { input in
        
        let places = try await SearchTool.searchMap(
            query: input.query,
            useCurrentLocation: input.useCurrentLocation,
            numOfResults: input.numOfResults ?? 5)
        return SearchMapOutput(places: places)
    }
    
    static let searchProjects = Tool<SearchProjectsInput, [ProjectFileMatches]>(
        name: ToolNames.searchProjects,
        description: "Search files across registered ModelCraft projects from any chat, including working folders and references. Returns matches grouped by project with absolute paths, locations and snippets. Read text matches with read_file. Cross-project access is read-only.",
        parameters: [
            .required("query", type: .string, description: "Filename, symbol, phrase or concept to find in project files."),
            .optional("project_id", type: .string, description: "Project UUID from list_projects. Omit to search all registered projects."),
            .optional("limit", type: .int, description: "Ranked matches per project, from 1 to 10. Defaults to 3.")
        ]
    ) { input in
        let actor = ProjectModelActor(modelContainer: ModelContainer.shared)
        return try await actor.searchProjects(input)
    }

    static func searchProject(projectID: PersistentIdentifier) -> Tool<SearchProjectInput, SearchProjectOutput> {
            return Tool(
                name: ToolNames.searchProject,
                description: "Search the current project's working folder and read-only reference files, including source code, configuration, documents, and transcripts. Use read_file instead when the exact path is already known. Returns ranked matches with absolute paths and line, section, or document locations, so a matching file can be read before editing. This is local project search, not web search.",
                parameters: [
                    .required("query", type: .string, description: "A focused concept, filename, code symbol, configuration key, error text, or natural-language question to find in the project."),
                    .optional("purpose", type: .string, description: "How the results will be used: automatic, understand, locate, or edit. Defaults to automatic. Use understand for answering from project knowledge, locate for finding definitions or files, and edit before changing code."),
                    .optional("numOfResults", type: .int, description: "The maximum number of ranked results to return. Defaults to 10 if not specified.")
                ]
            ) { input in
                try Task.checkCancellation()
                let actor = ProjectModelActor(modelContainer: ModelContainer.shared)
                let results = await actor.searchProject(
                    projectID: projectID,
                    query: input.query,
                    purpose: ProjectSearchPurpose(rawValue: input.purpose ?? "") ?? .automatic,
                    numOfResults: input.numOfResults)
                try Task.checkCancellation()
                return SearchProjectOutput(results: results)
            }
        }
}


struct SearchMapInput: Codable {
    let query: String
    let useCurrentLocation: Bool
    let numOfResults: Int?
}

public struct SearchMapOutput: Codable {
    public let places: [MapPlace]

    public init(places: [MapPlace]) {
        self.places = places
    }
}

struct SearchProjectInput: Codable {
    let query: String
    let purpose: String?
    let numOfResults: Int?
}

struct SearchProjectOutput: Codable {
    let results: [ProjectSearchResult]
}

struct SearchProjectsInput: Codable {
    let query: String
    let project_id: String?
    let limit: Int?
}

struct ProjectFileMatches: Codable {
    let project_id: UUID
    let title: String
    let results: [ProjectSearchResult]
}
