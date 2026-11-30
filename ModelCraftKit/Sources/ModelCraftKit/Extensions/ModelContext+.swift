//
//  ModelContext+.swift
//  ModelCraft
//
//  Created by Hongshen on 30/3/24.
//

import SwiftData

extension ModelContext {
    
    public func insert<T>(_ models: [T]) where T : PersistentModel {
        for model in models {
            insert(model)
        }
    }
    
    public func persist<T>(_ model: T) where T : PersistentModel  {
        persist([model])
    }
    
    public func persist<T>(_ models: [T])  where T : PersistentModel  {
        
        insert(models)
        try? save()
    }
    
    public func delete<T, C: Collection>(_ models: C) where T : PersistentModel, C.Element == T  {
        for model in models {
            delete(model)
        }
    }
}
