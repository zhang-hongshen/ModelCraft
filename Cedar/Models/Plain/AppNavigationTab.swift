//
//  AppNavigationTab.swift
//  Cedar
//
//  Created by Hongshen on 19/1/26.
//

import CedarKit
import class CedarKit.Thread

enum AppNavigationTab: Hashable {
    case thread(Thread)
    case modelStore, downloadedModels, connectors, schedules
}
