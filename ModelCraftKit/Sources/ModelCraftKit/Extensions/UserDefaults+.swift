//
//  UserDefaults+.swift
//  ModelCraft
//
//  Created by Hongshen on 3/2/24.
//

import Foundation

extension UserDefaults {
    public static let modelCraft = UserDefaults(suiteName: "com.zhanghongshen.ModelCraft")!

    // General
    public static let appearance = "appearance"
    public static let language = "language"
    public static let automaticallyScrollToBottom = "automaticallyScrollToBottom"
    public static let customSkillDirectories = "customSkillDirectories"
    public static let modelEvolutionEnabled = "modelEvolutionEnabled"
    public static let modelEvolutionStartedAt = "modelEvolutionStartedAt"
    public static let imageGenerationModelID = "imageGenerationModelID"
    public static let videoGenerationModelID = "videoGenerationModelID"
    public static let loadToolsWhenNeeded = "loadToolsWhenNeeded"
    public static let holidayRegion = "holidayRegion"
    public static let notifyWhenScheduledTasksFinish = "notifyWhenScheduledTasksFinish"
    public static let toolPermissionMode = "toolPermissionMode"
    public static let voiceInputHotKey = "voiceInputHotKey"
    public static let quickEntryHotKey = "quickEntryHotKey"

    public func value<T>(forKey key: String, default defaultValue: T) -> T {
        return self.value(forKey: key) as? T ?? defaultValue
    }

    public func append<T>(forKey key: String, newElement: T) {
        var array: [T] = value(forKey: key, default: [])
        array.append(newElement)
        setValue(array, forKey: key)
    }
}

public enum UserDefaultSettings {
    public static let modelEvolutionEnabled = false
    public static let appearance = Appearance.system
    public static let automaticallyScrollToBottom = false
    public static let loadToolsWhenNeeded = true
    public static let holidayRegion = Locale.current.region?.identifier ?? ""
    public static let notifyWhenScheduledTasksFinish = false
    public static let toolPermissionMode = ToolPermissionMode.auto
    public static let language = Locale.defaultLanguage
    public static let skillDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".agents/skills")
}

public enum Appearance: String {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: Self { self }
}
