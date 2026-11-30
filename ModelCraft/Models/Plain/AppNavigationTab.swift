//
//  AppNavigationTab.swift
//  ModelCraft
//
//  Created by Hongshen on 19/1/26.
//

import ModelCraftKit
import class ModelCraftKit.Thread

enum AppNavigationTab: Hashable {
    case thread(Thread)
    case modelStore, downloadedModels, connectors, schedules
}
