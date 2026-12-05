//
//  ProjectModelActor.swift
//  ModelCraft
//
//  Created by Hongshen on 5/4/24.
//

import Foundation
import SwiftData


@ModelActor
actor ProjectModelActor {

    func searchProjects(_ input: SearchProjectsInput) async throws -> [ProjectFileMatches] {
        let projects: [Project]
        if let id = input.project_id {
            guard let uuid = UUID(uuidString: id),
                  let project = try modelContext.fetch(FetchDescriptor<Project>(
                    predicate: #Predicate { $0.id == uuid })).first else {
                throw ModelCraftToolError.projectNotFound(id)
            }
            projects = [project]
        } else {
            projects = try modelContext.fetch(Project.fetch())
        }

        var matches: [ProjectFileMatches] = []
        let limit = min(10, max(1, input.limit ?? 3))
        for project in projects {
            try Task.checkCancellation()
            let results = await project.search(query: input.query, numOfResults: limit)
            if !results.isEmpty {
                matches.append(ProjectFileMatches(project_id: project.id, title: project.title, results: results))
            }
        }
        try Task.checkCancellation()
        return matches
    }

    func searchProject(
        projectID: PersistentIdentifier,
        query: String,
        purpose: ProjectSearchPurpose,
        numOfResults: Int? = nil
    ) async -> [ProjectSearchResult] {
        guard let project = modelContext.model(for: projectID) as? Project else { return [] }
        return await project.search(
            query: query,
            purpose: purpose,
            numOfResults: numOfResults ?? 10)
    }
}
