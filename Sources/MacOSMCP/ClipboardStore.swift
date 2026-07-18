import AppKit
import Foundation

@MainActor
final class ClipboardStore {
    private let pasteboard: NSPasteboard
    private var observedChangeCount: Int
    private var entries: [ClipboardHistoryEntry] = []
    private let maximumHistoryCount = 20

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        observedChangeCount = pasteboard.changeCount
        captureCurrentTextIfAvailable()
    }

    func poll() {
        guard pasteboard.changeCount != observedChangeCount else { return }
        observedChangeCount = pasteboard.changeCount
        captureCurrentTextIfAvailable()
    }

    func read() -> ClipboardSnapshot {
        poll()
        return .init(
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            changeCount: pasteboard.changeCount,
            text: pasteboard.string(forType: .string),
            availableTypes: pasteboard.types?.map(\.rawValue) ?? []
        )
    }

    func write(text: String) -> ClipboardSnapshot {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        observedChangeCount = pasteboard.changeCount
        record(text: text)
        return read()
    }

    func history(limit: Int) -> ClipboardHistorySnapshot {
        poll()
        return .init(
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            scope: "Current mac-os-mcp process only",
            capacity: maximumHistoryCount,
            entries: Array(entries.prefix(limit))
        )
    }

    func clearHistory() -> ClipboardHistorySnapshot {
        entries.removeAll()
        return history(limit: maximumHistoryCount)
    }

    private func captureCurrentTextIfAvailable() {
        guard let text = pasteboard.string(forType: .string) else { return }
        record(text: text)
    }

    private func record(text: String) {
        guard entries.first?.text != text else { return }
        entries.insert(
            .init(
                id: UUID(),
                capturedAt: ISO8601DateFormatter().string(from: Date()),
                text: text,
                characterCount: text.count
            ),
            at: 0
        )
        if entries.count > maximumHistoryCount {
            entries.removeLast(entries.count - maximumHistoryCount)
        }
    }
}

struct ClipboardSnapshot: Codable, Sendable {
    let capturedAt: String
    let changeCount: Int
    let text: String?
    let availableTypes: [String]
}

struct ClipboardHistorySnapshot: Codable, Sendable {
    let capturedAt: String
    let scope: String
    let capacity: Int
    let entries: [ClipboardHistoryEntry]
}

struct ClipboardHistoryEntry: Codable, Sendable {
    let id: UUID
    let capturedAt: String
    let text: String
    let characterCount: Int
}
