//
//  Connector.swift
//  Cedar
//

import AppKit
import Foundation
import ModelCraftKit

/// A Mac app that Cedar operates through the MCP server the app runs on the loopback interface.
nonisolated enum Connector: String, CaseIterable, Identifiable, Sendable {
    case arthub
    case cellar
    case container
    case ferry
    case keel
    case quaero
    case tuneStudio = "tunestudio"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .arthub: "Laurel"
        case .cellar: "Amber"
        case .container: "Hollow"
        case .ferry: "River"
        case .keel: "Acorn"
        case .quaero: "Hazel"
        case .tuneStudio: "Willow"
        }
    }

    var summary: LocalizedStringResource {
        switch self {
        case .arthub: "Browse and play the movies, TV shows, and music in your media library."
        case .cellar: "Search the pages, databases, and notes in your knowledge base."
        case .container: "Manage Linux containers, OCI images, networks, and volumes."
        case .ferry: "Browse and transfer files across S3, SFTP, FTP, WebDAV, and SMB."
        case .keel: "Browse and edit the keys in your Redis databases."
        case .quaero: "Query and inspect MySQL, PostgreSQL, SQLite, Milvus, and Qdrant databases."
        case .tuneStudio: "Put sung vocals on pitch and export the corrected audio."
        }
    }

    /// Prefixes each of the connector's tool descriptions, so the model can tell from the
    /// schema alone which requests the app's data answers without the user naming the app.
    var modelDescription: String {
        switch self {
        case .arthub:
            "Laurel is the user's media library on this Mac: the movies, TV shows, music, and videos they own. Use it when the user asks about their movies, shows, songs, or what is playing, even without naming Laurel."
        case .cellar:
            "Amber is the user's notes and personal knowledge base: the pages, documents, and databases they wrote. Use it when the user asks about something they noted, saved, or wrote down, or what they know about a topic, even without naming Amber."
        case .container:
            "Hollow is the user's Linux container runtime on this Mac: the local containers, OCI images, networks, and volumes they run. Use it when the user asks about their containers, container logs, OCI images, networks, or volumes, even without naming Hollow."
        case .ferry:
            "River is the user's remote file and object storage client: the S3 buckets, SFTP, FTP, WebDAV, and SMB servers they connected. Use it when the user asks about remote files, S3 objects, presigned download links, or uploading and downloading files on those servers, even without naming River."
        case .keel:
            "Acorn is the user's Redis client: the keys and values in the Redis databases they connected. Use it when the user asks about their Redis data, even without naming Acorn."
        case .quaero:
            "Hazel is the user's database client: the MySQL, PostgreSQL, SQLite, Milvus, and Qdrant databases they connected. Use it when the user asks about database schemas, SQL queries, table rows, or vector collections, even without naming Hazel."
        case .tuneStudio:
            "Willow is the user's vocal tuning app: it puts sung vocals on pitch and exports the corrected audio. Use it when the user wants a vocal recording tuned, even without naming Willow."
        }
    }

    var bundleID: String {
        switch self {
        case .arthub: "com.zhanghongshen.Arthub"
        case .cellar: "com.zhanghongshen.Cellar"
        case .container: "com.zhanghongshen.Container"
        case .ferry: "com.zhanghongshen.Ferry"
        case .keel: "com.zhanghongshen.Keel"
        case .quaero: "com.zhanghongshen.Quaero"
        case .tuneStudio: "com.zhanghongshen.TuneStudio"
        }
    }

    /// Rendered from the app's AppIcon.icon by `.scripts/render-connector-icons.sh`.
    var iconName: String { "Connectors/\(name)" }

    // Repository slugs are independent of the display names.
    var repository: String {
        switch self {
        case .arthub: "Arthub"
        case .cellar: "Cellar"
        case .container: "Container"
        case .ferry: "Ferry"
        case .keel: "Keel"
        case .quaero: "Quaero"
        case .tuneStudio: "TuneStudio"
        }
    }

    var releasesURL: URL {
        URL(string: "https://github.com/zhang-hongshen/\(repository)/releases/latest")!
    }

    /// Sandboxed apps write their Application Support files inside their container.
    private var isSandboxed: Bool {
        switch self {
        case .arthub, .container: false
        case .cellar, .ferry, .keel, .quaero, .tuneStudio: true
        }
    }

    var applicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    /// `{"url": "http://127.0.0.1:<port>/mcp", "token": "<bearer token>"}`, written by the app
    /// to `<its Application Support>/<bundle ID>/mcp.json` each time its server starts listening.
    var endpointFileURL: URL {
        let library = URL.homeDirectory.appending(path: "Library")
        let applicationSupport = isSandboxed
            ? library.appending(path: "Containers/\(bundleID)/Data/Library/Application Support")
            : library.appending(path: "Application Support")
        return applicationSupport.appending(path: "\(bundleID)/mcp.json")
    }

    /// The tool list cached at install time. Its presence is what makes the connector installed.
    var toolsFileURL: URL {
        URL.appSupportDirectory.appending(path: "Connectors/\(rawValue).json")
    }

    /// Model-visible tool names are `<connector>__<server tool name>`.
    var toolNamePrefix: String { "\(rawValue)__" }

    init?(toolName: String) {
        guard let connector = Self.allCases.first(where: { toolName.hasPrefix($0.toolNamePrefix) }) else {
            return nil
        }
        self = connector
    }

    var mcpServer: MCPServer {
        MCPServer(
            id: rawValue,
            name: name,
            modelDescription: modelDescription,
            cacheFileURL: toolsFileURL,
            unavailableMessage: String(localized: "\(name) is not accepting connections. Update \(name) and allow connections from other apps in its settings."),
            transport: .http { try await self.resolveEndpoint() })
    }

    var isInstalled: Bool {
        MCPTool.isInstalled(mcpServer)
    }

    var installedToolSummaries: [MCPTool.ToolSummary] {
        MCPTool.installedToolSummaries(of: mcpServer)
    }

    func install() async throws {
        try await MCPTool.install(mcpServer)
    }

    func uninstall() throws {
        try MCPTool.uninstall(mcpServer)
    }

    static func registerAll() {
        MCPTool.register(allCases.map(\.mcpServer))
    }

    private struct EndpointFile: Decodable {
        let url: URL
        let token: String
    }

    /// Launches the app when it is not running and waits for it to rewrite its endpoint file,
    /// so a file left behind by an earlier session is never used.
    private func resolveEndpoint() async throws -> MCPEndpoint {
        guard let applicationURL else {
            throw ConnectorError.applicationNotInstalled(name)
        }
        let path = endpointFileURL.path
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            let launchDate = Date()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
            var remainingChecks = 50
            while modificationDate(atPath: path) ?? .distantPast < launchDate {
                remainingChecks -= 1
                guard remainingChecks > 0 else {
                    throw ConnectorError.serverUnavailable(name)
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ConnectorError.serverUnavailable(name)
        }
        let endpoint = try JSONDecoder().decode(EndpointFile.self, from: data)
        return MCPEndpoint(url: endpoint.url, bearerToken: endpoint.token)
    }

    private func modificationDate(atPath path: String) -> Date? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return attributes?[.modificationDate] as? Date
    }
}

private nonisolated enum ConnectorError: LocalizedError {
    case applicationNotInstalled(String)
    case serverUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .applicationNotInstalled(let name):
            String(localized: "\(name) is not installed on this Mac.")
        case .serverUnavailable(let name):
            String(localized: "\(name) is not accepting connections. Update \(name) and allow connections from other apps in its settings.")
        }
    }
}
