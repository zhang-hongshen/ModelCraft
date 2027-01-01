//
//  ConnectorsView.swift
//  Cedar
//

import ModelCraftKit
import SwiftUI

struct ConnectorsView: View {

    @Environment(\.scenePhase) private var scenePhase
    @State private var applicationURLs: [Connector: URL] = [:]
    @State private var installedTools: [Connector: [MCPTool.ToolSummary]] = [:]
    @State private var installingConnectors: Set<Connector> = []
    @State private var failure: ConnectorFailure?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(Connector.allCases) { connector in
                    ConnectorCard(
                        connector: connector,
                        state: state(of: connector),
                        tools: installedTools[connector] ?? [],
                        onInstall: { install(connector) },
                        onRefresh: { install(connector) },
                        onUninstall: { uninstall(connector) })
                }
            }
            .padding()
        }
        .onAppear(perform: refresh)
        // An app downloaded from its releases page appears once the user comes back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        .alert(
            failure?.title ?? "",
            isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
    }

    private func state(of connector: Connector) -> ConnectorCard.InstallState {
        if installingConnectors.contains(connector) { return .installing }
        if installedTools[connector] != nil { return .installed }
        return applicationURLs[connector] == nil ? .applicationMissing : .notInstalled
    }

    private func refresh() {
        applicationURLs = Dictionary(uniqueKeysWithValues: Connector.allCases.compactMap { connector in
            connector.applicationURL.map { (connector, $0) }
        })
        installedTools = Dictionary(uniqueKeysWithValues: Connector.allCases.compactMap { connector in
            guard connector.isInstalled else { return nil }
            return (connector, connector.installedToolSummaries)
        })
    }

    private func install(_ connector: Connector) {
        installingConnectors.insert(connector)
        Task {
            defer { installingConnectors.remove(connector) }
            do {
                try await connector.install()
                installedTools[connector] = connector.installedToolSummaries
            } catch {
                failure = ConnectorFailure(
                    title: String(localized: "Couldn't Install \(connector.name)"),
                    message: error.localizedDescription)
            }
        }
    }

    private func uninstall(_ connector: Connector) {
        do {
            try connector.uninstall()
            installedTools.removeValue(forKey: connector)
        } catch {
            failure = ConnectorFailure(
                title: String(localized: "Couldn't Uninstall \(connector.name)"),
                message: error.localizedDescription)
        }
    }
}

private struct ConnectorFailure {
    let title: String
    let message: String
}

private struct ConnectorCard: View {

    enum InstallState {
        case applicationMissing
        case notInstalled
        case installing
        case installed
    }

    let connector: Connector
    let state: InstallState
    let tools: [MCPTool.ToolSummary]
    let onInstall: () -> Void
    let onRefresh: () -> Void
    let onUninstall: () -> Void

    @State private var showsTools = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ConnectorIcon(name: connector.iconName)

                VStack(alignment: .leading, spacing: 4) {
                    Text(connector.name)
                        .font(.title3)
                        .fontDesign(.rounded)
                        .fontWeight(.semibold)
                    Text(connector.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                InstallAction()
            }

            if showsTools, !tools.isEmpty {
                Divider()
                ConnectorToolList(tools: tools)
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(RoundedRectangle().fill(.surface))
        .onChange(of: state) { _, newState in
            if newState != .installed {
                showsTools = false
            }
        }
    }

    @ViewBuilder
    private func InstallAction() -> some View {
        switch state {
        case .applicationMissing:
            Button("Get \(connector.name)") {
                openURL(connector.releasesURL)
            }
            .help("Download \(connector.name) to install its connector.")
        case .notInstalled:
            Button("Install", action: onInstall)
                .buttonStyle(.borderedProminent)
        case .installing:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Installing")
        case .installed:
            HStack(spacing: 8) {
                if !tools.isEmpty {
                    Button {
                        withAnimation(.snappy) {
                            showsTools.toggle()
                        }
                    } label: {
                        Image(systemName: showsTools ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(showsTools ? "Hide Tools" : "Show Tools")
                }

                Button(action: onRefresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh Tools")

                Button("Uninstall", role: .destructive, action: onUninstall)
            }
        }
    }
}

private struct ConnectorToolList: View {

    let tools: [MCPTool.ToolSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(tools) { tool in
                HStack(spacing: 8) {
                    ToolAccessIcon(tool: tool)
                    Text(tool.title)
                        .font(.callout)
                    Spacer()
                    Text(verbatim: tool.name)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

private struct ToolAccessIcon: View {

    let tool: MCPTool.ToolSummary

    var body: some View {
        if tool.isReadOnly {
            Image(systemName: "eye")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityLabel("Read-only")
        } else if tool.isDestructive {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(width: 14)
                .accessibilityLabel("Destructive")
        } else {
            Image(systemName: "pencil")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityLabel("Requires approval")
        }
    }
}

private struct ConnectorIcon: View {

    let name: String

    var body: some View {
        Image(name)
            .resizable()
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview(traits: .preview) {
    ConnectorsView()
}
#endif
