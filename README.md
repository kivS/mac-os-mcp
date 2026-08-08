# mac-os-mcp

A native macOS context server for Model Context Protocol clients. It communicates
over stdio and exposes system context, running applications, windows, displays,
the pointer, Desktop items, screenshots, and narrowly scoped clipboard actions.

## Development

Run the debug server over stdio:

```sh
bin/dev
```

Build an optimized executable and install it at `~/mcps/mac-os-mcp`:

```sh
bin/build
```

Override the installation directory when needed:

```sh
MAC_OS_MCP_INSTALL_DIR=/some/other/directory bin/build
```

Configure an MCP client to launch the installed executable:

```json
{
  "command": "/Users/you/mcps/mac-os-mcp",
  "args": ["--stdio"],
  "env": {
    "MAC_OS_MCP_FILE_SEARCH_ROOTS": "[\"/Users/you/Projects\", \"~/Documents\"]",
    "MAC_OS_MCP_FILE_SEARCH_DEPTH": "2",
    "MAC_OS_MCP_FILE_SEARCH_KIND": "directory"
  }
}
```

The file-search environment variables are optional. `ROOTS` must be a JSON array
containing 1 through 20 existing directories, `DEPTH` must be from 0 through 64,
and `KIND` must be `directory`, `file`, or `any`. Values passed directly to a
`file_search` call override these defaults. Without either source, searches use
the home directory, depth 1, and directories.

The executable uses stdio exclusively for MCP messages. Operational diagnostics
must be written to stderr so they cannot corrupt the protocol stream.

## Tools

- `system_context`: Current date, time, time zone, locale, region, host, OS, and
  physical-location authorization context. It never opens a permission prompt.
- `system_resources`: Live hardware, CPU, memory, root disk, thermal, low-power,
  and battery telemetry. CPU utilization is measured over a short sampling window.
- `applications_list`: Running applications and the frontmost application. Pass
  `includeBackground: true` to include accessory and background-only processes.
- `whereami`: Frontmost application, meaningful visible windows ordered
  front-to-back, pointer location, displays, and a heuristic Desktop assessment.
- `clipboard_read`: Current clipboard text and available pasteboard types.
- `clipboard_write`: Replace the current clipboard with plain text.
- `clipboard_history`: Up to 20 text values observed during the current server
  process. macOS does not provide copies from before the process started.
- `clipboard_history_clear`: Clear this process's in-memory clipboard history.
- `screenshot_capture`: Capture a display, application window, or window as PNG.
  Output defaults to a maximum dimension of 2048 pixels to keep MCP responses
  responsive; request up to 8192 pixels with `maxPixelDimension` when needed.
- `screenshot_select_area`: Show macOS's native rectangle selector; drag and
  release to capture, or press Escape to cancel.
- `file_search`: Fuzzy-search local file and folder names and complete paths.
  It accepts environment-backed defaults, narrower per-call search roots, and a
  configurable `depth` from 0 through 64, and caches each native filesystem scan
  for 60 seconds. Results report total, indexing, and ranking durations in
  milliseconds along with cache-hit status.
- `shell_run`: Run an arbitrary non-interactive Bash script with an optional
  working directory and a timeout from 1 through 600 seconds.
- `applescript_run`: Run arbitrary AppleScript with optional arguments, working
  directory, and timeout. macOS may request Automation or Accessibility consent.

`shell_run` and `applescript_run` are intentionally unrestricted execution
tools. Scripts inherit the MCP server's environment and macOS user permissions;
the timeout and output limits protect server responsiveness, not system access.

Observation tools are read-only. Mutating tools such as `clipboard_write` are
annotated accordingly. Results include text/structured content, and screenshots
also include MCP image content. The server supplies usage and safety instructions
during MCP initialization.

## Inspector

Launch the web Inspector from the repository root:

```sh
npx @modelcontextprotocol/inspector ./bin/dev
```

For a browser-independent transport check, use Inspector CLI mode:

```sh
npx @modelcontextprotocol/inspector --cli ./bin/dev --method tools/list
npx @modelcontextprotocol/inspector --cli ./bin/dev \
  --method tools/call --tool-name whereami --tool-arg maxWindows=5
npx @modelcontextprotocol/inspector --cli ./bin/dev \
  --method tools/call --tool-name shell_run \
  --tool-arg 'script=open https://example.com'
```

Inspector 0.22.0 has a known web-proxy crash when its browser SSE connection is
replaced or disconnected. If `Error: Not connected` appears, close stale
Inspector tabs before restarting or use CLI mode. The stdio server can still be
healthy when this Inspector-layer error occurs.
