import Foundation

// MARK: - Tools

extension AppState {
    /// A background run with no session and no result after this long has been lost (the server was
    /// stopped, or the Mac restarted). Shorter would catch a run whose session isn't listed yet.
    static let lostRunGrace: TimeInterval = 15

    var runStore: ToolRunStore {
        ToolRunStore(directory: store.url.deletingLastPathComponent().appendingPathComponent("tool-runs"))
    }

    /// Where one run keeps its prompt, script and result.
    public func toolRunDirectory(_ ref: ToolRef, run: String) -> URL {
        runStore.runDirectory(tool: ref.slug, scope: ref.scope, run: run)
    }

    /// The result items of a tool that the user has not dismissed, newest first.
    public func inbox(for ref: ToolRef) -> [ToolInboxEntry] {
        ToolInbox.entries(runs: toolRuns[ref.id] ?? [], dismissed: dismissedToolItems[ref.id] ?? [])
    }

    // MARK: Editing

    /// The reason these can't be saved as a tool, or nil.
    public func validateTool(name: String, instructions: String) -> String? {
        if Self.trimmed(name).isEmpty { return "Name can't be empty." }
        if instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Instructions can't be empty." }
        return nil
    }

    /// Adds the tool, or replaces the one with the same slug. A tool without a slug is new and gets one
    /// from its name.
    @discardableResult
    public func saveTool(_ tool: ToolConfig, scope: ToolScope) -> ToolRef? {
        if let problem = validateTool(name: tool.name, instructions: tool.instructions) {
            actionError = problem
            return nil
        }
        if case .project(let slug) = scope, !config.projects.contains(where: { $0.slug == slug }) {
            actionError = "Unknown project: \(slug)"
            return nil
        }
        var saved = tool
        saved.name = Self.trimmed(tool.name)
        let existing = config.tools(in: scope)
        let isNew = saved.slug.isEmpty || !existing.contains { $0.slug == saved.slug }
        if isNew { saved.slug = Slug.unique(saved.name, fallback: "tool", taken: Set(existing.map(\.slug))) }
        let stored = saved
        guard commit({ config in
            Self.changeTools(in: &config, scope: scope) { tools in
                if let index = tools.firstIndex(where: { $0.slug == stored.slug }) {
                    tools[index] = stored
                } else {
                    tools.append(stored)
                }
            }
        }) else { return nil }
        rebuildSections()
        return ToolRef(scope: scope, slug: saved.slug)
    }

    /// Adds rules to what the tool may use without asking.
    public func allow(_ rules: [String], in ref: ToolRef) -> Void {
        guard var tool = config.tool(ref.slug, in: ref.scope) else { return }
        // Offered rules come from what a run attempted; anything that could be read as several rules is dropped.
        tool.allow = ToolPermissions.adding(rules.filter(ToolPermissions.isSingleRule), to: tool.allow)
        saveTool(tool, scope: ref.scope)
    }

    /// Removes the tool, ends its sessions and deletes its runs.
    public func deleteTool(_ ref: ToolRef) async -> Void {
        guard commit({ config in
            Self.changeTools(in: &config, scope: ref.scope) { tools in tools.removeAll { $0.slug == ref.slug } }
        }) else { return }
        await killSessions(sessions(of: ref, in: panes).map(\.sessionName))
        runStore.delete(tool: ref.slug, scope: ref.scope)
        toolRuns[ref.id] = nil
        dismissedToolItems[ref.id] = nil
        await refresh()
    }

    private static func changeTools(
        in config: inout MothershipConfig, scope: ToolScope, _ change: (inout [ToolConfig]) -> Void
    ) -> Void {
        switch scope {
        case .app:
            change(&config.tools)
        case .project(let slug):
            guard let index = config.projects.firstIndex(where: { $0.slug == slug }) else { return }
            change(&config.projects[index].tools)
        }
    }

    // MARK: Running

    /// Starts a run and returns its session name. A background tool that is already running is left alone.
    @discardableResult
    public func runTool(_ ref: ToolRef, input: String?, trigger: ToolRun.Trigger = .manual) async -> String? {
        guard let tool = config.tool(ref.slug, in: ref.scope) else {
            actionError = "Unknown tool: \(ref.slug)"
            return nil
        }
        let isBackground = tool.mode == .background
        // A second Run arriving while the first is still being set up (a double click) starts nothing.
        guard !startingTools.contains(ref.id) else { return nil }
        if isBackground, (toolRuns[ref.id] ?? []).contains(where: { $0.finishedAt == nil }) { return nil }
        startingTools.insert(ref.id)
        defer { startingTools.remove(ref.id) }

        let started = now()
        let errorBefore = actionError
        let run = ToolRunStore.newRunID(at: started)
        let folder = toolRunDirectory(ref, run: run)
        let typed = input.map(Self.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        let lastRun = (toolRuns[ref.id] ?? []).first { $0.failure == nil && $0.finishedAt != nil }?.startedAt
        let workingDirectory: String
        do {
            workingDirectory = try self.workingDirectory(for: ref)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let prompt = ToolPrompt.build(
                tool: tool, input: typed, lastRun: lastRun, now: started, connections: config.connections)
            try Data(prompt.utf8).write(to: folder.appendingPathComponent(ToolScript.promptFile))
            let script = ToolScript.make(
                tool: tool, runDirectory: folder.path, workingDirectory: workingDirectory, claude: claudeCommand)
            try Data(script.utf8).write(to: folder.appendingPathComponent(ToolScript.scriptFile))
        } catch {
            let message = (error as? ToolStartError)?.message ?? "Could not prepare the run: \(error.localizedDescription)"
            guard trigger != .manual, isBackground else {
                actionError = message
                return nil
            }
            // Nobody asked for this run just now, so no banner; and it is recorded, or the schedule would
            // try again on every tick.
            actionError = errorBefore
            let failed = ToolRun(
                id: run, startedAt: started, finishedAt: started, trigger: trigger, input: nil, failure: message,
                summary: "", items: [], costUSD: nil, denials: [], sessionID: nil)
            store(failed, for: ref)
            pauseIfFailingRepeatedly(ref)
            rebuildSections()
            return nil
        }

        var record = ToolRun(
            id: run, startedAt: started, finishedAt: nil, trigger: trigger, input: typed, failure: nil, summary: "",
            items: [], costUSD: nil, denials: [], sessionID: nil)
        if isBackground {
            store(record, for: ref)
            rebuildSections()
        } else {
            // A live session leaves no record; the folders of sessions since closed are cleared here.
            let open = Set(sessions(of: ref, in: panes).compactMap {
                ToolRef.parse(template: $0.template, projectID: $0.project)?.run
            })
            runStore.removeUnrecordedRuns(tool: ref.slug, scope: ref.scope, keeping: open.union([run]))
        }

        let session = SessionName.make(projectSlug: ref.scope.projectID, kind: .tool, id: "\(ref.slug)-\(run)")
        let scriptPath = folder.appendingPathComponent(ToolScript.scriptFile).path
        var result: String? = session
        do {
            // Through the login shell, like agents, so `claude` is found the way the user's terminal finds it.
            try await tmux.newSession(
                name: session, directory: workingDirectory, command: [shell, "-lc", "sh \(ToolScript.quote(scriptPath))"],
                metadata: SessionMetadata(
                    project: ref.scope.projectID, kind: .tool, name: tool.name, template: ref.template(run: run)))
        } catch {
            report(error)
            if isBackground {
                record.failure = actionError ?? "Could not start the run."
                record.finishedAt = now()
                store(record, for: ref)
            }
            result = nil
        }
        await refresh()
        return result
    }

    /// Starts every tool whose interval has passed or whose set time has come. The app calls this every
    /// few seconds while it is open.
    public func runDueTools() async -> Void {
        guard hasLoadedConfig, !isStartingDueTools else { return }
        isStartingDueTools = true
        defer { isStartingDueTools = false }
        let moment = now()
        let previous = lastToolTick
        lastToolTick = moment
        let tools = allToolRefs().compactMap { ref in config.tool(ref.slug, in: ref.scope).map { (ref: ref, tool: $0) } }
        let lastStart = toolRuns.compactMapValues { $0.map(\.startedAt).max() }
        let running = Set(toolRuns.filter { $0.value.contains { $0.finishedAt == nil } }.keys).union(startingTools)
        for (ref, trigger) in ToolScheduler.due(
            tools: tools, lastStart: lastStart, running: running, previousTick: previous, now: moment) {
            // Starting the tools before this one took a moment; it may have been paused or deleted since.
            guard let current = config.tool(ref.slug, in: ref.scope), !current.isPaused else { continue }
            await runTool(ref, input: nil, trigger: trigger)
        }
    }

    /// Switches a tool's own schedule off or back on. Running it by hand always works.
    public func setPaused(_ paused: Bool, for ref: ToolRef) -> Void {
        guard var tool = config.tool(ref.slug, in: ref.scope), tool.isPaused != paused else { return }
        tool.isPaused = paused
        saveTool(tool, scope: ref.scope)
    }

    /// Ends the tool's running sessions. A background run that was under way is recorded as stopped.
    public func stopTool(_ ref: ToolRef) async -> Void {
        await killSessions(sessions(of: ref, in: panes).filter { !$0.isDead }.map(\.sessionName))
        for var run in toolRuns[ref.id] ?? [] where run.finishedAt == nil {
            run.failure = "Stopped."
            run.finishedAt = now()
            store(run, for: ref)
        }
        await refresh()
    }

    public func dismiss(_ key: String, in ref: ToolRef) -> Void {
        setDismissed((dismissedToolItems[ref.id] ?? []).union([key]), in: ref)
    }

    public func dismissAll(in ref: ToolRef) -> Void {
        setDismissed((dismissedToolItems[ref.id] ?? []).union(inbox(for: ref).map(\.key)), in: ref)
    }

    private func setDismissed(_ keys: Set<String>, in ref: ToolRef) -> Void {
        dismissedToolItems[ref.id] = keys
        do {
            try runStore.setDismissed(keys, tool: ref.slug, scope: ref.scope)
        } catch {
            actionError = "Could not save: \(error.localizedDescription)"
        }
        rebuildSections()
    }

    // MARK: Collecting

    /// Reads what is on disk for every tool in the config. Called once the config is loaded.
    func loadToolRuns() -> Void {
        let runStore = runStore
        var runs: [String: [ToolRun]] = [:]
        var dismissed: [String: Set<String>] = [:]
        for ref in allToolRefs() {
            runs[ref.id] = runStore.runs(tool: ref.slug, scope: ref.scope)
            dismissed[ref.id] = runStore.dismissed(tool: ref.slug, scope: ref.scope)
        }
        toolRuns = runs
        dismissedToolItems = dismissed
    }

    func toolNewCounts() -> [String: Int] {
        toolRuns.reduce(into: [:]) { counts, entry in
            counts[entry.key] = ToolInbox.newCount(runs: entry.value, dismissed: dismissedToolItems[entry.key] ?? [])
        }
    }

    /// Reads the result of every background run whose session has ended, and closes that session. Also
    /// gives up on runs whose session is gone without a result.
    func collectTools(_ listed: [PaneInfo]) async -> Void {
        var changed = false
        let finished = listed.filter { $0.kind == .tool && $0.isDead && !collectingTools.contains($0.sessionName) }
        for pane in finished {
            guard let (ref, run) = ToolRef.parse(template: pane.template, projectID: pane.project) else { continue }
            // An ended session of a session-mode tool stays, so the user can read it and close it.
            if config.tool(ref.slug, in: ref.scope)?.mode == .session { continue }
            collectingTools.insert(pane.sessionName)
            defer { collectingTools.remove(pane.sessionName) }
            if var record = (toolRuns[ref.id] ?? []).first(where: { $0.id == run }), record.finishedAt == nil {
                finish(&record, for: ref, exitCode: pane.deadStatus ?? 0)
                changed = true
            }
            do {
                try await tmux.killSessionIfPresent(pane.sessionName)
            } catch {
                report(error)
            }
        }

        let live = Set(listed.filter { $0.kind == .tool }.map { "\($0.project)/\($0.template)" })
        let cutoff = now().addingTimeInterval(-Self.lostRunGrace)
        for (id, runs) in toolRuns {
            guard let ref = ToolRef(id: id) else { continue }
            guard !startingTools.contains(id) else { continue }
            for var run in runs where run.finishedAt == nil && run.startedAt < cutoff
                && !live.contains("\(ref.scope.projectID)/\(ref.template(run: run.id))") {
                // The session is gone (the server was stopped, or the Mac restarted). A run that finished
                // first left its result on disk, and that still counts.
                let resultFile = toolRunDirectory(ref, run: run.id).appendingPathComponent(ToolScript.resultFile)
                if ((try? Data(contentsOf: resultFile)) ?? Data()).isEmpty {
                    run.failure = "The run ended without a result."
                    run.finishedAt = now()
                    store(run, for: ref)
                } else {
                    finish(&run, for: ref, exitCode: 0)
                }
                changed = true
            }
        }
        if changed { rebuildSections() }
    }

    // MARK: Helpers

    private struct ToolStartError: Error {
        let message: String
    }

    /// Reads what the run wrote and records it as finished.
    private func finish(_ record: inout ToolRun, for ref: ToolRef, exitCode: Int) -> Void {
        let folder = toolRunDirectory(ref, run: record.id)
        let data = (try? Data(contentsOf: folder.appendingPathComponent(ToolScript.resultFile))) ?? Data()
        let errors = (try? String(contentsOf: folder.appendingPathComponent(ToolScript.errorFile), encoding: .utf8)) ?? ""
        let outcome = ToolResult.parse(data, stderr: errors, exitCode: exitCode)
        record.failure = outcome.failure
        record.summary = outcome.summary
        record.items = outcome.items
        record.costUSD = outcome.costUSD
        record.denials = outcome.denials
        record.sessionID = outcome.sessionID
        record.finishedAt = now()
        // What this run found that no earlier run showed and the user hasn't dismissed.
        let runID = record.id
        let known = Set((toolRuns[ref.id] ?? []).filter { $0.id != runID }.flatMap(\.itemKeys))
            .union(dismissedToolItems[ref.id] ?? [])
        let fresh = Set(record.itemKeys).subtracting(known).count
        store(record, for: ref)
        // Nobody was watching a run that started by itself, so say when it found something.
        if record.trigger != .manual, fresh > 0, let name = config.tool(ref.slug, in: ref.scope)?.name {
            onToolItems?(ref, name, fresh)
        }
        if record.trigger != .manual, record.failure != nil { pauseIfFailingRepeatedly(ref) }
    }

    /// Unattended runs that fail this many times in a row pause the tool's schedule.
    static let failuresBeforePause = 3

    /// A tool that keeps failing by itself would keep spending (or keep trying) with nobody looking, so
    /// its schedule is paused and the user is told once.
    private func pauseIfFailingRepeatedly(_ ref: ToolRef) -> Void {
        let latest = (toolRuns[ref.id] ?? []).filter { $0.finishedAt != nil }.prefix(Self.failuresBeforePause)
        guard latest.count == Self.failuresBeforePause, latest.allSatisfy({ $0.trigger != .manual && $0.failure != nil }),
              let tool = config.tool(ref.slug, in: ref.scope), !tool.isPaused
        else { return }
        setPaused(true, for: ref)
        actionError = "\(tool.name) was paused after \(Self.failuresBeforePause) failed runs in a row. Open it to see why."
    }

    /// Drops what is kept for the tools of a project that has just been removed.
    func forgetTools(inProject slug: String) -> Void {
        let scope = ToolScope.project(slug)
        runStore.delete(scope: scope)
        let prefix = "tool:\(scope.projectID):"
        toolRuns = toolRuns.filter { !$0.key.hasPrefix(prefix) }
        dismissedToolItems = dismissedToolItems.filter { !$0.key.hasPrefix(prefix) }
    }

    /// A project's tool runs in the project folder; an app-wide tool gets a folder of its own.
    private func workingDirectory(for ref: ToolRef) throws -> String {
        switch ref.scope {
        case .project(let slug):
            guard let project = config.projects.first(where: { $0.slug == slug }) else {
                throw ToolStartError(message: "Unknown project: \(slug)")
            }
            guard folderExists(project) else { throw ToolStartError(message: actionError ?? "Folder not found.") }
            return project.path
        case .app:
            let folder = runStore.workspace(tool: ref.slug)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder.path
        }
    }

    /// Saves a run and puts it in its place in the tool's list.
    private func store(_ run: ToolRun, for ref: ToolRef) -> Void {
        do {
            try runStore.save(run, tool: ref.slug, scope: ref.scope)
        } catch {
            actionError = "Could not save the run: \(error.localizedDescription)"
        }
        var runs = toolRuns[ref.id] ?? []
        if let index = runs.firstIndex(where: { $0.id == run.id }) {
            runs[index] = run
        } else {
            runs.insert(run, at: 0)
        }
        // The same limit the store keeps on disk, so nothing shows now that is gone after a relaunch.
        toolRuns[ref.id] = Array(runs.prefix(runStore.keeping))
    }

    private func sessions(of ref: ToolRef, in panes: [PaneInfo]) -> [PaneInfo] {
        panes.filter { pane in
            pane.kind == .tool && pane.project == ref.scope.projectID
                && ToolRef.parse(template: pane.template, projectID: pane.project)?.ref == ref
        }
    }

    private func allToolRefs() -> [ToolRef] {
        config.tools.map { ToolRef(scope: .app, slug: $0.slug) }
            + config.projects.flatMap { project in
                project.tools.map { ToolRef(scope: .project(project.slug), slug: $0.slug) }
            }
    }
}
