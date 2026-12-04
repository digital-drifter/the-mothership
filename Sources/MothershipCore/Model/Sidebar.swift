import Foundation

public enum ItemStatus: Equatable, Sendable {
    case notStarted
    case running
    case exited(code: Int)
}

public struct SidebarItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var displayName: String
    public var status: ItemStatus
    public var isOrphan: Bool
    /// A running agent that printed something in the last few seconds, so it is probably working.
    public var isBusy: Bool

    public init(
        id: String, kind: ItemKind, displayName: String, status: ItemStatus, isOrphan: Bool, isBusy: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayName = displayName
        self.status = status
        self.isOrphan = isOrphan
        self.isBusy = isBusy
    }
}

public struct ProjectSection: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var path: String?
    public var isOrphan: Bool
    public var agents: [SidebarItem]
    public var commands: [SidebarItem]
    public var terminals: [SidebarItem]
    /// The project's tools, in the order they were added.
    public var tools: [ToolRow]

    public init(
        id: String, name: String, path: String?, isOrphan: Bool,
        agents: [SidebarItem], commands: [SidebarItem], terminals: [SidebarItem], tools: [ToolRow] = []
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isOrphan = isOrphan
        self.agents = agents
        self.commands = commands
        self.terminals = terminals
        self.tools = tools
    }
}

public enum SidebarBuilder {
    /// How recently an agent must have printed to count as busy.
    public static let busyWindowSeconds = 3

    /// `now` is epoch seconds, compared with each pane's `lastActivity`.
    public static func build(
        config: MothershipConfig, panes: [PaneInfo], now: Int = 0, newCounts: [String: Int] = [:],
        workingTools: Set<String> = [], failedTools: Set<String> = []
    ) -> [ProjectSection] {
        let busy = Set(panes.filter { pane in
            guard pane.kind == .agent, !pane.isDead, let last = pane.lastActivity else { return false }
            return now - last <= busyWindowSeconds
        }.map(\.sessionName))
        return sections(config: config, panes: panes).map { section in
            var section = section
            for index in section.agents.indices {
                section.agents[index].isBusy = busy.contains(section.agents[index].id)
            }
            if !section.isOrphan, let project = config.projects.first(where: { $0.slug == section.id }) {
                section.tools = toolRows(
                    scope: .project(project.slug), tools: project.tools, panes: panes, newCounts: newCounts,
                    working: workingTools, failed: failedTools)
            }
            return section
        }
    }

    /// One row per tool. `newCounts` is each tool's number of result items not yet dismissed, by `ToolRef.id`;
    /// `working` names the tools with a run under way, which shows before (and after) their session is listed.
    public static func toolRows(
        scope: ToolScope, tools: [ToolConfig], panes: [PaneInfo], newCounts: [String: Int], working: Set<String> = [],
        failed: Set<String> = []
    ) -> [ToolRow] {
        let scoped = panes.filter { $0.kind == .tool && $0.project == scope.projectID }
        return tools.map { tool in
            let ref = ToolRef(scope: scope, slug: tool.slug)
            let mine = scoped.filter { ToolRef.parse(template: $0.template, projectID: $0.project)?.ref == ref }
            // A background run's pane shows nothing (its output goes to a file), so only sessions are listed.
            let sessions = tool.mode == .session ? mine.sorted(by: ordered).map { item(from: $0, orphan: false) } : []
            return ToolRow(
                ref: ref, name: tool.name, mode: tool.mode,
                isRunning: mine.contains { !$0.isDead } || working.contains(ref.id),
                newCount: newCounts[ref.id] ?? 0, sessions: sessions, schedule: schedule(of: tool),
                lastRunFailed: failed.contains(ref.id))
        }
    }

    private static func schedule(of tool: ToolConfig) -> ToolRow.Schedule {
        let hasSchedule = tool.mode == .background
            && ((tool.intervalMinutes ?? 0) >= 1 || tool.times.contains { !$0.weekdays.isEmpty })
        guard hasSchedule else { return .none }
        return tool.isPaused ? .paused : .active
    }

    private static func sections(config: MothershipConfig, panes: [PaneInfo]) -> [ProjectSection] {
        let known = panes.filter { $0.kind != nil }
        var sections = config.projects.map { project -> ProjectSection in
            let projectPanes = known.filter { $0.project == project.slug }
            return section(
                id: project.slug, name: project.name, path: project.path, isOrphan: false,
                configCommands: project.commands, agentOrder: project.agentOrder,
                terminalOrder: project.terminalOrder, panes: projectPanes)
        }

        let configSlugs = Set(config.projects.map(\.slug))
        var orphanSlugs: [String] = []
        for pane in known where !configSlugs.contains(pane.project) && !orphanSlugs.contains(pane.project) {
            orphanSlugs.append(pane.project)
        }
        for slug in orphanSlugs {
            let orphan = section(
                id: slug, name: slug, path: nil, isOrphan: true, configCommands: [],
                panes: known.filter { $0.project == slug })
            if !(orphan.agents.isEmpty && orphan.commands.isEmpty && orphan.terminals.isEmpty) {
                sections.append(orphan)
            }
        }
        return sections
    }

    private static func section(
        id: String, name: String, path: String?, isOrphan: Bool,
        configCommands: [CommandConfig], agentOrder: [String] = [], terminalOrder: [String] = [],
        panes: [PaneInfo]
    ) -> ProjectSection {
        var commands: [SidebarItem] = configCommands.map { command in
            let sessionName = SessionName.make(projectSlug: id, kind: .command, id: command.slug)
            let pane = panes.first { $0.kind == .command && $0.sessionName == sessionName }
            return SidebarItem(
                id: sessionName, kind: .command, displayName: pane?.name ?? command.name,
                status: status(of: pane), isOrphan: false)
        }
        let configIDs = Set(commands.map(\.id))
        commands += panes.filter { $0.kind == .command && !configIDs.contains($0.sessionName) && !$0.isDead }
            .sorted(by: ordered)
            .map { item(from: $0, orphan: true) }

        return ProjectSection(
            id: id, name: name, path: path, isOrphan: isOrphan,
            agents: items(of: .agent, in: panes, saved: agentOrder), commands: commands,
            terminals: items(of: .terminal, in: panes, saved: terminalOrder))
    }

    /// The user's saved order first; sessions it does not name follow, oldest first.
    private static func items(of kind: ItemKind, in panes: [PaneInfo], saved: [String]) -> [SidebarItem] {
        let byCreation = panes.filter { $0.kind == kind }.sorted(by: ordered)
        guard !saved.isEmpty else { return byCreation.map { item(from: $0, orphan: false) } }
        let bySession = Dictionary(byCreation.map { ($0.sessionName, $0) }, uniquingKeysWith: { first, _ in first })
        return SidebarOrder.applying(saved, to: byCreation.map(\.sessionName))
            .compactMap { bySession[$0] }
            .map { item(from: $0, orphan: false) }
    }

    private static func ordered(_ a: PaneInfo, _ b: PaneInfo) -> Bool {
        a.created != b.created ? a.created < b.created : a.sessionName < b.sessionName
    }

    private static func item(from pane: PaneInfo, orphan: Bool) -> SidebarItem {
        SidebarItem(
            id: pane.sessionName, kind: pane.kind ?? .terminal, displayName: pane.name,
            status: status(of: pane), isOrphan: orphan)
    }

    private static func status(of pane: PaneInfo?) -> ItemStatus {
        guard let pane else { return .notStarted }
        return pane.isDead ? .exited(code: pane.deadStatus ?? 0) : .running
    }
}

public enum AutostartPlanner {
    public static func commandsToStart(
        config: MothershipConfig, panes: [PaneInfo]
    ) -> [(project: ProjectConfig, command: CommandConfig)] {
        // Commands without a live session: never started, or dead (start() respawns those).
        let live = Set(panes.filter { !$0.isDead }.map(\.sessionName))
        return config.projects.flatMap { project in
            project.commands
                .filter { $0.autostart }
                .filter { !live.contains(SessionName.make(projectSlug: project.slug, kind: .command, id: $0.slug)) }
                .map { (project: project, command: $0) }
        }
    }
}
