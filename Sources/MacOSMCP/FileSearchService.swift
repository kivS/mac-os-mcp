import Foundation
import Darwin

enum FileSearchKind: String, Codable, Sendable {
    case directory
    case file
    case any
}

struct FileSearchCandidate: Codable, Sendable {
    let path: String
    let name: String
    let kind: FileSearchKind
    let score: Double
}

struct FileSearchSnapshot: Codable, Sendable {
    let query: String
    let roots: [String]
    let kind: FileSearchKind
    let depth: Int
    let candidates: [FileSearchCandidate]
    let indexedItemCount: Int
    let indexWasRebuilt: Bool
    let indexWasTruncated: Bool
    let inaccessibleItemCount: Int
    let cacheHit: Bool
    let searchDurationMilliseconds: Double
    let indexingDurationMilliseconds: Double
    let rankingDurationMilliseconds: Double
}

actor FileSearchService {
    private struct Entry: Sendable {
        let path: String
        let name: String
        let kind: FileSearchKind
        let normalizedPath: String
        let normalizedName: String
        let components: [String]
    }

    private struct CacheKey: Hashable, Sendable {
        let roots: [String]
        let includeHidden: Bool
        let kind: FileSearchKind
        let depth: Int
    }

    private struct Cache: Sendable {
        let createdAt: Date
        let entries: [Entry]
        let wasTruncated: Bool
        let inaccessibleItemCount: Int
    }

    private let fileManager: FileManager
    private let cacheLifetime: TimeInterval
    private let maximumIndexedItems: Int
    private var caches: [CacheKey: Cache] = [:]

    init(
        fileManager: FileManager = .default,
        cacheLifetime: TimeInterval = 60,
        maximumIndexedItems: Int = 250_000
    ) {
        self.fileManager = fileManager
        self.cacheLifetime = cacheLifetime
        self.maximumIndexedItems = maximumIndexedItems
    }

    func search(
        query: String,
        roots requestedRoots: [String],
        kind: FileSearchKind,
        depth: Int,
        limit: Int,
        includeHidden: Bool,
        refresh: Bool
    ) throws -> FileSearchSnapshot {
        let searchStarted = DispatchTime.now().uptimeNanoseconds
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw FileSearchError.emptyQuery
        }

        let roots = try canonicalRoots(requestedRoots)
        let key = CacheKey(
            roots: roots,
            includeHidden: includeHidden,
            kind: kind,
            depth: depth
        )
        let cached = caches[key]
        let shouldRebuild = refresh
            || cached == nil
            || Date().timeIntervalSince(cached!.createdAt) > cacheLifetime
        let indexingStarted = DispatchTime.now().uptimeNanoseconds
        let index = shouldRebuild
            ? buildIndex(
                roots: roots,
                includeHidden: includeHidden,
                kind: kind,
                depth: depth
            )
            : cached!
        let indexingFinished = DispatchTime.now().uptimeNanoseconds
        caches[key] = index

        let normalizedQuery = Self.normalize(query)
        let tokens = normalizedQuery.split(separator: " ").map(String.init)
        let rankingStarted = DispatchTime.now().uptimeNanoseconds
        var topCandidates: [FileSearchCandidate] = []
        topCandidates.reserveCapacity(limit)
        for entry in index.entries {
                guard let score = Self.score(entry: entry, tokens: tokens) else {
                    continue
                }
                let candidate = FileSearchCandidate(
                    path: entry.path,
                    name: entry.name,
                    kind: entry.kind,
                    score: (score * 10_000).rounded() / 10_000
                )
                Self.insert(candidate, intoTop: &topCandidates, limit: limit)
        }
        topCandidates.sort(by: Self.isBetter)
        let rankingFinished = DispatchTime.now().uptimeNanoseconds
        let searchFinished = DispatchTime.now().uptimeNanoseconds

        return FileSearchSnapshot(
            query: query,
            roots: roots,
            kind: kind,
            depth: depth,
            candidates: topCandidates,
            indexedItemCount: index.entries.count,
            indexWasRebuilt: shouldRebuild,
            indexWasTruncated: index.wasTruncated,
            inaccessibleItemCount: index.inaccessibleItemCount,
            cacheHit: !shouldRebuild,
            searchDurationMilliseconds: Self.milliseconds(searchStarted, searchFinished),
            indexingDurationMilliseconds: shouldRebuild
                ? Self.milliseconds(indexingStarted, indexingFinished)
                : 0,
            rankingDurationMilliseconds: Self.milliseconds(rankingStarted, rankingFinished)
        )
    }

    private func canonicalRoots(_ requestedRoots: [String]) throws -> [String] {
        let roots = requestedRoots.isEmpty ? [fileManager.homeDirectoryForCurrentUser.path] : requestedRoots
        var canonical: [String] = []

        for rawRoot in roots {
            let expanded = (rawRoot as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: Self.canonicalPath(expanded)).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue
            else {
                throw FileSearchError.invalidRoot(rawRoot)
            }
            if !canonical.contains(url.path) {
                canonical.append(url.path)
            }
        }

        return canonical.sorted()
    }

    private func buildIndex(
        roots: [String],
        includeHidden: Bool,
        kind requestedKind: FileSearchKind,
        depth: Int
    ) -> Cache {
        var entries: [Entry] = []
        var inaccessibleItemCount = 0
        var wasTruncated = false
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !includeHidden {
            options.insert(.skipsHiddenFiles)
        }

        rootLoop: for root in roots {
            if requestedKind == .directory || requestedKind == .any {
                let rootURL = URL(fileURLWithPath: root)
                let name = rootURL.lastPathComponent
                let normalizedPath = Self.normalize(root)
                entries.append(
                    Entry(
                        path: root,
                        name: name,
                        kind: .directory,
                        normalizedPath: normalizedPath,
                        normalizedName: Self.normalize(name),
                        components: normalizedPath.split(separator: "/").map(String.init)
                    )
                )
            }
            guard depth > 0 else { continue }

            guard let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: keys,
                options: options,
                errorHandler: { _, _ in
                    inaccessibleItemCount += 1
                    return true
                }
            ) else {
                inaccessibleItemCount += 1
                continue
            }

            for case let url as URL in enumerator {
                let itemDepth = enumerator.level
                if itemDepth > depth {
                    enumerator.skipDescendants()
                    continue
                }
                if entries.count >= maximumIndexedItems {
                    wasTruncated = true
                    break rootLoop
                }

                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isSymbolicLink != true
                else {
                    inaccessibleItemCount += 1
                    continue
                }

                let kind: FileSearchKind
                if values.isDirectory == true {
                    kind = .directory
                    if itemDepth == depth {
                        enumerator.skipDescendants()
                    }
                } else if values.isRegularFile == true {
                    kind = .file
                } else {
                    continue
                }
                guard requestedKind == .any || requestedKind == kind else {
                    continue
                }

                let path = url.path
                let name = url.lastPathComponent
                let normalizedPath = Self.normalize(path)
                entries.append(
                    Entry(
                        path: path,
                        name: name,
                        kind: kind,
                        normalizedPath: normalizedPath,
                        normalizedName: Self.normalize(name),
                        components: normalizedPath.split(separator: "/").map(String.init)
                    )
                )
            }
        }

        return Cache(
            createdAt: Date(),
            entries: entries,
            wasTruncated: wasTruncated,
            inaccessibleItemCount: inaccessibleItemCount
        )
    }

    private static func score(entry: Entry, tokens: [String]) -> Double? {
        var total = 0.0
        for token in tokens {
            let nameScore = fuzzyScore(token, in: entry.normalizedName).map { min(1, $0 + 0.12) }
            let componentScore = entry.components.compactMap { fuzzyScore(token, in: $0) }.max()
            let pathScore = fuzzyScore(token, in: entry.normalizedPath).map { $0 * 0.82 }
            guard let best = [nameScore, componentScore, pathScore].compactMap({ $0 }).max() else {
                return nil
            }
            total += best
        }

        let average = total / Double(tokens.count)
        let depthPenalty = min(0.12, Double(entry.components.count) * 0.003)
        return max(0, average - depthPenalty)
    }

    private static func insert(
        _ candidate: FileSearchCandidate,
        intoTop candidates: inout [FileSearchCandidate],
        limit: Int
    ) {
        if candidates.count < limit {
            candidates.append(candidate)
            var child = candidates.count - 1
            while child > 0 {
                let parent = (child - 1) / 2
                guard isWorse(candidates[child], than: candidates[parent]) else { break }
                candidates.swapAt(child, parent)
                child = parent
            }
            return
        }

        guard isBetter(candidate, candidates[0]) else { return }
        candidates[0] = candidate
        var parent = 0
        while true {
            let left = parent * 2 + 1
            guard left < candidates.count else { break }
            let right = left + 1
            var worseChild = left
            if right < candidates.count, isWorse(candidates[right], than: candidates[left]) {
                worseChild = right
            }
            guard isWorse(candidates[worseChild], than: candidates[parent]) else { break }
            candidates.swapAt(parent, worseChild)
            parent = worseChild
        }
    }

    private static func isBetter(
        _ left: FileSearchCandidate,
        _ right: FileSearchCandidate
    ) -> Bool {
        if left.score != right.score { return left.score > right.score }
        if left.path.count != right.path.count { return left.path.count < right.path.count }
        return left.path.localizedStandardCompare(right.path) == .orderedAscending
    }

    private static func isWorse(
        _ left: FileSearchCandidate,
        than right: FileSearchCandidate
    ) -> Bool {
        isBetter(right, left)
    }

    private static func canonicalPath(_ path: String) -> String {
        guard let resolved = path.withCString({ realpath($0, nil) }) else { return path }
        defer { free(resolved) }
        let utf8 = UnsafeRawPointer(resolved).assumingMemoryBound(to: UInt8.self)
        return String(decodingCString: utf8, as: UTF8.self)
    }

    private static func milliseconds(_ start: UInt64, _ end: UInt64) -> Double {
        (Double(end - start) / 1_000_000 * 1_000).rounded() / 1_000
    }

    static func fuzzyScore(_ query: String, in candidate: String) -> Double? {
        guard !query.isEmpty, !candidate.isEmpty else { return nil }
        if candidate == query { return 1 }
        if candidate.hasPrefix(query) {
            return 0.94 + 0.05 * Double(query.count) / Double(candidate.count)
        }
        if let range = candidate.range(of: query) {
            let offset = candidate.distance(from: candidate.startIndex, to: range.lowerBound)
            return 0.83 + 0.1 * Double(query.count) / Double(candidate.count)
                - min(0.08, Double(offset) * 0.004)
        }

        let queryCharacters = Array(query)
        let candidateCharacters = Array(candidate)
        var queryIndex = 0
        var firstMatch: Int?
        var previousMatch: Int?
        var consecutivePairs = 0

        for (index, character) in candidateCharacters.enumerated() where queryIndex < queryCharacters.count {
            if character == queryCharacters[queryIndex] {
                firstMatch = firstMatch ?? index
                if previousMatch == index - 1 { consecutivePairs += 1 }
                previousMatch = index
                queryIndex += 1
            }
        }

        guard queryIndex == queryCharacters.count,
              let firstMatch,
              let lastMatch = previousMatch
        else {
            return nil
        }

        let span = lastMatch - firstMatch + 1
        let density = Double(queryCharacters.count) / Double(span)
        let coverage = Double(queryCharacters.count) / Double(candidateCharacters.count)
        let consecutive = queryCharacters.count > 1
            ? Double(consecutivePairs) / Double(queryCharacters.count - 1)
            : 1
        let startBonus = firstMatch == 0 ? 0.08 : max(0, 0.05 - Double(firstMatch) * 0.005)
        return min(0.82, 0.38 + density * 0.2 + coverage * 0.12 + consecutive * 0.12 + startBonus)
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
    }
}

enum FileSearchError: LocalizedError {
    case emptyQuery
    case invalidRoot(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            "query must not be empty."
        case let .invalidRoot(root):
            "Search root does not exist or is not a directory: \(root)"
        }
    }
}
