import Foundation

/// Names one tool: where it lives and its slug.
public struct ToolRef: Hashable, Sendable {
    public var scope: ToolScope
    public var slug: String

    public init(scope: ToolScope, slug: String) {
        self.scope = scope
        self.slug = slug
    }

    /// What the sidebar selects a tool by. Never a tmux session name, which all start with `ms-`.
    public var id: String { "tool:\(scope.projectID):\(slug)" }

    public init?(id: String) {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "tool", !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        self.init(scope: ToolScope(projectID: String(parts[1])), slug: String(parts[2]))
    }

    /// Stored in a run's tmux session, so the session can be traced back to its tool and run.
    public func template(run: String) -> String {
        "\(slug)/\(run)"
    }

    public static func parse(template: String, projectID: String) -> (ref: ToolRef, run: String)? {
        guard let slash = template.lastIndex(of: "/") else { return nil }
        let slug = template[..<slash]
        let run = template[template.index(after: slash)...]
        guard !slug.isEmpty, !run.isEmpty else { return nil }
        return (ToolRef(scope: ToolScope(projectID: projectID), slug: String(slug)), String(run))
    }
}

/// A tool as the sidebar shows it.
public struct ToolRow: Identifiable, Equatable, Sendable {
    public var ref: ToolRef
    public var name: String
    public var mode: ToolConfig.Mode
    public var isRunning: Bool
    /// Result items the user has not dismissed yet.
    public var newCount: Int
    /// The live sessions a session-mode tool has open.
    public var sessions: [SidebarItem]
    /// Whether the tool runs by itself.
    public var schedule: Schedule
    /// The most recent finished run produced nothing usable.
    public var lastRunFailed: Bool

    public enum Schedule: Equatable, Sendable {
        /// Only runs when the user starts it.
        case none
        case active
        /// Has a schedule, which the user has switched off for now.
        case paused
    }

    public var id: String { ref.id }

    public init(
        ref: ToolRef, name: String, mode: ToolConfig.Mode, isRunning: Bool, newCount: Int, sessions: [SidebarItem],
        schedule: Schedule = .none, lastRunFailed: Bool = false
    ) {
        self.ref = ref
        self.name = name
        self.mode = mode
        self.isRunning = isRunning
        self.newCount = newCount
        self.sessions = sessions
        self.schedule = schedule
        self.lastRunFailed = lastRunFailed
    }
}

/// One result item waiting for the user.
public struct ToolInboxEntry: Identifiable, Equatable, Sendable {
    /// What dismissing remembers it by.
    public var key: String
    public var runID: String
    public var date: Date
    public var item: ToolItem

    public var id: String { key }
}

/// What a tool's runs leave for the user to look at.
public enum ToolInbox {
    /// `runs` newest first. Something reported by several runs shows once, as the newest run worded it;
    /// dismissed items never show again.
    public static func entries(runs: [ToolRun], dismissed: Set<String>) -> [ToolInboxEntry] {
        var seen = dismissed
        var entries: [ToolInboxEntry] = []
        for run in runs {
            for (key, item) in zip(run.itemKeys, run.items) where seen.insert(key).inserted {
                entries.append(ToolInboxEntry(key: key, runID: run.id, date: run.finishedAt ?? run.startedAt, item: item))
            }
        }
        return entries
    }

    public static func newCount(runs: [ToolRun], dismissed: Set<String>) -> Int {
        entries(runs: runs, dismissed: dismissed).count
    }
}
