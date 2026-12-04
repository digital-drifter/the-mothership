import Foundation
import Observation

@MainActor @Observable
public final class AppState {
    public private(set) var sections: [ProjectSection] = []
    /// The tools that belong to the app as a whole.
    public internal(set) var appTools: [ToolRow] = []
    /// Each tool's runs, newest first, by `ToolRef.id`.
    public internal(set) var toolRuns: [String: [ToolRun]] = [:]
    /// The result items the user dismissed, by `ToolRef.id`.
    public internal(set) var dismissedToolItems: [String: Set<String>] = [:]
    /// The stored projects and enabled agents, as last loaded.
    public private(set) var config = MothershipConfig.empty
    public var actionError: String?
    /// Called after a refresh with the sessions whose pane process was replaced since the last one.
    /// respawn-pane resets a pane without emitting output, so a view showing it must be re-seeded.
    @ObservationIgnored public var onRespawn: ((Set<String>) -> Void)?

    @ObservationIgnored let tmux: TmuxCommanding
    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored let shell: String
    @ObservationIgnored private let stopGracePeriod: Duration
    @ObservationIgnored private let signalProcessGroup: (Int32) -> Void
    @ObservationIgnored private let directoryExists: (String) -> Bool
    /// The clock that decides which agents count as busy.
    @ObservationIgnored let now: () -> Date
    @ObservationIgnored var panes: [PaneInfo] = []
    /// Tool sessions whose result is being read, so overlapping refreshes read each only once.
    @ObservationIgnored var collectingTools: Set<String> = []
    /// Called when a run that started by itself found things the user has not seen: the tool, its name
    /// and how many.
    @ObservationIgnored public var onToolItems: ((ToolRef, String, Int) -> Void)?
    /// When the scheduler last looked, so a set time is started once.
    @ObservationIgnored var lastToolTick: Date?
    @ObservationIgnored var isStartingDueTools = false
    /// The Claude Code command that tools run: a name for the login shell to find, or a full path.
    @ObservationIgnored var claudeCommand = "claude"
    /// Tools with a Run in flight, so a double click starts one run.
    @ObservationIgnored var startingTools: Set<String> = []
    @ObservationIgnored private var respawns = RespawnTracker()
    /// False until the store has been loaded; until then every command would look like an orphan.
    @ObservationIgnored var hasLoadedConfig = false
    /// False when an unreadable file could not be moved aside; saving would overwrite it.
    @ObservationIgnored private var canSave = true
    /// Refreshes overlap (the 1 s loop and actions); a list older than the one shown is discarded.
    @ObservationIgnored private var startedRefreshes = 0
    @ObservationIgnored private var appliedRefresh = 0
    /// Orphan command sessions with a kill in flight, so overlapping refreshes kill each only once.
    @ObservationIgnored private var killingOrphans: Set<String> = []
    /// Names handed out by in-flight creates, so concurrent creates never pick the same number.
    @ObservationIgnored private var pendingNames: [String: Set<String>] = [:]
    /// Command sessions with a Start in flight, so overlapping Starts create each session only once.
    @ObservationIgnored private var startingCommands: Set<String> = []
    @ObservationIgnored private var stoppingSessions: Set<String> = []

    public init(
        tmux: TmuxCommanding, store: ProjectStore, shell: String,
        stopGracePeriod: Duration = .seconds(5),
        signalProcessGroup: @escaping (Int32) -> Void = { _ = kill(-$0, SIGTERM) },
        directoryExists: @escaping (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        },
        now: @escaping () -> Date = Date.init
    ) {
        self.now = now
        self.tmux = tmux
        self.store = store
        self.shell = shell
        self.stopGracePeriod = stopGracePeriod
        self.signalProcessGroup = signalProcessGroup
        self.directoryExists = directoryExists
    }

    // MARK: - Config and polling

    /// The catalogue agents offered in every project's New Agent menu, in catalogue order.
    public var enabledAgents: [KnownAgent] {
        AgentCatalog.all.filter { config.enabledAgents.contains($0.id) }
    }

    public func isAgentEnabled(_ id: String) -> Bool {
        config.enabledAgents.contains(id)
    }

    /// Reads the store. An unreadable file shows its warning as the action error.
    public func load() -> Void {
        let loaded = store.load()
        config = loaded.config
        hasLoadedConfig = true
        canSave = loaded.canSave
        if let warning = loaded.warning { actionError = warning }
        loadToolRuns()
        rebuildSections()
    }

    public func refresh() async -> Void {
        startedRefreshes += 1
        let generation = startedRefreshes
        let listed: [PaneInfo]
        do {
            listed = try await tmux.listPanes()
        } catch {
            report(error)
            return
        }
        guard generation > appliedRefresh else { return }
        appliedRefresh = generation
        panes = listed
        rebuildSections()
        let respawned = respawns.update(panes)
        if !respawned.isEmpty { onRespawn?(respawned) }
        await killDeadOrphanCommands(listed)
        await collectTools(listed)
    }

    public func runAutostart() async -> Void {
        await refresh()
        for entry in AutostartPlanner.commandsToStart(config: config, panes: panes) {
            await start(commandSlug: entry.command.slug, projectSlug: entry.project.slug)
        }
    }

    // MARK: - Actions

    public func start(commandSlug: String, projectSlug: String) async -> Void {
        guard let project = config.projects.first(where: { $0.slug == projectSlug }),
              let command = project.commands.first(where: { $0.slug == commandSlug })
        else {
            actionError = "Unknown command: \(projectSlug)/\(commandSlug)"
            return
        }
        guard folderExists(project), let directory = commandDirectory(project, command) else { return }
        let session = SessionName.make(projectSlug: projectSlug, kind: .command, id: commandSlug)
        // `panes` only learns about a new session at the refresh below, so a second Start arriving
        // meanwhile (a double click, or Start right after Add) would try to create it again.
        guard !startingCommands.contains(session) else { return }
        startingCommands.insert(session)
        defer { startingCommands.remove(session) }
        do {
            if let existing = panes.first(where: { $0.sessionName == session }) {
                if existing.isDead {
                    try await tmux.respawn(session: session, directory: directory, command: [shell, "-lc", command.run])
                }
            } else {
                try await tmux.newSession(
                    name: session, directory: directory, command: [shell, "-lc", command.run],
                    metadata: SessionMetadata(project: projectSlug, kind: .command, name: command.name, template: ""))
            }
        } catch let error as TmuxError where error.isDuplicateSession {
            // Already running (started outside this app's view of tmux); nothing to do.
        } catch {
            report(error)
        }
        await refresh()
    }

    public func stop(sessionName: String) async -> Void {
        guard knows(sessionName) else { return }
        // A second Stop during the grace period (a double click) would interrupt the process again.
        guard !stoppingSessions.contains(sessionName) else { return }
        stoppingSessions.insert(sessionName)
        defer { stoppingSessions.remove(sessionName) }
        do {
            // The process being stopped; a process started during the grace period is left alone.
            let target = try await tmux.listPanes()
                .first { $0.sessionName == sessionName && !$0.isDead && $0.pid > 0 }?.pid
            try await tmux.interrupt(session: sessionName)
            try? await Task.sleep(for: stopGracePeriod)
            let current = try await tmux.listPanes()
            if let target,
               current.contains(where: { $0.sessionName == sessionName && !$0.isDead && $0.pid == target }) {
                signalProcessGroup(target)
            }
        } catch {
            report(error)
        }
        await refresh()
    }

    public func restart(sessionName: String) async -> Void {
        await respawn(sessionName)
    }

    public func relaunch(sessionName: String) async -> Void {
        await respawn(sessionName)
    }

    public func close(sessionName: String) async -> Void {
        guard knows(sessionName) else { return }
        do {
            try await tmux.killSession(sessionName)
            forgetSavedPlace(of: sessionName)
        } catch {
            report(error)
        }
        await refresh()
    }

    public func rename(sessionName: String, to name: String) async -> Void {
        guard knows(sessionName) else { return }
        do {
            try await tmux.setName(session: sessionName, name: DisplayName.clean(name))
        } catch {
            report(error)
        }
        await refresh()
    }

    @discardableResult
    public func newTerminal(projectSlug: String) async -> String? {
        await create(projectSlug: projectSlug, kind: .terminal, name: "Terminal \(nextNumber(prefix: "Terminal", in: projectSlug))", template: "", run: nil)
    }

    /// Starts a catalog agent under the given name, used as typed (trimmed). Returns its session name.
    @discardableResult
    public func newAgent(projectSlug: String, agentID: String, name: String) async -> String? {
        guard isAgentEnabled(agentID), let agent = AgentCatalog.all.first(where: { $0.id == agentID }) else {
            actionError = "Unknown agent: \(agentID)"
            return nil
        }
        let cleaned = Self.trimmed(name)
        guard !cleaned.isEmpty else {
            actionError = "Name can't be empty."
            return nil
        }
        return await create(projectSlug: projectSlug, kind: .agent, name: cleaned, template: agent.name, run: agent.run)
    }

    /// Kills the private tmux server. Returns false (and sets `actionError`) when that failed.
    @discardableResult
    public func stopAll() async -> Bool {
        var stopped = true
        do {
            try await tmux.killServer()
        } catch {
            report(error)
            stopped = false
        }
        await refresh()
        return stopped
    }

    // MARK: - Helpers

    private func create(projectSlug: String, kind: ItemKind, name: String, template: String, run: String?) async -> String? {
        guard let project = config.projects.first(where: { $0.slug == projectSlug }) else {
            actionError = "Unknown project: \(projectSlug)"
            return nil
        }
        guard folderExists(project) else { return nil }
        pendingNames[projectSlug, default: []].insert(name)
        defer { pendingNames[projectSlug]?.remove(name) }
        let session = SessionName.make(projectSlug: projectSlug, kind: kind, id: SessionName.randomID())
        let argv = run.map { [shell, "-lc", $0] } ?? [shell, "-l"]
        var result: String?
        do {
            try await tmux.newSession(
                name: session, directory: project.path, command: argv,
                metadata: SessionMetadata(project: projectSlug, kind: kind, name: name, template: template))
            result = session
        } catch {
            report(error)
        }
        await refresh()
        return result
    }

    private func nextNumber(prefix: String, in projectSlug: String) -> Int {
        let existing = sections.first(where: { $0.id == projectSlug })
            .map { ($0.agents + $0.terminals).map(\.displayName) } ?? []
        let highest = (existing + Array(pendingNames[projectSlug] ?? [])).compactMap { name -> Int? in
            guard name.hasPrefix(prefix + " ") else { return nil }
            return Int(name.dropFirst(prefix.count + 1))
        }.max() ?? 0
        return highest + 1
    }

    private func respawn(_ sessionName: String) async -> Void {
        guard knows(sessionName) else { return }
        if let slug = panes.first(where: { $0.sessionName == sessionName })?.project
            ?? sections.first(where: { ($0.agents + $0.commands + $0.terminals).contains { $0.id == sessionName } })?.id,
           let project = config.projects.first(where: { $0.slug == slug }),
           !folderExists(project) {
            return
        }
        do {
            if let (project, command) = configuredCommand(sessionName) {
                // Commands run what the config says now; agents and terminals rerun their original command.
                guard let directory = commandDirectory(project, command) else { return }
                try await tmux.respawn(session: sessionName, directory: directory, command: [shell, "-lc", command.run])
            } else {
                try await tmux.respawn(session: sessionName)
            }
        } catch {
            report(error)
        }
        await refresh()
    }

    /// Kills command sessions that are dead and no longer in the config. The sidebar hides them anyway;
    /// left alone they would pile up, and re-adding the command would show their old output.
    private func killDeadOrphanCommands(_ panes: [PaneInfo]) async -> Void {
        guard hasLoadedConfig else { return }
        let dead = panes.filter { $0.kind == .command && $0.isDead && !killingOrphans.contains($0.sessionName) }
        guard !dead.isEmpty else { return }
        // Built once per refresh: looking each dead pane up command by command was quadratic.
        let configured = Set(config.projects.flatMap { project in
            project.commands.map { SessionName.make(projectSlug: project.slug, kind: .command, id: $0.slug) }
        })
        let orphans = dead.filter { !configured.contains($0.sessionName) }
        for pane in orphans {
            killingOrphans.insert(pane.sessionName)
            defer { killingOrphans.remove(pane.sessionName) }
            do {
                try await tmux.killSession(pane.sessionName)
            } catch {
                report(error)
            }
        }
    }

    /// The config entry of a command session; nil for agents, terminals and orphan commands.
    private func configuredCommand(_ sessionName: String) -> (ProjectConfig, CommandConfig)? {
        for project in config.projects {
            if let command = project.commands.first(where: {
                SessionName.make(projectSlug: project.slug, kind: .command, id: $0.slug) == sessionName
            }) {
                return (project, command)
            }
        }
        return nil
    }

    private func knows(_ sessionName: String) -> Bool {
        let known = panes.contains { $0.sessionName == sessionName }
            || sections.contains { ($0.agents + $0.commands + $0.terminals).contains { $0.id == sessionName } }
        if !known { actionError = "Unknown session: \(sessionName)" }
        return known
    }

    func folderExists(_ project: ProjectConfig) -> Bool {
        guard directoryExists(project.path) else {
            actionError = "Folder not found: \(project.path)"
            return false
        }
        return true
    }

    /// The command's working directory, or nil (with `actionError` set) when it is missing.
    private func commandDirectory(_ project: ProjectConfig, _ command: CommandConfig) -> String? {
        let directory = project.workingDirectory(for: command)
        if directory != project.path, !directoryExists(directory) {
            actionError = "Folder not found: \(directory)"
            return nil
        }
        return directory
    }

    func report(_ error: Error) -> Void {
        if let tmuxError = error as? TmuxError {
            actionError = tmuxError.message.isEmpty ? "tmux failed (exit \(tmuxError.exitCode))" : tmuxError.message
        } else {
            actionError = String(describing: error)
        }
    }

    /// Kills every session, carrying on past failures. Sessions that are already gone count as killed;
    /// the first other error is reported.
    func killSessions(_ sessions: [String]) async -> Void {
        var firstError: Error?
        for session in sessions {
            do {
                try await tmux.killSessionIfPresent(session)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { report(firstError) }
    }

    func rebuildSections() -> Void {
        let counts = toolNewCounts()
        let working = Set(toolRuns.filter { $0.value.contains { $0.finishedAt == nil } }.keys)
        let failed = Set(toolRuns.filter { $0.value.first { $0.finishedAt != nil }?.failure != nil }.keys)
        sections = SidebarBuilder.build(
            config: config, panes: panes, now: Int(now().timeIntervalSince1970), newCounts: counts,
            workingTools: working, failedTools: failed)
        let rows = SidebarBuilder.toolRows(
            scope: .app, tools: config.tools, panes: panes, newCounts: counts, working: working, failed: failed)
        if rows != appTools { appTools = rows }
    }
}

// MARK: - Editing projects, commands and agents

extension AppState {
    /// Adds the folder as a project, or returns the slug of the project already using it.
    /// Returns nil when the config could not be saved.
    @discardableResult
    public func addProject(path: String) -> String? {
        let standardized = Self.standardized(path)
        if let existing = config.projects.first(where: { $0.path == standardized }) { return existing.slug }
        let name = DisplayName.clean(URL(fileURLWithPath: standardized).lastPathComponent)
        let slug = Slug.unique(name, fallback: "project", taken: Set(config.projects.map(\.slug)))
        let added = commit { $0.projects.append(ProjectConfig(slug: slug, name: name, path: standardized, commands: [])) }
        return added ? slug : nil
    }

    public func renameProject(slug: String, to name: String) -> Void {
        let cleaned = Self.trimmed(name)
        guard !cleaned.isEmpty else { return }
        commit { config in
            guard let index = config.projects.firstIndex(where: { $0.slug == slug }) else { return }
            config.projects[index].name = cleaned
        }
    }

    public func changeFolder(projectSlug: String, to path: String) -> Void {
        let standardized = Self.standardized(path)
        commit { config in
            guard let index = config.projects.firstIndex(where: { $0.slug == projectSlug }) else { return }
            config.projects[index].path = standardized
        }
    }

    /// Live sessions of the project, for the confirmation before removing it.
    public func runningSessionCount(projectSlug: String) -> Int {
        panes.filter { $0.project == projectSlug && !$0.isDead }.count
    }

    /// Forgets the project, then kills all of its sessions.
    public func removeProject(slug: String) async -> Void {
        guard commit({ $0.projects.removeAll { $0.slug == slug } }) else { return }
        forgetTools(inProject: slug)
        do {
            await killSessions(try await tmux.listPanes().filter { $0.project == slug }.map(\.sessionName))
        } catch {
            report(error)
        }
        await refresh()
    }

    /// What to store for a typed directory. Absolute and `~` paths inside the project become relative (blank
    /// for the project itself, so nil), so a project move keeps working; others are kept as typed.
    private static func storedDirectory(_ directory: String, projectPath: String?) -> String? {
        let cleaned = trimmed(directory)
        if cleaned.isEmpty { return nil }
        guard let projectPath, cleaned.hasPrefix("/") || cleaned.hasPrefix("~") else { return cleaned }
        let stored = RelativePath.storedDirectory(
            picked: ProjectConfig.resolve(directory: cleaned, projectPath: projectPath), projectPath: projectPath)
        if stored.isEmpty { return nil }
        return stored.hasPrefix("/") ? cleaned : stored
    }

    /// The message to show next to the form, or nil when the command can be saved.
    public func validateCommand(projectSlug: String, name: String, run: String, directory: String, editing commandSlug: String?) -> String? {
        let cleaned = Self.trimmed(name)
        if cleaned.isEmpty { return "Name can't be empty." }
        let others = config.projects.first { $0.slug == projectSlug }?.commands.filter { $0.slug != commandSlug } ?? []
        if others.contains(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) {
            return "A command named \u{201C}\(cleaned)\u{201D} already exists in this project."
        }
        if run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Command can't be empty." }
        if let project = config.projects.first(where: { $0.slug == projectSlug }),
           !Self.trimmed(directory).isEmpty {
            let resolved = ProjectConfig.resolve(directory: directory, projectPath: project.path)
            if resolved != project.path, !directoryExists(resolved) { return "Folder not found: \(resolved)" }
        }
        return nil
    }

    /// Saves the command without starting it. Returns its session name.
    @discardableResult
    public func addCommand(projectSlug: String, name: String, run: String, directory: String, autostart: Bool) async -> String? {
        if let problem = validateCommand(projectSlug: projectSlug, name: name, run: run, directory: directory, editing: nil) {
            actionError = problem
            return nil
        }
        guard let project = config.projects.first(where: { $0.slug == projectSlug }) else {
            actionError = "Unknown project: \(projectSlug)"
            return nil
        }
        let cleaned = Self.trimmed(name)
        let slug = Slug.unique(cleaned, fallback: "command", taken: Set(project.commands.map(\.slug)))
        let command = CommandConfig(
            slug: slug, name: cleaned, run: run.trimmingCharacters(in: .whitespacesAndNewlines), autostart: autostart,
            directory: Self.storedDirectory(directory, projectPath: project.path))
        guard commit({ config in
            guard let index = config.projects.firstIndex(where: { $0.slug == projectSlug }) else { return }
            config.projects[index].commands.append(command)
        }) else { return nil }
        return SessionName.make(projectSlug: projectSlug, kind: .command, id: slug)
    }

    /// Saves the changes. A running session picks up the new name at once; a new run line or directory applies on the next Start or Restart.
    public func editCommand(projectSlug: String, commandSlug: String, name: String, run: String, directory: String, autostart: Bool) async -> Void {
        if let problem = validateCommand(projectSlug: projectSlug, name: name, run: run, directory: directory, editing: commandSlug) {
            actionError = problem
            return
        }
        let cleaned = Self.trimmed(name)
        let trimmedRun = run.trimmingCharacters(in: .whitespacesAndNewlines)
        guard commit({ config in
            guard let index = config.projects.firstIndex(where: { $0.slug == projectSlug }),
                  let at = config.projects[index].commands.firstIndex(where: { $0.slug == commandSlug })
            else { return }
            config.projects[index].commands[at] = CommandConfig(
                slug: commandSlug, name: cleaned, run: trimmedRun, autostart: autostart,
                directory: Self.storedDirectory(directory, projectPath: config.projects[index].path))
        }) else { return }
        let session = SessionName.make(projectSlug: projectSlug, kind: .command, id: commandSlug)
        if panes.contains(where: { $0.sessionName == session }) {
            do {
                try await tmux.setName(session: session, name: cleaned)
            } catch {
                report(error)
            }
        }
        await refresh()
    }

    /// Forgets the command and kills its session if it has one.
    public func deleteCommand(projectSlug: String, commandSlug: String) async -> Void {
        guard commit({ config in
            guard let index = config.projects.firstIndex(where: { $0.slug == projectSlug }) else { return }
            config.projects[index].commands.removeAll { $0.slug == commandSlug }
        }) else { return }
        let session = SessionName.make(projectSlug: projectSlug, kind: .command, id: commandSlug)
        do {
            if try await tmux.listPanes().contains(where: { $0.sessionName == session }) {
                await killSessions([session])
            }
        } catch {
            report(error)
        }
        await refresh()
    }

    /// Turns a catalogue agent on or off. Running agents are left alone.
    public func setAgent(_ id: String, enabled: Bool) -> Void {
        guard AgentCatalog.all.contains(where: { $0.id == id }) else {
            actionError = "Unknown agent: \(id)"
            return
        }
        commit { config in
            config.enabledAgents.removeAll { $0 == id }
            if enabled { config.enabledAgents.append(id) }
        }
    }

    /// Starts an agent from a one-off command, without adding it to the list. Returns its session name.
    @discardableResult
    public func newCustomAgent(projectSlug: String, name: String, run: String) async -> String? {
        let cleaned = Self.trimmed(name)
        let command = run.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !command.isEmpty else {
            actionError = cleaned.isEmpty ? "Name can't be empty." : "Command can't be empty."
            return nil
        }
        return await create(projectSlug: projectSlug, kind: .agent, name: cleaned, template: cleaned, run: command)
    }

    // MARK: - Reordering

    /// Moves rows within one group of one project and saves the new order. `shown` is the group's row ids
    /// as the sidebar showed them when the drag happened (the live list can have changed since); nil means
    /// the current rows.
    public func move(
        kind: ItemKind, projectSlug: String, shown rendered: [String]? = nil, from source: IndexSet, to destination: Int
    ) -> Void {
        guard let section = sections.first(where: { $0.id == projectSlug && !$0.isOrphan }),
              config.projects.contains(where: { $0.slug == projectSlug })
        else { return }
        let shown: [String]
        switch kind {
        case .agent: shown = rendered ?? section.agents.map(\.id)
        case .command: shown = rendered ?? section.commands.map(\.id)
        case .terminal: shown = rendered ?? section.terminals.map(\.id)
        case .tool: return
        }
        let moved = SidebarOrder.moving(shown, from: source, to: destination)
        guard moved != shown, let project = config.projects.first(where: { $0.slug == projectSlug }) else { return }
        var commands = project.commands
        if kind == .command {
            // Rows of sessions whose command was deleted are in `moved` too; they are not stored.
            let position = Dictionary(moved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            commands = commands.enumerated().sorted { a, b in
                let pa = position[SessionName.make(projectSlug: projectSlug, kind: .command, id: a.element.slug)] ?? Int.max
                let pb = position[SessionName.make(projectSlug: projectSlug, kind: .command, id: b.element.slug)] ?? Int.max
                return pa != pb ? pa < pb : a.offset < b.offset
            }.map(\.element)
            guard commands != project.commands else { return }
        }
        commit { config in
            guard let index = config.projects.firstIndex(where: { $0.slug == projectSlug }) else { return }
            switch kind {
            case .agent: config.projects[index].agentOrder = moved
            case .terminal: config.projects[index].terminalOrder = moved
            case .command: config.projects[index].commands = commands
            case .tool: break
            }
        }
    }

    /// Drops a closed session from the saved order, so a later session reusing its name starts at the bottom.
    private func forgetSavedPlace(of sessionName: String) -> Void {
        guard config.projects.contains(where: { $0.agentOrder.contains(sessionName) || $0.terminalOrder.contains(sessionName) })
        else { return }
        // Housekeeping only: a name left behind is skipped when the sidebar is built, so a failed save
        // is not worth an error when the close itself worked.
        let errorBefore = actionError
        let saved = commit { config in
            for index in config.projects.indices {
                config.projects[index].agentOrder.removeAll { $0 == sessionName }
                config.projects[index].terminalOrder.removeAll { $0 == sessionName }
            }
        }
        if !saved { actionError = errorBefore }
    }

    // MARK: - Helpers

    /// Applies `change` to a copy of the config and saves it; the shown config only changes once the save worked.
    @discardableResult
    func commit(_ change: (inout MothershipConfig) -> Void) -> Bool {
        guard canSave else {
            actionError = "Changes can't be saved until the unreadable projects.json is fixed or removed."
            return false
        }
        var copy = config
        change(&copy)
        do {
            try store.save(copy)
        } catch {
            actionError = "Couldn't save projects.json: \(error.localizedDescription)"
            return false
        }
        config = copy
        rebuildSections()
        return true
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func trimmed(_ name: String) -> String {
        DisplayName.clean(name).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
