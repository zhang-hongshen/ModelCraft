//
//  ModelContainer+.swift
//  ModelCraft
//
//  Created by Hongshen on 20/2/26.
//

import SwiftData

extension ModelContainer {
    
    public static let shared: ModelContainer = {
        let schema = Schema([
            Message.self, Thread.self, ModelTask.self,
            Project.self, Schedule.self, WorkdayException.self,
            Ticket.self, MemoryNote.self,
        ])
#if DEBUG
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
#else
        let modelConfiguration = ModelConfiguration(schema: schema)
#endif

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

}
