//
//  CommandTool.swift
//  ModelCraft
//
//  Created by Hongshen on 28/1/26.
//

import Foundation
import SwiftData

import MLXLMCommon

enum ProjectToolContext {
    @TaskLocal static var projectID: UUID?

    @MainActor
    static func otherProjectPaths() throws -> [URL] {
        let projects = try ModelContainer.shared.mainContext.fetch(Project.fetch())
        let paths = projects.filter { $0.id != projectID }.flatMap { project in
            project.resources + [project.workingDirectory].compactMap { $0 }
        }
        return Array(Set(paths.map { $0.standardizedFileURL.resolvingSymlinksInPath() }))
    }

    @TaskLocal static var workingDirectory: URL?
    /// `Thread.directory` of the running thread; bound by `AgentExecutor.run` for every turn.
    @TaskLocal static var threadDirectory: URL = .temporaryDirectory
    @TaskLocal static var readOnlyFiles: [URL] = []
}

enum CommandTool {

    static let allTools: [any ToolProtocol] = [
        executeCommand
    ]

    @discardableResult
    static func executeCommand(
        _ command: String
    ) async throws -> CommandResult {
        try Task.checkCancellation()
        if !ReadOnlyCommandPolicy.allows(command),
           ProjectToolContext.readOnlyFiles.contains(where: {
               command.contains($0.standardizedFileURL.path)
           }) {
            throw CommandToolError.readOnlyReference
        }

        let process = Process()
        let protectedPaths = try await ProjectToolContext.otherProjectPaths()
        if protectedPaths.isEmpty {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["sh", "-c", command]
        } else {
            // Enforce the boundary on the shell and its children after path resolution.
            var profile = "(version 1)(allow default)"
            var arguments: [String] = []
            for (index, url) in protectedPaths.enumerated() {
                let key = "PROJECT_\(index)"
                profile += "(deny file-read* file-write* (subpath (param \"\(key)\")))"
                arguments += ["-D", "\(key)=\(url.path)"]
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = arguments + ["-p", profile, "/usr/bin/env", "sh", "-c", command]
        }
        process.currentDirectoryURL = ProjectToolContext.workingDirectory ?? ProjectToolContext.threadDirectory
        
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        
        try process.run()

        let outputTask = Task.detached {
            try stdoutPipe.fileHandleForReading.readToEnd()
        }
        let errorTask = Task.detached {
            try stderrPipe.fileHandleForReading.readToEnd()
        }
        let terminationTask = Task.detached {
            process.waitUntilExit()
            return Int(process.terminationStatus)
        }

        return try await withTaskCancellationHandler {
            let outputData = try await outputTask.value
            let errorData = try await errorTask.value
            let exitCode = await terminationTask.value
            try Task.checkCancellation()

            let stdout = outputData.flatMap { String(data: $0, encoding: .utf8)} ?? ""
            let stderr = errorData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return CommandResult(stdout: stdout, stderr: stderr, exitCode: exitCode)
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForReading.close()
        }
    }
    
    static let executeCommand = Tool<ExecuteCommandInput, ExecuteCommandOutput>(
        name: "execute_command",
        description: "Run one shell command from the current project's working folder, or this thread's folder when there is no working folder. The command may read or modify files in the working folder and returns stdout, stderr, and the process exit code. Do not use it to write or edit file contents; use apply_patch for file changes. Other projects are unavailable to commands. Project reference files are read-only and must not be changed or deleted.",
        parameters: [
            .required("command", type: .string, description: "The complete command string passed to `sh -c`. Use paths relative to the current working folder or explicit absolute paths, include every required argument, and never modify a project reference file.")
        
        ]
    ) { input in
        
        let result = try await CommandTool.executeCommand(input.command)
        return ExecuteCommandOutput(
            stdout: result.stdout,
            stderr: result.stderr,
            exitCode: result.exitCode)
    }
}

struct CommandResult: Sendable {
    let stdout: String
    let stderr: String
    let exitCode: Int
}


struct ExecuteCommandInput: Codable {
    let command: String
}

struct ExecuteCommandOutput: Codable {
    let stdout: String
    let stderr: String
    let exitCode: Int
}

enum CommandToolError: LocalizedError {
    case readOnlyReference

    var errorDescription: String? {
        "Project reference files are read-only."
    }
}
