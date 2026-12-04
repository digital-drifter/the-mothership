import CryptoKit
import Foundation

/// One run of a tool, as kept on disk.
public struct ToolRun: Codable, Equatable, Sendable, Identifiable {
    public enum Trigger: String, Codable, Sendable {
        case manual, interval, time
    }

    public var id: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var trigger: Trigger
    public var input: String?
    /// Why the run produced nothing usable; nil when it worked.
    public var failure: String?
    public var summary: String
    public var items: [ToolItem]
    public var costUSD: Double?
    public var denials: [String]
    /// The Claude Code session, which `claude --resume` can pick up.
    public var sessionID: String?

    public init(
        id: String, startedAt: Date, finishedAt: Date?, trigger: Trigger, input: String?, failure: String?,
        summary: String, items: [ToolItem], costUSD: Double?, denials: [String], sessionID: String?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.trigger = trigger
        self.input = input
        self.failure = failure
        self.summary = summary
        self.items = items
        self.costUSD = costUSD
        self.denials = denials
        self.sessionID = sessionID
    }

    /// What each item is known by, so the same thing from a later run is not shown or announced again:
    /// its own id, or without one, what it says.
    public var itemKeys: [String] {
        items.map { item in
            if let id = item.id { return "id:\(id)" }
            let digest = SHA256.hash(data: Data("\(item.title)\n\(item.body)".utf8))
            return "text:" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }
}

/// Keeps each tool's runs in a folder per run, under one folder per tool.
public struct ToolRunStore: Sendable {
    public static let defaultKeeping = 50

    public let directory: URL
    /// How many runs of each tool are kept.
    public let keeping: Int

    public init(directory: URL, keeping: Int = ToolRunStore.defaultKeeping) {
        self.directory = directory
        self.keeping = keeping
    }

    /// Sorts by time, and is safe in file and tmux session names.
    public static func newRunID(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date) + "-" + SessionName.randomID()
    }

    public func toolDirectory(tool: String, scope: ToolScope) -> URL {
        directory.appendingPathComponent(scope.projectID).appendingPathComponent(tool)
    }

    public func runDirectory(tool: String, scope: ToolScope, run: String) -> URL {
        toolDirectory(tool: tool, scope: scope).appendingPathComponent(run)
    }

    public func save(_ run: ToolRun, tool: String, scope: ToolScope) throws -> Void {
        let folder = runDirectory(tool: tool, scope: scope, run: run.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder.encode(run).write(to: folder.appendingPathComponent(Self.runFile), options: .atomic)
        prune(tool: tool, scope: scope)
    }

    /// Newest first. A run whose record can't be read (or isn't written yet) is left out.
    public func runs(tool: String, scope: ToolScope) -> [ToolRun] {
        runFolders(tool: tool, scope: scope).compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.runFile)) else { return nil }
            return try? Self.decoder.decode(ToolRun.self, from: data)
        }
        .sorted { $0.startedAt != $1.startedAt ? $0.startedAt > $1.startedAt : $0.id > $1.id }
    }

    public func dismissed(tool: String, scope: ToolScope) -> Set<String> {
        let file = toolDirectory(tool: tool, scope: scope).appendingPathComponent(Self.dismissedFile)
        guard let data = try? Data(contentsOf: file), let keys = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(keys)
    }

    public func setDismissed(_ keys: Set<String>, tool: String, scope: ToolScope) throws -> Void {
        let folder = toolDirectory(tool: tool, scope: scope)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(keys.sorted()).write(to: folder.appendingPathComponent(Self.dismissedFile), options: .atomic)
    }

    /// The folder an app-wide tool works in. A project's tool works in the project folder instead.
    public func workspace(tool: String) -> URL {
        directory.appendingPathComponent("_workspaces").appendingPathComponent(tool)
    }

    /// Removes everything kept for a tool.
    public func delete(tool: String, scope: ToolScope) -> Void {
        try? FileManager.default.removeItem(at: toolDirectory(tool: tool, scope: scope))
        if scope == .app { try? FileManager.default.removeItem(at: workspace(tool: tool)) }
    }

    /// Removes everything kept for the tools of a project that is being removed.
    public func delete(scope: ToolScope) -> Void {
        guard case .project = scope else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(scope.projectID))
    }

    /// Removes run folders that hold no record, which is what a live session leaves behind once it is
    /// closed. `keeping` names the runs whose sessions still exist.
    public func removeUnrecordedRuns(tool: String, scope: ToolScope, keeping: Set<String>) -> Void {
        for folder in runFolders(tool: tool, scope: scope) where !keeping.contains(folder.lastPathComponent) {
            if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.runFile).path) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    private static let runFile = "run.json"
    private static let dismissedFile = "dismissed.json"

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func runFolders(tool: String, scope: ToolScope) -> [URL] {
        let folder = toolDirectory(tool: tool, scope: scope)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    /// Drops the oldest finished runs beyond the limit, with everything in their folders.
    private func prune(tool: String, scope: ToolScope) -> Void {
        for old in runs(tool: tool, scope: scope).dropFirst(keeping) {
            try? FileManager.default.removeItem(at: runDirectory(tool: tool, scope: scope, run: old.id))
        }
    }
}
