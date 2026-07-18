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
        "screenshot_select_area"
    ])
    #expect(ToolCatalog.tools.first { $0.name == "clipboard_write" }?.annotations.readOnlyHint == false)
    #expect(ToolCatalog.tools.first { $0.name == "system_context" }?.annotations.readOnlyHint == true)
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
