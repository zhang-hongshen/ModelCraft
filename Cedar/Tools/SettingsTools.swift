import Foundation
import MLXLMCommon
import ModelCraftKit
import UserNotifications

nonisolated enum SettingsTools {
    static let allTools: [HostTool] = [
        readSettings,
        updateSettings,
    ]

    private static let imageModelIDs = ["sdxl-turbo"]
    private static let videoModelIDs = ["minimax-h3", "ltx-video"]
    /// Interface languages the app bundle is localized in.
    private static let languages = Bundle.main.localizations.filter { $0 != "Base" }

    private static let readSettings = HostTool(
        Tool<ReadSettingsInput, SettingsOutput>(
            name: "read_settings",
            description: "Read Cedar desktop settings: appearance (light, dark, or system), interface language with available languages, on-demand tool loading, scheduled-task notifications, local idle model evolution, selected image and video generation models, holiday region for workday schedules, custom skill directories, selected chat model, and current tool permission mode. This is read-only.",
            parameters: []
        ) { _ in
            await MainActor.run { Self.settingsOutput() }
        },
        isReadOnly: true,
        activity: .checkModelCraft,
        icon: "gearshape",
        running: "Reading settings",
        completed: "Read settings",
        failed: "Reading settings failed"
    )

    private static let updateSettings = HostTool(
        Tool<UpdateSettingsInput, SettingsOutput>(
            name: "update_settings",
            description: "Change Cedar desktop settings: appearance (light, dark, or system), interface language, on-demand tool loading, scheduled-task notifications, local idle model evolution, image/video generation model selection, and holiday region for workday schedules. Changes apply immediately and persist. Omit fields that stay unchanged. Permission mode and custom skill directories remain under user control. Returns all settings as they now are.",
            parameters: [
                .optional("appearance", type: .string, description: "`system` follows the macOS appearance; `light` or `dark` always uses that one.", extraProperties: ["enum": ["system", "light", "dark"]]),
                .optional("language", type: .string, description: "The interface language, as a localization code from read_settings.", extraProperties: ["enum": Self.languages]),
                .optional("load_tools_when_needed", type: .bool, description: "`true` starts each thread with essential tools and loads the others through search_tools; `false` offers every tool on every request. Applies from the next request."),
                .optional("notify_when_scheduled_tasks_finish", type: .bool, description: "`true` shows a macOS notification when a scheduled task's run completes or fails. Turning it on asks macOS for notification permission if the user has not answered yet."),
                .optional("model_evolution_enabled", type: .bool, description: "`true` enables local idle LoRA training from rated conversation replies; `false` pauses new training."),
                .optional("image_generation_model_id", type: .string, description: "Selected local image generation model.", extraProperties: ["enum": Self.imageModelIDs]),
                .optional("video_generation_model_id", type: .string, description: "Selected local video generation model.", extraProperties: ["enum": Self.videoModelIDs]),
                .optional("holiday_region", type: .string, description: "Two-letter ISO 3166-1 region code (such as `CN` or `US`) used for public holidays in workday schedules, or empty string `\"\"` to disable holiday lookup."),
            ]
        ) { input in
            try await MainActor.run {
                let appearance = try input.appearance.map { value in
                    guard let appearance = Appearance(rawValue: value) else {
                        throw SettingsToolError.invalidAppearance(value)
                    }
                    return appearance
                }
                if let language = input.language, !Self.languages.contains(language) {
                    throw SettingsToolError.invalidLanguage(language)
                }
                if let imageModel = input.imageGenerationModelID, !Self.imageModelIDs.contains(imageModel) {
                    throw SettingsToolError.invalidMediaModel(imageModel, available: Self.imageModelIDs)
                }
                if let videoModel = input.videoGenerationModelID, !Self.videoModelIDs.contains(videoModel) {
                    throw SettingsToolError.invalidMediaModel(videoModel, available: Self.videoModelIDs)
                }
                let normalizedRegion: String?
                if let rawRegion = input.holidayRegion {
                    let trimmed = rawRegion.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if !trimmed.isEmpty {
                        let isValid = trimmed.count == 2 && trimmed.allSatisfy { $0.isASCII && $0.isLetter }
                        guard isValid else {
                            throw SettingsToolError.invalidHolidayRegion(rawRegion)
                        }
                    }
                    normalizedRegion = trimmed
                } else {
                    normalizedRegion = nil
                }

                let settings = UserSettings.shared
                if let appearance { settings.appearance = appearance }
                if let language = input.language { settings.language = language }
                if let value = input.loadToolsWhenNeeded { settings.loadToolsWhenNeeded = value }
                if let value = input.notifyWhenScheduledTasksFinish {
                    settings.notifyWhenScheduledTasksFinish = value
                }
                if let enabled = input.modelEvolutionEnabled {
                    ModelEvolution.shared.setEnabled(enabled)
                }
                if let imageModel = input.imageGenerationModelID {
                    settings.imageGenerationModelID = imageModel
                }
                if let videoModel = input.videoGenerationModelID {
                    settings.videoGenerationModelID = videoModel
                }
                if let region = normalizedRegion {
                    HolidayStore.shared.region = region
                }
            }
            if input.notifyWhenScheduledTasksFinish == true {
                _ = try? await UNUserNotificationCenter.current()
                    .requestAuthorization(options: [.alert, .sound])
            }
            return await MainActor.run { Self.settingsOutput() }
        },
        isReadOnly: false,
        activity: .changeModelCraft,
        icon: "gearshape",
        running: "Changing settings",
        completed: "Changed settings",
        failed: "Settings change failed"
    )

    @MainActor
    private static func settingsOutput() -> SettingsOutput {
        let settings = UserSettings.shared
        let permissionMode = UserDefaults.modelCraft.string(forKey: UserDefaults.toolPermissionMode)
            .flatMap(ToolPermissionMode.init(rawValue:)) ?? UserDefaultSettings.toolPermissionMode
        return SettingsOutput(
            appearance: settings.appearance.rawValue,
            language: settings.language,
            availableLanguages: languages.map { code in
                LanguageOutput(
                    code: code,
                    name: Locale(identifier: code).localizedString(forLanguageCode: code) ?? code)
            },
            loadToolsWhenNeeded: settings.loadToolsWhenNeeded,
            notifyWhenScheduledTasksFinish: settings.notifyWhenScheduledTasksFinish,
            modelEvolutionEnabled: settings.modelEvolutionEnabled,
            imageGenerationModelID: settings.imageGenerationModelID,
            videoGenerationModelID: settings.videoGenerationModelID,
            holidayRegion: HolidayStore.shared.region,
            customSkillDirectories: settings.customSkillDirectories.map(\.path),
            selectedModelID: GlobalStore.shared.selectedModel?.id,
            permissionMode: permissionMode.rawValue)
    }
}

private nonisolated enum SettingsToolError: LocalizedError {
    case invalidAppearance(String)
    case invalidLanguage(String)
    case invalidMediaModel(String, available: [String])
    case invalidHolidayRegion(String)

    var errorDescription: String? {
        switch self {
        case .invalidAppearance(let value):
            "Unknown appearance `\(value)`. Use system, light, or dark."
        case .invalidLanguage(let value):
            "Cedar is not available in `\(value)`. Call read_settings for the available languages."
        case .invalidMediaModel(let value, let available):
            "Unknown media model `\(value)`. Choose one of: \(available.joined(separator: ", "))."
        case .invalidHolidayRegion(let value):
            "Invalid holiday region `\(value)`. Use a two-letter ISO region code such as CN or US, or an empty string."
        }
    }
}

private nonisolated struct ReadSettingsInput: Codable, Sendable {}

private nonisolated struct UpdateSettingsInput: Codable, Sendable {
    let appearance: String?
    let language: String?
    let loadToolsWhenNeeded: Bool?
    let notifyWhenScheduledTasksFinish: Bool?
    let modelEvolutionEnabled: Bool?
    let imageGenerationModelID: String?
    let videoGenerationModelID: String?
    let holidayRegion: String?

    enum CodingKeys: String, CodingKey {
        case appearance, language
        case loadToolsWhenNeeded = "load_tools_when_needed"
        case notifyWhenScheduledTasksFinish = "notify_when_scheduled_tasks_finish"
        case modelEvolutionEnabled = "model_evolution_enabled"
        case imageGenerationModelID = "image_generation_model_id"
        case videoGenerationModelID = "video_generation_model_id"
        case holidayRegion = "holiday_region"
    }
}

private nonisolated struct LanguageOutput: Codable, Sendable {
    let code: String
    let name: String
}

private nonisolated struct SettingsOutput: Codable, Sendable {
    let appearance: String
    let language: String
    let availableLanguages: [LanguageOutput]
    let loadToolsWhenNeeded: Bool
    let notifyWhenScheduledTasksFinish: Bool
    let modelEvolutionEnabled: Bool
    let imageGenerationModelID: String
    let videoGenerationModelID: String
    let holidayRegion: String
    let customSkillDirectories: [String]
    let selectedModelID: String?
    let permissionMode: String

    enum CodingKeys: String, CodingKey {
        case appearance, language
        case availableLanguages = "available_languages"
        case loadToolsWhenNeeded = "load_tools_when_needed"
        case notifyWhenScheduledTasksFinish = "notify_when_scheduled_tasks_finish"
        case modelEvolutionEnabled = "model_evolution_enabled"
        case imageGenerationModelID = "image_generation_model_id"
        case videoGenerationModelID = "video_generation_model_id"
        case holidayRegion = "holiday_region"
        case customSkillDirectories = "custom_skill_directories"
        case selectedModelID = "selected_model_id"
        case permissionMode = "permission_mode"
    }
}
