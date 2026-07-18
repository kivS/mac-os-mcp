import MCP

enum ToolCatalog {
    static let tools: [Tool] = [
        Tool(
            name: "system_context",
            title: "System Context",
            description: "Returns the Mac's current date, time, time zone, locale, region, OS, and location permission context. Physical coordinates are included only when macOS has already authorized location access.",
            inputSchema: emptyInputSchema,
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "system_resources",
            title: "System Resources",
            description: "Returns live macOS hardware and resource telemetry including OS version, uptime, CPU usage and load, memory usage, root disk usage, thermal state, low-power mode, and battery status.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "sampleDurationMilliseconds": .object([
                        "type": "integer",
                        "minimum": 100,
                        "maximum": 2000,
                        "description": "CPU sampling window in milliseconds. Defaults to 250."
                    ])
                ]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "applications_list",
            title: "List Applications",
            description: "Lists running macOS applications and identifies the frontmost application. By default, background-only processes are omitted.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "includeBackground": .object([
                        "type": "boolean",
                        "description": "Include accessory and background-only processes. Defaults to false."
                    ])
                ]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "whereami",
            title: "Where Am I?",
            description: "Returns a point-in-time view of what the user is likely looking at: frontmost application, visible windows ordered front-to-back, pointer location, displays, and a heuristic assessment of whether the Desktop is visible.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "maxWindows": .object([
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 50,
                        "description": "Maximum visible windows to return. Defaults to 10."
                    ])
                ]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "clipboard_read",
            title: "Read Clipboard",
            description: "Reads the current macOS clipboard text and reports its available pasteboard types. Clipboard contents can be sensitive.",
            inputSchema: emptyInputSchema,
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "clipboard_write",
            title: "Write Clipboard",
            description: "Replaces the current macOS clipboard with the supplied plain text.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "text": .object([
                        "type": "string",
                        "maxLength": 1_000_000,
                        "description": "Plain text to place on the clipboard."
                    ])
                ]),
                "required": .array(["text"]),
                "additionalProperties": false
            ]),
            annotations: mutatingAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "clipboard_history",
            title: "Clipboard History",
            description: "Returns up to 20 recent plain-text clipboard values observed while this mac-os-mcp process has been running. macOS does not expose earlier clipboard history.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "limit": .object([
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 20,
                        "description": "Maximum entries to return. Defaults to 20."
                    ])
                ]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "clipboard_history_clear",
            title: "Clear Clipboard History",
            description: "Clears the in-memory clipboard history held by this mac-os-mcp process. It does not change the current clipboard.",
            inputSchema: emptyInputSchema,
            annotations: mutatingAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "screenshot_capture",
            title: "Capture Screenshot",
            description: "Captures a display, application window, or specific window and returns a PNG image. Application capture selects the frontmost meaningful visible window for the requested application.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "target": .object([
                        "type": "string",
                        "enum": .array(["display", "application", "window"]),
                        "description": "The kind of content to capture."
                    ]),
                    "displayID": .object([
                        "type": "integer",
                        "description": "Display ID for display capture. Defaults to the main display."
                    ]),
                    "bundleIdentifier": .object([
                        "type": "string",
                        "description": "Bundle identifier for application capture. Defaults to the frontmost application when no application selector is supplied."
                    ]),
                    "processIdentifier": .object([
                        "type": "integer",
                        "description": "Process identifier for application capture."
                    ]),
                    "windowID": .object([
                        "type": "integer",
                        "description": "Required window identifier for window capture."
                    ]),
                    "showsCursor": .object([
                        "type": "boolean",
                        "description": "Include the pointer in display captures. Defaults to false."
                    ]),
                    "maxPixelDimension": .object([
                        "type": "integer",
                        "minimum": 256,
                        "maximum": 8192,
                        "description": "Maximum output width or height in pixels. Defaults to 2048 to keep MCP image responses responsive."
                    ])
                ]),
                "required": .array(["target"]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        ),
        Tool(
            name: "screenshot_select_area",
            title: "Select Screenshot Area",
            description: "Opens macOS's native area selector. The user drags and releases to confirm an area, or presses Escape to cancel. The confirmed area is returned as a PNG image.",
            inputSchema: .object([
                "type": "object",
                "properties": .object([
                    "timeoutSeconds": .object([
                        "type": "integer",
                        "minimum": 10,
                        "maximum": 300,
                        "description": "Time allowed for user selection. Defaults to 120 seconds."
                    ]),
                    "maxPixelDimension": .object([
                        "type": "integer",
                        "minimum": 256,
                        "maximum": 8192,
                        "description": "Maximum output width or height in pixels. Defaults to 2048."
                    ])
                ]),
                "additionalProperties": false
            ]),
            annotations: readOnlyAnnotations,
            outputSchema: objectOutputSchema
        )
    ]

    private static let emptyInputSchema: Value = .object([
        "type": "object",
        "properties": .object([:]),
        "additionalProperties": false
    ])

    private static let objectOutputSchema: Value = .object([
        "type": "object"
    ])

    private static let readOnlyAnnotations = Tool.Annotations(
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
    )

    private static let mutatingAnnotations = Tool.Annotations(
        readOnlyHint: false,
        destructiveHint: true,
        idempotentHint: true,
        openWorldHint: false
    )
}
