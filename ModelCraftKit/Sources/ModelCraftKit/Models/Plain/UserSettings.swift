//
//  UserSettings.swift
//  ModelCraft
//
//  Created by Hongshen on 26/2/25.
//

import Foundation
import Observation

@MainActor
@Observable
public class UserSettings {
    /// The app's one editor, shared with tools so the Settings window shows their changes.
    public static let shared = UserSettings()

    public internal(set) var modelEvolutionEnabled = UserDefaults.modelCraft.value(
        forKey: UserDefaults.modelEvolutionEnabled, default: UserDefaultSettings.modelEvolutionEnabled
    ) {
        didSet {
            UserDefaults.modelCraft.set(modelEvolutionEnabled, forKey: UserDefaults.modelEvolutionEnabled)
        }
    }

    public var imageGenerationModelID = UserDefaults.modelCraft.string(
        forKey: UserDefaults.imageGenerationModelID
    ) ?? "sdxl-turbo" {
        didSet {
            UserDefaults.modelCraft.set(imageGenerationModelID, forKey: UserDefaults.imageGenerationModelID)
        }
    }

    public var videoGenerationModelID = UserDefaults.modelCraft.string(
        forKey: UserDefaults.videoGenerationModelID
    ) ?? "ltx-video" {
        didSet {
            UserDefaults.modelCraft.set(videoGenerationModelID, forKey: UserDefaults.videoGenerationModelID)
        }
    }

    public var customSkillDirectories = UserDefaults.modelCraft
        .stringArray(forKey: UserDefaults.customSkillDirectories)?
        .map { URL(fileURLWithPath: $0).standardizedFileURL } ?? [] {
        didSet {
            UserDefaults.modelCraft.set(
                customSkillDirectories.map(\.path),
                forKey: UserDefaults.customSkillDirectories
            )
        }
    }
    
    public var loadToolsWhenNeeded: Bool = UserDefaults.modelCraft.value(
        forKey: UserDefaults.loadToolsWhenNeeded,
        default: UserDefaultSettings.loadToolsWhenNeeded
    ) {
        didSet {
            UserDefaults.modelCraft.set(loadToolsWhenNeeded, forKey: UserDefaults.loadToolsWhenNeeded)
        }
    }

    public var notifyWhenScheduledTasksFinish: Bool = UserDefaults.modelCraft.value(
        forKey: UserDefaults.notifyWhenScheduledTasksFinish,
        default: UserDefaultSettings.notifyWhenScheduledTasksFinish
    ) {
        didSet {
            UserDefaults.modelCraft.set(
                notifyWhenScheduledTasksFinish,
                forKey: UserDefaults.notifyWhenScheduledTasksFinish)
        }
    }

    public var appearance = UserDefaults.modelCraft.string(forKey: UserDefaults.appearance)
        .flatMap(Appearance.init(rawValue:)) ?? UserDefaultSettings.appearance {
        didSet { UserDefaults.modelCraft.set(appearance.rawValue, forKey: UserDefaults.appearance) }
    }

    public var language = UserDefaults.modelCraft.string(
        forKey: UserDefaults.language
    ) ?? UserDefaultSettings.language {
        didSet { UserDefaults.modelCraft.set(language, forKey: UserDefaults.language) }
    }

    public init() {
    }
}
