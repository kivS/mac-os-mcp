import Foundation
import Logging
import MCP
import ServiceLifecycle

private struct MCPService: Service {
    let server: Server
    let transport: any Transport

    func run() async throws {
        try await withTaskCancellationHandler {
            try await server.start(transport: transport)
            try await Task.sleep(for: .seconds(365 * 24 * 60 * 60 * 100))
        } onCancel: {
            Task {
                await server.stop()
            }
        }
    }

    func shutdown() async throws {
        await server.stop()
    }
}

@main
enum MacOSMCP {
    private static let instructions = """
        mac-os-mcp provides live context and actions on the user's Mac. Results are point-in-time snapshots; call tools again when freshness matters. Respect each tool's read-only and destructive annotations. Use system_context for date, time zone, locale, and location-permission context. Use system_resources for hardware, CPU, memory, disk, thermal, and battery telemetry. Use applications_list for running applications. Use whereami when the user's request depends on what they are currently looking at.

        Treat physical location and locale region as different concepts. Never infer physical location from locale alone. whereami uses supported macOS APIs and clearly labels heuristic fields such as Desktop visibility; do not present those fields as certain. Clipboard contents may contain secrets; read them only when relevant to the user's request, and call clipboard_write only when the user intends clipboard contents to change. screenshot_select_area opens an interactive overlay and should be used only when the user intends to select an area locally. Never guess between similarly ranked file_search paths. shell_run and applescript_run can perform arbitrary actions with the MCP server's macOS user permissions. Use them only for actions the user requested, avoid exposing secrets in scripts or output, and do not perform irreversible or destructive actions without clear user intent.
        """

    static func main() async throws {
        guard CommandLine.arguments.dropFirst().allSatisfy({ $0 == "--stdio" }) else {
            FileHandle.standardError.write(
                Data("Usage: mac-os-mcp [--stdio]\n".utf8)
            )
            throw Exit.invalidArguments
        }

        let logger = Logger(label: "dev.mac-os-mcp")
        let fileSearchDefaults: FileSearchDefaults
        do {
            fileSearchDefaults = try FileSearchDefaults()
        } catch {
            FileHandle.standardError.write(
                Data("File search configuration error: \(error.localizedDescription)\n".utf8)
            )
            throw Exit.invalidEnvironment
        }
        let fileSearchService = FileSearchService()
        let clipboardStore = await MainActor.run { ClipboardStore() }
        let clipboardMonitor = Task { @MainActor in
            while !Task.isCancelled {
                clipboardStore.poll()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { clipboardMonitor.cancel() }
        let server = Server(
            name: "mac-os-mcp",
            version: "0.1.0",
            title: "macOS Context",
            instructions: instructions,
            capabilities: .init(tools: .init(listChanged: false))
        )

        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: ToolCatalog.tools)
        }

        await server.withMethodHandler(CallTool.self) { params in
            switch params.name {
            case "system_context":
                return await ToolResponse.success(MacOSContext.systemContext())

            case "system_resources":
                let sampleDuration = params.arguments?["sampleDurationMilliseconds"]?.intValue
                    ?? 250
                guard (100...2_000).contains(sampleDuration) else {
                    return ToolResponse.failure(
                        "sampleDurationMilliseconds must be between 100 and 2000."
                    )
                }
                return ToolResponse.success(
                    await SystemResources.snapshot(
                        sampleDurationMilliseconds: sampleDuration
                    )
                )

            case "applications_list":
                let includeBackground = params.arguments?["includeBackground"]?.boolValue ?? false
                return await ToolResponse.success(
                    MacOSContext.applications(includeBackground: includeBackground)
                )

            case "whereami":
                let requestedLimit = params.arguments?["maxWindows"]?.intValue ?? 10
                guard (1...50).contains(requestedLimit) else {
                    return ToolResponse.failure("maxWindows must be between 1 and 50.")
                }
                return await ToolResponse.success(
                    MacOSContext.whereAmI(maxWindows: requestedLimit)
                )

            case "clipboard_read":
                return await ToolResponse.success(clipboardStore.read())

            case "clipboard_write":
                guard let text = params.arguments?["text"]?.stringValue else {
                    return ToolResponse.failure("text is required.")
                }
                guard text.count <= 1_000_000 else {
                    return ToolResponse.failure("text must not exceed 1,000,000 characters.")
                }
                return await ToolResponse.success(clipboardStore.write(text: text))

            case "clipboard_history":
                let limit = params.arguments?["limit"]?.intValue ?? 20
                guard (1...20).contains(limit) else {
                    return ToolResponse.failure("limit must be between 1 and 20.")
                }
                return await ToolResponse.success(clipboardStore.history(limit: limit))

            case "clipboard_history_clear":
                return await ToolResponse.success(clipboardStore.clearHistory())

            case "screenshot_capture":
                guard let targetName = params.arguments?["target"]?.stringValue,
                      let target = ScreenshotTarget(rawValue: targetName)
                else {
                    return ToolResponse.failure(
                        "target must be display, application, or window."
                    )
                }
                do {
                    let maxPixelDimension = params.arguments?["maxPixelDimension"]?.intValue
                        ?? 2_048
                    guard (256...8_192).contains(maxPixelDimension) else {
                        return ToolResponse.failure(
                            "maxPixelDimension must be between 256 and 8192."
                        )
                    }
                    let screenshot = try await ScreenCaptureService.capture(
                        target: target,
                        displayID: params.arguments?["displayID"]?.intValue.flatMap(UInt32.init),
                        bundleIdentifier: params.arguments?["bundleIdentifier"]?.stringValue,
                        processIdentifier: params.arguments?["processIdentifier"]?.intValue,
                        windowID: params.arguments?["windowID"]?.intValue.flatMap(UInt32.init),
                        showsCursor: params.arguments?["showsCursor"]?.boolValue ?? false,
                        maxPixelDimension: maxPixelDimension
                    )
                    return ToolResponse.image(
                        pngData: screenshot.pngData,
                        metadata: screenshot.metadata
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }

            case "screenshot_select_area":
                let timeout = params.arguments?["timeoutSeconds"]?.intValue ?? 120
                guard (10...300).contains(timeout) else {
                    return ToolResponse.failure("timeoutSeconds must be between 10 and 300.")
                }
                let maxPixelDimension = params.arguments?["maxPixelDimension"]?.intValue
                    ?? 2_048
                guard (256...8_192).contains(maxPixelDimension) else {
                    return ToolResponse.failure(
                        "maxPixelDimension must be between 256 and 8192."
                    )
                }
                do {
                    let screenshot = try await ScreenCaptureService.selectAndCaptureArea(
                        timeoutSeconds: timeout,
                        maxPixelDimension: maxPixelDimension
                    )
                    return ToolResponse.image(
                        pngData: screenshot.pngData,
                        metadata: screenshot.metadata
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }

            case "file_search":
                guard let query = params.arguments?["query"]?.stringValue else {
                    return ToolResponse.failure("query is required.")
                }
                guard query.count <= 500 else {
                    return ToolResponse.failure("query must not exceed 500 characters.")
                }
                let kind: FileSearchKind
                do {
                    kind = try fileSearchDefaults.kind(
                        overriddenBy: params.arguments?["kind"]?.stringValue
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }
                let limit = params.arguments?["limit"]?.intValue ?? 10
                guard (1...50).contains(limit) else {
                    return ToolResponse.failure("limit must be between 1 and 50.")
                }
                let requestedRoots = params.arguments?["roots"]?.arrayValue?
                    .compactMap(\.stringValue)
                let roots = fileSearchDefaults.roots(overriddenBy: requestedRoots)
                guard roots.count <= 20 else {
                    return ToolResponse.failure("roots must contain at most 20 paths.")
                }
                let depth = fileSearchDefaults.depth(
                    overriddenBy: params.arguments?["depth"]?.intValue
                )
                guard (0...64).contains(depth) else {
                    return ToolResponse.failure("depth must be between 0 and 64.")
                }
                do {
                    return ToolResponse.success(
                        try await fileSearchService.search(
                            query: query,
                            roots: roots,
                            kind: kind,
                            depth: depth,
                            limit: limit,
                            includeHidden: params.arguments?["includeHidden"]?.boolValue ?? false,
                            refresh: params.arguments?["refresh"]?.boolValue ?? false
                        )
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }

            case "shell_run":
                guard let script = params.arguments?["script"]?.stringValue else {
                    return ToolResponse.failure("script is required.")
                }
                let timeout = params.arguments?["timeoutSeconds"]?.intValue ?? 60
                guard (1...600).contains(timeout) else {
                    return ToolResponse.failure("timeoutSeconds must be between 1 and 600.")
                }
                do {
                    return ToolResponse.success(
                        try await CommandExecutionService.runBash(
                            script: script,
                            workingDirectory: params.arguments?["workingDirectory"]?.stringValue,
                            timeoutSeconds: timeout
                        )
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }

            case "applescript_run":
                guard let script = params.arguments?["script"]?.stringValue else {
                    return ToolResponse.failure("script is required.")
                }
                let timeout = params.arguments?["timeoutSeconds"]?.intValue ?? 60
                guard (1...600).contains(timeout) else {
                    return ToolResponse.failure("timeoutSeconds must be between 1 and 600.")
                }
                var arguments: [String] = []
                if let rawArguments = params.arguments?["arguments"] {
                    guard let values = rawArguments.arrayValue,
                          values.allSatisfy({ $0.stringValue != nil })
                    else {
                        return ToolResponse.failure("arguments must be an array of strings.")
                    }
                    arguments = values.compactMap(\.stringValue)
                }
                do {
                    return ToolResponse.success(
                        try await CommandExecutionService.runAppleScript(
                            script: script,
                            arguments: arguments,
                            workingDirectory: params.arguments?["workingDirectory"]?.stringValue,
                            timeoutSeconds: timeout
                        )
                    )
                } catch {
                    return ToolResponse.failure(error.localizedDescription)
                }

            default:
                return ToolResponse.failure("Unknown tool: \(params.name)")
            }
        }

        let service = MCPService(
            server: server,
            transport: StdioTransport(logger: logger)
        )
        let serviceGroup = ServiceGroup(
            services: [service],
            cancellationSignals: [.sigterm, .sigint],
            logger: logger
        )

        try await serviceGroup.run()
    }

    private enum Exit: Error {
        case invalidArguments
        case invalidEnvironment
    }
}
