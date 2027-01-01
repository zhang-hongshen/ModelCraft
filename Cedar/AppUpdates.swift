import AppKit
import Foundation
import Observation
import Sparkle
import SwiftUI

/// Owns the application's updater and reflects Sparkle's persisted preferences in the menu.
@MainActor
@Observable
final class AppUpdates {
    private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    private(set) var canCheck = false
    private(set) var installsAutomatically = false
    var isConfigured: Bool { controller != nil }

    init() {
        let bundle = Bundle.main
        guard let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32,
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil else {
            controller = nil
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = controller

        let updater = controller.updater
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        observations = [
            updater.observe(\.canCheckForUpdates, options: .new) { _, _ in refresh() },
            updater.observe(\.automaticallyChecksForUpdates, options: .new) { _, _ in refresh() },
            updater.observe(\.automaticallyDownloadsUpdates, options: .new) { _, _ in refresh() }
        ]
        self.refresh()
    }

    func checkForUpdates() {
        guard let updater = controller?.updater, updater.canCheckForUpdates else { return }
        NSApp.activate()
        updater.checkForUpdates()
    }

    func setAutomaticUpdates(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        if enabled {
            updater.automaticallyChecksForUpdates = true
            updater.automaticallyDownloadsUpdates = true
        } else {
            updater.automaticallyDownloadsUpdates = false
            updater.automaticallyChecksForUpdates = false
        }
        refresh()
    }

    private func refresh() {
        guard let updater = controller?.updater else { return }
        canCheck = updater.canCheckForUpdates
        installsAutomatically = updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
    }
}

/// Shows update controls for builds configured with a signed update feed.
struct AppUpdateMenu: View {
    let updates: AppUpdates

    var body: some View {
        if updates.isConfigured {
            Button("Check for Updates…", action: updates.checkForUpdates)
                .disabled(!updates.canCheck)
            Toggle("Automatic Updates", isOn: Binding(
                get: { updates.installsAutomatically },
                set: updates.setAutomaticUpdates
            ))
        }
    }
}
