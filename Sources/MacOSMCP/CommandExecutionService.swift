import Darwin
import Foundation

struct CommandExecutionResult: Codable, Sendable {
    let executor: String
    let workingDirectory: String
    let exitCode: Int32
    let terminationReason: String
    let timedOut: Bool
    let durationMilliseconds: Int
    let stdout: String
    let stderr: String
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
}

enum CommandExecutionService {
    static let maximumScriptLength = 100_000
    static let maximumArguments = 100
    static let maximumArgumentLength = 10_000
    static let maximumOutputBytes = 1_000_000

    static func runBash(
        script: String,
        workingDirectory: String?,
        timeoutSeconds: Int
    ) async throws -> CommandExecutionResult {
        let script = try validatedScript(script)
        let directory = try validatedWorkingDirectory(workingDirectory)
        return try await Task.detached {
            try execute(
                executor: "bash",
                executable: "/bin/bash",
                script: script,
                arguments: [],
                workingDirectory: directory,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    static func runAppleScript(
        script: String,
        arguments: [String],
        workingDirectory: String?,
        timeoutSeconds: Int
    ) async throws -> CommandExecutionResult {
        let script = try validatedScript(script)
        let arguments = try validatedArguments(arguments)
        let directory = try validatedWorkingDirectory(workingDirectory)
        return try await Task.detached {
            try execute(
                executor: "osascript",
                executable: "/usr/bin/osascript",
                script: script,
                arguments: arguments,
                workingDirectory: directory,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    static func validatedScript(_ script: String) throws -> String {
        guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommandExecutionError.emptyScript
        }
        guard script.count <= maximumScriptLength else {
            throw CommandExecutionError.scriptTooLong
        }
        return script
    }

    static func validatedArguments(_ arguments: [String]) throws -> [String] {
        guard arguments.count <= maximumArguments else {
            throw CommandExecutionError.tooManyArguments
        }
        guard arguments.allSatisfy({ $0.count <= maximumArgumentLength }) else {
            throw CommandExecutionError.argumentTooLong
        }
        return arguments
    }

    static func validatedWorkingDirectory(
        _ rawPath: String?,
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> String {
        let candidate = rawPath
            ?? environment["CONDUCTOR_WORKSPACE_PATH"]
            ?? fileManager.currentDirectoryPath
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4_096 else {
            throw CommandExecutionError.invalidWorkingDirectory(candidate)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw CommandExecutionError.invalidWorkingDirectory(expanded)
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func execute(
        executor: String,
        executable: String,
        script: String,
        arguments: [String],
        workingDirectory: String,
        timeoutSeconds: Int
    ) throws -> CommandExecutionResult {
        let fileManager = FileManager.default
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("mac-os-mcp-command-\(UUID().uuidString)")
        try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryDirectory) }

        let scriptURL = temporaryDirectory.appendingPathComponent(
            executor == "bash" ? "command.sh" : "command.applescript"
        )
        let stdoutURL = temporaryDirectory.appendingPathComponent("stdout")
        let stderrURL = temporaryDirectory.appendingPathComponent("stderr")
        try Data(script.utf8).write(to: scriptURL)
        fileManager.createFile(atPath: stdoutURL.path, contents: nil)
        fileManager.createFile(atPath: stderrURL.path, contents: nil)

        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [scriptURL.path] + arguments
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle

        let completion = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completion.signal() }
        let startedAt = Date()
        do {
            try process.run()
        } catch {
            throw CommandExecutionError.launchFailed(error.localizedDescription)
        }

        let timedOut = completion.wait(timeout: .now() + .seconds(timeoutSeconds)) == .timedOut
        if timedOut {
            process.terminate()
            if completion.wait(timeout: .now() + .seconds(2)) == .timedOut {
                Darwin.kill(process.processIdentifier, SIGKILL)
                completion.wait()
            }
        }

        try? stdoutHandle.close()
        try? stderrHandle.close()
        let stdout = try readOutput(at: stdoutURL)
        let stderr = try readOutput(at: stderrURL)
        let duration = max(0, Int(Date().timeIntervalSince(startedAt) * 1_000))

        return CommandExecutionResult(
            executor: executor,
            workingDirectory: workingDirectory,
            exitCode: process.terminationStatus,
            terminationReason: process.terminationReason == .exit ? "exit" : "uncaughtSignal",
            timedOut: timedOut,
            durationMilliseconds: duration,
            stdout: stdout.text,
            stderr: stderr.text,
            stdoutTruncated: stdout.truncated,
            stderrTruncated: stderr.truncated
        )
    }

    private static func readOutput(at url: URL) throws -> (text: String, truncated: Bool) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumOutputBytes + 1) ?? Data()
        let truncated = data.count > maximumOutputBytes
        return (
            String(decoding: data.prefix(maximumOutputBytes), as: UTF8.self),
            truncated
        )
    }
}

enum CommandExecutionError: LocalizedError {
    case emptyScript
    case scriptTooLong
    case tooManyArguments
    case argumentTooLong
    case invalidWorkingDirectory(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyScript:
            "script must not be empty."
        case .scriptTooLong:
            "script must not exceed \(CommandExecutionService.maximumScriptLength) characters."
        case .tooManyArguments:
            "arguments must contain at most \(CommandExecutionService.maximumArguments) values."
        case .argumentTooLong:
            "each argument must not exceed \(CommandExecutionService.maximumArgumentLength) characters."
        case let .invalidWorkingDirectory(path):
            "workingDirectory must be an existing directory: \(path)"
        case let .launchFailed(detail):
            "Could not launch command: \(detail)"
        }
    }
}
