//
//  Locale+.swift
//  ModelCraft
//
//  Created by Hongshen on 29/3/24.
//

import Foundation

extension Locale {
    public static var defaultLanguage: String {
        guard let language = Locale.preferredLanguages.first else {
            return (Bundle.main.localizations.first ?? "en")
        }
        if Bundle.main.localizations.contains(language) {
            return language
        }
        return (Bundle.main.localizations.first ?? "en")
    }
}
