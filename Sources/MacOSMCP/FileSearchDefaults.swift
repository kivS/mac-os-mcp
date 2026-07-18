import Foundation

struct FileSearchDefaults: Sendable {
    static let rootsEnvironmentVariable = "MAC_OS_MCP_FILE_SEARCH_ROOTS"
    static let depthEnvironmentVariable = "MAC_OS_MCP_FILE_SEARCH_DEPTH"
    static let kindEnvironmentVariable = "MAC_OS_MCP_FILE_SEARCH_KIND"

    let roots: [String]
    let depth: Int
    let kind: FileSearchKind

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) throws {
        roots = try Self.parseRoots(
            environment[Self.rootsEnvironmentVariable],
            fileManager: fileManager
        )
        depth = try Self.parseDepth(environment[Self.depthEnvironmentVariable])
        kind = try Self.parseKind(environment[Self.kindEnvironmentVariable])
    }

    func roots(overriddenBy value: [String]?) -> [String] {
        value ?? roots
    }

    func depth(overriddenBy value: Int?) -> Int {
        value ?? depth
    }

    func kind(overriddenBy value: String?) throws -> FileSearchKind {
        guard let value else { return kind }
        guard let override = FileSearchKind(rawValue: value) else {
            throw FileSearchDefaultsError.invalidToolKind(value)
        }
        return override
    }

    private static func parseRoots(
        _ rawValue: String?,
        fileManager: FileManager
    ) throws -> [String] {
        guard let rawValue else { return [] }
        guard let data = rawValue.data(using: .utf8),
              let roots = try? JSONDecoder().decode([String].self, from: data)
        else {
            throw FileSearchDefaultsError.invalidRootsJSON
        }
        guard (1...20).contains(roots.count) else {
            throw FileSearchDefaultsError.invalidRootCount(roots.count)
        }

        for root in roots {
            guard !root.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw FileSearchDefaultsError.emptyRoot
            }
            let expanded = (root as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: expanded, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                throw FileSearchDefaultsError.invalidRoot(root)
            }
        }
        return roots
    }

    private static func parseDepth(_ rawValue: String?) throws -> Int {
        guard let rawValue else { return 1 }
        guard let depth = Int(rawValue), (0...64).contains(depth) else {
            throw FileSearchDefaultsError.invalidDepth(rawValue)
        }
        return depth
    }

    private static func parseKind(_ rawValue: String?) throws -> FileSearchKind {
        guard let rawValue else { return .directory }
        guard let kind = FileSearchKind(rawValue: rawValue) else {
            throw FileSearchDefaultsError.invalidKind(rawValue)
        }
        return kind
    }
}

enum FileSearchDefaultsError: LocalizedError {
    case invalidRootsJSON
    case invalidRootCount(Int)
    case emptyRoot
    case invalidRoot(String)
    case invalidDepth(String)
    case invalidKind(String)
    case invalidToolKind(String)

    var errorDescription: String? {
        switch self {
        case .invalidRootsJSON:
            "\(FileSearchDefaults.rootsEnvironmentVariable) must be a JSON array of strings."
        case let .invalidRootCount(count):
            "\(FileSearchDefaults.rootsEnvironmentVariable) must contain 1 through 20 paths; received \(count)."
        case .emptyRoot:
            "\(FileSearchDefaults.rootsEnvironmentVariable) must not contain an empty path."
        case let .invalidRoot(root):
            "Configured file search root does not exist or is not a directory: \(root)"
        case let .invalidDepth(value):
            "\(FileSearchDefaults.depthEnvironmentVariable) must be an integer from 0 through 64; received \(value)."
        case let .invalidKind(value):
            "\(FileSearchDefaults.kindEnvironmentVariable) must be directory, file, or any; received \(value)."
        case let .invalidToolKind(value):
            "kind must be directory, file, or any; received \(value)."
        }
    }
}
