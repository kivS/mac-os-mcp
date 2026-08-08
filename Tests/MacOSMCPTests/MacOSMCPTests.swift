import AppKit
import MCP
import Testing
@testable import MacOSMCP

@Test
func packageBuilds() {
    #expect(Bool(true))
}

@Test
func exposesExpectedToolsAndAnnotations() {
    #expect(ToolCatalog.tools.map(\.name) == [
        "system_context",
        "system_resources",
        "applications_list",
        "whereami",
        "clipboard_read",
        "clipboard_write",
        "clipboard_history",
        "clipboard_history_clear",
        "screenshot_capture",
        "screenshot_select_area",
        "file_search",
        "shell_run",
        "applescript_run"
    ])
    #expect(ToolCatalog.tools.first { $0.name == "clipboard_write" }?.annotations.readOnlyHint == false)
    #expect(ToolCatalog.tools.first { $0.name == "system_context" }?.annotations.readOnlyHint == true)
    #expect(ToolCatalog.tools.first { $0.name == "shell_run" }?.annotations.openWorldHint == true)
    #expect(ToolCatalog.tools.first { $0.name == "shell_run" }?.annotations.destructiveHint == true)
    #expect(ToolCatalog.tools.first { $0.name == "shell_run" }?.description?.contains("automate system actions") == true)
    #expect(ToolCatalog.tools.first { $0.name == "applescript_run" }?.description?.contains("automate macOS applications") == true)
}

@Test
func commandExecutionValidatesInputs() throws {
    #expect(try CommandExecutionService.validatedScript("echo hello") == "echo hello")
    #expect(try CommandExecutionService.validatedArguments(["one", "two"]) == ["one", "two"])
    #expect(throws: CommandExecutionError.self) {
        try CommandExecutionService.validatedScript("  \n")
    }
    #expect(throws: CommandExecutionError.self) {
        try CommandExecutionService.validatedWorkingDirectory("/path/that/does/not/exist")
    }
}

@Test
func shellExecutionCapturesOutputAndExitStatus() async throws {
    let result = try await CommandExecutionService.runBash(
        script: "printf 'hello'; printf 'warning' >&2; exit 7",
        workingDirectory: FileManager.default.temporaryDirectory.path,
        timeoutSeconds: 5
    )

    #expect(result.stdout == "hello")
    #expect(result.stderr == "warning")
    #expect(result.exitCode == 7)
    #expect(!result.timedOut)
}

@Test
func shellExecutionTimesOut() async throws {
    let result = try await CommandExecutionService.runBash(
        script: "sleep 5",
        workingDirectory: FileManager.default.temporaryDirectory.path,
        timeoutSeconds: 1
    )

    #expect(result.timedOut)
    #expect(result.terminationReason == "uncaughtSignal")
}

@Test
func appleScriptExecutionReceivesArguments() async throws {
    let result = try await CommandExecutionService.runAppleScript(
        script: "on run argv\nreturn item 1 of argv\nend run",
        arguments: ["hello from AppleScript"],
        workingDirectory: FileManager.default.temporaryDirectory.path,
        timeoutSeconds: 5
    )

    #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "hello from AppleScript")
    #expect(result.stderr.isEmpty)
    #expect(result.exitCode == 0)
}

@Test
func fuzzyMatcherRanksExactPrefixAndSubsequenceMatches() {
    let exact = FileSearchService.fuzzyScore("octopus", in: "octopus")
    let prefix = FileSearchService.fuzzyScore("oct", in: "octopus project")
    let subsequence = FileSearchService.fuzzyScore("ocpr", in: "octopus project")
    let missing = FileSearchService.fuzzyScore("whale", in: "octopus project")

    #expect(exact == 1)
    #expect(prefix != nil)
    #expect(subsequence != nil)
    #expect(exact! > prefix!)
    #expect(prefix! > subsequence!)
    #expect(missing == nil)
}

@Test
func fileSearchDefaultsLoadEnvironmentAndAllowPerCallOverrides() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-os-mcp-defaults-\(UUID().uuidString)")
    let overrideRoot = root.appendingPathComponent("override")
    try FileManager.default.createDirectory(at: overrideRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let rootsData = try JSONEncoder().encode([root.path])
    let defaults = try FileSearchDefaults(environment: [
        FileSearchDefaults.rootsEnvironmentVariable: String(decoding: rootsData, as: UTF8.self),
        FileSearchDefaults.depthEnvironmentVariable: "3",
        FileSearchDefaults.kindEnvironmentVariable: "any"
    ])

    #expect(defaults.roots == [root.path])
    #expect(defaults.depth == 3)
    #expect(defaults.kind == .any)
    #expect(defaults.roots(overriddenBy: [overrideRoot.path]) == [overrideRoot.path])
    #expect(defaults.depth(overriddenBy: 7) == 7)
    #expect(try defaults.kind(overriddenBy: "file") == .file)
}

@Test
func fileSearchDefaultsUseBuiltInsWhenEnvironmentIsAbsent() throws {
    let defaults = try FileSearchDefaults(environment: [:])

    #expect(defaults.roots.isEmpty)
    #expect(defaults.depth == 1)
    #expect(defaults.kind == .directory)
}

@Test
func fileSearchDefaultsRejectMalformedEnvironmentValues() {
    #expect(throws: FileSearchDefaultsError.self) {
        try FileSearchDefaults(environment: [
            FileSearchDefaults.rootsEnvironmentVariable: "not-json"
        ])
    }
    #expect(throws: FileSearchDefaultsError.self) {
        try FileSearchDefaults(environment: [
            FileSearchDefaults.depthEnvironmentVariable: "65"
        ])
    }
    #expect(throws: FileSearchDefaultsError.self) {
        try FileSearchDefaults(environment: [
            FileSearchDefaults.kindEnvironmentVariable: "banana"
        ])
    }
}

@Test
func fileSearchUsesRootsKindsAndTokenizedFuzzyMatching() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-os-mcp-search-\(UUID().uuidString)")
    let match = root.appendingPathComponent("art/octopus-colouring-pages")
    let other = root.appendingPathComponent("archive/whale-assets")
    try FileManager.default.createDirectory(at: match, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let service = FileSearchService(cacheLifetime: 60, maximumIndexedItems: 100)
    let result = try await service.search(
        query: "oct col",
        roots: [root.path],
        kind: .directory,
        depth: 8,
        limit: 10,
        includeHidden: false,
        refresh: false
    )

    #expect(result.candidates.first?.path.hasSuffix("/art/octopus-colouring-pages") == true)
    #expect(result.candidates.first?.kind == .directory)
    #expect(result.indexedItemCount == 5)
    #expect(result.indexWasRebuilt)
}

@Test
func fileSearchDepthIncludesRootsAndStopsAtRequestedLevel() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("mac-os-mcp-depth-\(UUID().uuidString)")
    let immediate = root.appendingPathComponent("octopus-root")
    let nested = immediate.appendingPathComponent("octopus-nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let service = FileSearchService(cacheLifetime: 60, maximumIndexedItems: 100)
    let shallow = try await service.search(
        query: "octopus",
        roots: [root.path],
        kind: .directory,
        depth: 1,
        limit: 10,
        includeHidden: false,
        refresh: false
    )
    let rootsOnly = try await service.search(
        query: root.lastPathComponent,
        roots: [root.path],
        kind: .directory,
        depth: 0,
        limit: 10,
        includeHidden: false,
        refresh: false
    )
    let cached = try await service.search(
        query: "octopus",
        roots: [root.path],
        kind: .directory,
        depth: 1,
        limit: 10,
        includeHidden: false,
        refresh: false
    )

    #expect(shallow.candidates.contains { $0.path.hasSuffix("/octopus-root") })
    #expect(!shallow.candidates.contains { $0.path.hasSuffix("/octopus-root/octopus-nested") })
    #expect(rootsOnly.candidates.map(\.path) == rootsOnly.roots)
    #expect(shallow.depth == 1)
    #expect(!shallow.cacheHit)
    #expect(shallow.searchDurationMilliseconds >= shallow.rankingDurationMilliseconds)
    #expect(shallow.indexingDurationMilliseconds > 0)
    #expect(cached.cacheHit)
    #expect(cached.indexingDurationMilliseconds == 0)
}

@MainActor
@Test
func clipboardWriteAndHistoryUseConfiguredPasteboard() {
    let pasteboard = NSPasteboard(name: .init("mac-os-mcp-tests-\(UUID().uuidString)"))
    pasteboard.clearContents()
    let store = ClipboardStore(pasteboard: pasteboard)

    let written = store.write(text: "clipboard test")
    #expect(written.text == "clipboard test")
    #expect(store.history(limit: 20).entries.map(\.text) == ["clipboard test"])

    _ = store.clearHistory()
    #expect(store.history(limit: 20).entries.isEmpty)
    pasteboard.clearContents()
}
