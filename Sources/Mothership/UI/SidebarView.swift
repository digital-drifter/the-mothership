import MothershipCore
import SwiftUI

/// Projects with their Agents / Commands / Terminals, plus the per-item actions.
struct SidebarView: View {
    let state: AppState
    let changes: ChangesModel
    @Bindable var navigation: SidebarNavigation

    @State private var renaming: SidebarItem?
    @State private var renameDraft = ""
    @State private var ending: Ending?
    @State private var renamingProject: ProjectSection?
    @State private var projectRenameDraft = ""
    @State private var removing: ProjectSection?
    @State private var sheet: Sheet?
    @State private var deletingCommand: CommandDeletion?
    @State private var deletingTool: ToolRow?
    @State private var namingAgent: NewAgent?
    @State private var agentNameDraft = ""

    var body: some View {
        List(selection: $navigation.selection) {
            Section {
                toolRows(state.appTools)
            } header: {
                HStack {
                    Text("Tools").frame(maxWidth: .infinity, alignment: .leading)
                    newToolButton(.app)
                }
            }
            .collapsible(false)
            ForEach(state.sections) { section in
                // Not `Section(isExpanded:)`: its arrow only shows while the pointer is over the header.
                // The header draws its own, so it is always there next to the changes icon.
                Section {
                    if navigation.isExpanded(section.id) { rows(for: section) }
                } header: {
                    HStack(spacing: 6) {
                        Text(section.name).opacity(section.isOrphan ? 0.5 : 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !section.isOrphan { changesButton(section) }
                        expansionButton(section)
                    }
                    .contentShape(Rectangle())
                    .contextMenu { if !section.isOrphan { projectMenu(section) } }
                }
                .collapsible(false)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Button {
                        addProjectInteractively(state: state, navigation: navigation)
                    } label: {
                        Label("Add Project", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            // Opaque, so rows scrolling underneath don't show through the button.
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .alert("Rename Project", isPresented: isPresented($renamingProject), presenting: renamingProject) { section in
            TextField("Name", text: $projectRenameDraft)
            Button("Rename") { state.renameProject(slug: section.id, to: projectRenameDraft) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove \u{201C}\(removing?.name ?? "")\u{201D}?", isPresented: isPresented($removing),
            presenting: removing
        ) { section in
            Button("Remove", role: .destructive) { remove(section) }
            Button("Cancel", role: .cancel) {}
        } message: { section in
            Text(removalMessage(for: section))
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newCommand(let slug):
                CommandSheet(state: state, projectSlug: slug, projectPath: projectPath(of: slug), editing: nil) { navigation.selection = $0 }
            case .editCommand(let slug, let editing):
                CommandSheet(state: state, projectSlug: slug, projectPath: projectPath(of: slug), editing: editing) { _ in }
            case .customAgent(let slug):
                CustomAgentSheet(state: state, projectSlug: slug) { navigation.selection = $0 }
            case .tool(let scope, let editing):
                ToolSheet(state: state, scope: scope, editing: editing) { navigation.selection = $0.id }
            }
        }
        .confirmationDialog(
            "Delete \u{201C}\(deletingTool?.name ?? "")\u{201D}?", isPresented: isPresented($deletingTool),
            presenting: deletingTool
        ) { row in
            Button("Delete", role: .destructive) { delete(row) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its results and runs are deleted too.")
        }
        .confirmationDialog(
            "Delete \u{201C}\(deletingCommand?.item.displayName ?? "")\u{201D}?", isPresented: isPresented($deletingCommand),
            presenting: deletingCommand
        ) { deletion in
            Button("Delete", role: .destructive) { delete(deletion) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its process is still running and will be ended.")
        }
        .alert(
            "New \(namingAgent?.agent.name ?? "Agent")", isPresented: isPresented($namingAgent), presenting: namingAgent
        ) { request in
            TextField("Name", text: $agentNameDraft)
            Button("Start") { start(request) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename", isPresented: isPresented($renaming), presenting: renaming) { item in
            TextField("Name", text: $renameDraft)
            Button("Rename") { rename(item) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "\(ending?.action.title ?? "") \(ending?.item.displayName ?? "")?", isPresented: isPresented($ending),
            presenting: ending
        ) { ending in
            Button(ending.action.title, role: .destructive) { perform(ending) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its process is still running and will be ended.")
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func rows(for section: ProjectSection) -> some View {
        if !section.isOrphan || !section.agents.isEmpty {
            GroupHeader(title: "Agents") {
                if !section.isOrphan { newAgentMenu(section) }
            }
            ForEach(section.agents) { item in
                row(item, in: section).contextMenu { sessionMenu(item) }
            }
            .onMove(perform: mover(.agent, in: section))
        }
        if !section.isOrphan || !section.commands.isEmpty {
            GroupHeader(title: "Commands") {
                if !section.isOrphan { newCommandButton(section) }
            }
            ForEach(section.commands) { item in
                row(item, in: section) { runButton(item, in: section) }
                    .contextMenu { commandMenu(item, in: section) }
                    .moveDisabled(item.isOrphan)
            }
            .onMove(perform: mover(.command, in: section))
        }
        if !section.isOrphan || !section.terminals.isEmpty {
            GroupHeader(title: "Terminals") {
                if !section.isOrphan { newTerminalButton(section) }
            }
            ForEach(section.terminals) { item in
                row(item, in: section).contextMenu { sessionMenu(item) }
            }
            .onMove(perform: mover(.terminal, in: section))
        }
        if !section.isOrphan {
            GroupHeader(title: "Tools") { newToolButton(.project(section.id)) }
            toolRows(section.tools)
        }
    }

    // MARK: - Tools

    /// A row per tool, each followed by the live sessions it has open.
    @ViewBuilder
    private func toolRows(_ rows: [ToolRow]) -> some View {
        ForEach(rows) { tool in
            HStack(spacing: 4) {
                Label {
                    Text(tool.name)
                } icon: {
                    if tool.isRunning && tool.mode == .background {
                        ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 12, height: 12)
                    } else if tool.lastRunFailed && tool.schedule != .paused {
                        Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(.orange)
                    } else {
                        Image(systemName: Self.icon(for: tool.schedule)).imageScale(.small).foregroundStyle(.secondary)
                    }
                }
                .accessibilityValue(Self.spokenState(of: tool))
                Spacer(minLength: 0)
                if tool.newCount > 0 {
                    Text("\(tool.newCount)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.tint, in: Capsule())
                        .foregroundStyle(.white)
                        .accessibilityLabel("\(tool.newCount) waiting")
                }
                ToolRunButton(
                    row: tool, inputLabel: state.config.tool(tool.ref.slug, in: tool.ref.scope)?.inputLabel,
                    state: state, navigation: navigation, style: .icon)
            }
            .tag(Optional(tool.id))
            .contextMenu { toolMenu(tool) }
            ForEach(tool.sessions) { session in
                Label {
                    Text(session.displayName)
                } icon: {
                    StatusDot(status: session.status)
                }
                .accessibilityValue(StatusDot.accessibilityText(for: session.status))
                .padding(.leading, 14)
                .tag(Optional(session.id))
                .contextMenu {
                    Button("Close") { confirmIfRunning(Ending(item: session, action: .close)) }
                }
            }
        }
    }

    private static func icon(for schedule: ToolRow.Schedule) -> String {
        switch schedule {
        case .none: "wand.and.stars"
        case .active: "clock"
        case .paused: "pause.circle"
        }
    }

    private static func spokenState(of tool: ToolRow) -> String {
        if tool.isRunning && tool.mode == .background { return "Working" }
        switch tool.schedule {
        case .paused: return tool.lastRunFailed ? "Paused, last run failed" : "Paused"
        case .active: return tool.lastRunFailed ? "Last run failed" : "Runs by itself"
        case .none: return tool.lastRunFailed ? "Last run failed" : ""
        }
    }

    private func newToolButton(_ scope: ToolScope) -> some View {
        Button {
            sheet = .tool(scope: scope, editing: nil)
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .help("New tool")
        .accessibilityLabel("New tool")
    }

    @ViewBuilder
    private func toolMenu(_ tool: ToolRow) -> some View {
        Button("Edit\u{2026}") {
            sheet = .tool(scope: tool.ref.scope, editing: state.config.tool(tool.ref.slug, in: tool.ref.scope))
        }
        if tool.schedule != .none {
            Button(tool.schedule == .paused ? "Resume Its Schedule" : "Pause Its Schedule") {
                state.setPaused(tool.schedule == .active, for: tool.ref)
            }
        }
        Button("Duplicate") {
            guard var copy = state.config.tool(tool.ref.slug, in: tool.ref.scope) else { return }
            copy.slug = ""
            copy.name += " copy"
            // A copy doesn't start running by itself until the user says so.
            copy.isPaused = copy.intervalMinutes != nil || !copy.times.isEmpty
            if let ref = state.saveTool(copy, scope: tool.ref.scope) { navigation.selection = ref.id }
        }
        Divider()
        Button("Delete\u{2026}") { deletingTool = tool }
    }

    private func delete(_ tool: ToolRow) -> Void {
        let owned = Set([tool.id] + tool.sessions.map(\.id))
        Task {
            await state.deleteTool(tool.ref)
            if let selection = navigation.selection, owned.contains(selection) { navigation.selection = nil }
        }
    }

    private func row(_ item: SidebarItem, in section: ProjectSection) -> some View {
        row(item, in: section) { EmptyView() }
    }

    private func row<Accessory: View>(
        _ item: SidebarItem, in section: ProjectSection, @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 4) {
            Label {
                Text(item.displayName)
            } icon: {
                StatusDot(status: item.status, isBusy: item.isBusy)
            }
            .accessibilityValue(StatusDot.accessibilityText(for: item.status, isBusy: item.isBusy))
            Spacer(minLength: 0)
            accessory()
        }
        .opacity(item.isOrphan || section.isOrphan ? 0.5 : 1)
        .tag(Optional(item.id))
    }

    /// Stop while the command runs, Start otherwise.
    @ViewBuilder
    private func runButton(_ item: SidebarItem, in section: ProjectSection) -> some View {
        if item.status == .running {
            Button {
                Task { await state.stop(sessionName: item.id) }
            } label: {
                Image(systemName: "stop.fill").imageScale(.small).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Stop")
            .accessibilityLabel("Stop \(item.displayName)")
        } else {
            Button {
                Task { await state.start(commandSlug: item.commandSlug(in: section), projectSlug: section.id) }
            } label: {
                Image(systemName: "play.fill").imageScale(.small).foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(item.isOrphan || section.isOrphan)
            .help("Start")
            .accessibilityLabel("Start \(item.displayName)")
        }
    }

    /// Dragging reorders rows within their own group; sessions of a removed project cannot be reordered.
    private func mover(_ kind: ItemKind, in section: ProjectSection) -> ((IndexSet, Int) -> Void)? {
        guard !section.isOrphan else { return nil }
        // The offsets refer to the rows as drawn here, which the next refresh may already have changed.
        let shown: [SidebarItem]
        switch kind {
        case .agent: shown = section.agents
        case .command: shown = section.commands
        case .terminal: shown = section.terminals
        case .tool: return nil
        }
        return { source, destination in
            state.move(kind: kind, projectSlug: section.id, shown: shown.map(\.id), from: source, to: destination)
        }
    }

    /// Folds or unfolds the project's rows.
    private func expansionButton(_ section: ProjectSection) -> some View {
        let isExpanded = navigation.isExpanded(section.id)
        return Button {
            withAnimation(.easeInOut(duration: 0.15)) { navigation.setExpanded(!isExpanded, for: section.id) }
        } label: {
            Image(systemName: "chevron.right")
                .imageScale(.small)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(isExpanded ? "Collapse" : "Expand")
        .accessibilityLabel("\(isExpanded ? "Collapse" : "Expand") \(section.name)")
    }

    /// Opens the project's changes panel, or closes it when it is already showing this project.
    private func changesButton(_ section: ProjectSection) -> some View {
        let isOpen = changes.projectSlug == section.id
        return Button {
            changes.toggle(slug: section.id)
        } label: {
            Image(systemName: "plus.forwardslash.minus")
                .foregroundStyle(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderless)
        .help(isOpen ? "Hide changes" : "Show changes")
        .accessibilityLabel("\(isOpen ? "Hide" : "Show") changes in \(section.name)")
    }

    private func newAgentMenu(_ section: ProjectSection) -> some View {
        // A plain Button (not a SwiftUI Menu) so the `+` looks exactly like the Commands and
        // Terminals buttons; a Menu label renders as a fixed black image in the sidebar.
        Button {
            showAgentMenu(section)
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .help("New agent")
        .accessibilityLabel("New agent")
    }

    private func showAgentMenu(_ section: ProjectSection) -> Void {
        var entries: [PopUpMenu.Entry] = state.enabledAgents.map { agent in
            .item(agent.name) {
                agentNameDraft = agent.name
                namingAgent = NewAgent(agent: agent, projectSlug: section.id)
            }
        }
        if !entries.isEmpty { entries.append(.divider) }
        entries.append(.item("Custom…") { sheet = .customAgent(projectSlug: section.id) })
        PopUpMenu.show(entries)
    }

    private func newCommandButton(_ section: ProjectSection) -> some View {
        Button {
            sheet = .newCommand(projectSlug: section.id)
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .help("New command")
        .accessibilityLabel("New command")
    }

    private func newTerminalButton(_ section: ProjectSection) -> some View {
        Button {
            Task {
                if let id = await state.newTerminal(projectSlug: section.id) { navigation.selection = id }
            }
        } label: {
            Image(systemName: "plus")
        }
        .buttonStyle(.borderless)
        .help("New terminal")
        .accessibilityLabel("New terminal")
    }

    // MARK: - Context menus

    @ViewBuilder
    private func commandMenu(_ item: SidebarItem, in section: ProjectSection) -> some View {
        Button("Start") {
            Task { await state.start(commandSlug: item.commandSlug(in: section), projectSlug: section.id) }
        }
        .disabled(item.status == .running || item.isOrphan)
        Button("Stop") { Task { await state.stop(sessionName: item.id) } }
            .disabled(item.status != .running)
        Button("Restart") { Task { await state.restart(sessionName: item.id) } }
            .disabled(item.status == .notStarted)
        if !item.isOrphan && !section.isOrphan {
            Divider()
            Button("Edit…") { edit(item, in: section) }
            Button("Delete…") {
                let deletion = CommandDeletion(item: item, section: section)
                if item.status == .running { deletingCommand = deletion } else { delete(deletion) }
            }
        }
    }

    @ViewBuilder
    private func sessionMenu(_ item: SidebarItem) -> some View {
        Button("Rename…") {
            renameDraft = item.displayName
            renaming = item
        }
        Button("Relaunch") { confirmIfRunning(Ending(item: item, action: .relaunch)) }
        Button("Close") { confirmIfRunning(Ending(item: item, action: .close)) }
    }

    @ViewBuilder
    private func projectMenu(_ section: ProjectSection) -> some View {
        Button(changes.projectSlug == section.id ? "Hide Changes" : "Show Changes") {
            changes.toggle(slug: section.id)
        }
        Divider()
        Button("Rename…") {
            projectRenameDraft = section.name
            renamingProject = section
        }
        Button("Change Folder…") {
            if let path = FolderPicker.choose(title: "Change Folder", prompt: "Choose", startingAt: section.path) {
                state.changeFolder(projectSlug: section.id, to: path)
            }
        }
        Button("Remove Project…") { removing = section }
    }

    // MARK: - Actions and helpers

    private func removalMessage(for section: ProjectSection) -> String {
        let running = state.runningSessionCount(projectSlug: section.id)
        let note = "The folder on disk is not touched."
        guard running > 0 else { return note }
        return "Stops \(running) running session\(running == 1 ? "" : "s"). \(note)"
    }

    private func remove(_ section: ProjectSection) -> Void {
        let owned = Set((section.agents + section.commands + section.terminals).map(\.id))
        Task {
            await state.removeProject(slug: section.id)
            // A failed save leaves the project in place (and sets actionError); keep the selection then.
            let gone = !state.sections.contains { $0.id == section.id && !$0.isOrphan }
            if gone, let selection = navigation.selection, owned.contains(selection) { navigation.selection = nil }
            if gone, changes.projectSlug == section.id { changes.close() }
            if gone, navigation.selection?.hasPrefix("tool:\(section.id):") == true { navigation.selection = nil }
        }
    }

    private func projectPath(of slug: String) -> String {
        state.config.projects.first { $0.slug == slug }?.path ?? ""
    }

    private func edit(_ item: SidebarItem, in section: ProjectSection) -> Void {
        let slug = item.commandSlug(in: section)
        guard let stored = state.config.projects.first(where: { $0.slug == section.id })?.commands.first(where: { $0.slug == slug })
        else { return }
        sheet = .editCommand(
            projectSlug: section.id,
            editing: CommandSheet.Editing(
                slug: slug, name: stored.name, run: stored.run, directory: stored.directory ?? "", autostart: stored.autostart,
                isRunning: item.status == .running))
    }

    private func delete(_ deletion: CommandDeletion) -> Void {
        let slug = deletion.item.commandSlug(in: deletion.section)
        Task {
            await state.deleteCommand(projectSlug: deletion.section.id, commandSlug: slug)
            if navigation.selection == deletion.item.id { navigation.selection = nil }
        }
    }

    private func start(_ request: NewAgent) -> Void {
        let name = agentNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task {
            if let id = await state.newAgent(projectSlug: request.projectSlug, agentID: request.agent.id, name: name) {
                navigation.selection = id
            }
        }
    }

    private func rename(_ item: SidebarItem) -> Void {
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task { await state.rename(sessionName: item.id, to: name) }
    }

    /// Ending a running process (Close, Relaunch) asks first; otherwise it happens right away.
    private func confirmIfRunning(_ request: Ending) -> Void {
        if request.item.status == .running { ending = request } else { perform(request) }
    }

    private func perform(_ request: Ending) -> Void {
        let item = request.item
        Task {
            switch request.action {
            case .close:
                await state.close(sessionName: item.id)
                if navigation.selection == item.id { navigation.selection = nil }
            case .relaunch:
                await state.relaunch(sessionName: item.id)
            }
        }
    }

    private func isPresented<Value>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// The sheets the sidebar presents.
private enum Sheet: Identifiable {
    case newCommand(projectSlug: String)
    case editCommand(projectSlug: String, editing: CommandSheet.Editing)
    case customAgent(projectSlug: String)
    case tool(scope: ToolScope, editing: ToolConfig?)

    var id: String {
        switch self {
        case .newCommand(let slug): "new-command-\(slug)"
        case .editCommand(let slug, let editing): "edit-command-\(slug)-\(editing.slug)"
        case .customAgent(let slug): "custom-agent-\(slug)"
        case .tool(let scope, let editing): "tool-\(scope.projectID)-\(editing?.slug ?? "")"
        }
    }
}

/// A catalog agent picked from the `+` menu, waiting for its name.
private struct NewAgent {
    let agent: KnownAgent
    let projectSlug: String
}

/// A running command waiting for confirmation before it is deleted.
private struct CommandDeletion {
    let item: SidebarItem
    let section: ProjectSection
}

/// An action that ends an agent's or terminal's process, waiting for confirmation while it runs.
private struct Ending {
    enum Action {
        case close
        case relaunch

        var title: String {
            switch self {
            case .close: "Close"
            case .relaunch: "Relaunch"
            }
        }
    }

    let item: SidebarItem
    let action: Action
}

/// An "AGENTS" / "COMMANDS" / "TERMINALS" sub-header with an optional `+` control.
private struct GroupHeader<Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            accessory
        }
        .selectionDisabled()
    }
}

/// Green filled = running, gray hollow = never started, gray filled = exited 0, red filled = exited non-zero.
/// The row's status: a colored dot, or a small spinner while an agent is working.
private struct StatusDot: View {
    let status: ItemStatus
    var isBusy = false

    var body: some View {
        Group {
            switch status {
            case .running where isBusy:
                // Drawn larger than the dot and scaled down, so it fills the same 8×8 spot.
                ProgressView().controlSize(.mini).scaleEffect(0.6)
            case .running:
                Circle().fill(.green)
            case .notStarted:
                Circle().strokeBorder(.gray, lineWidth: 1.5)
            case .exited(let code):
                Circle().fill(code == 0 ? Color.gray : Color.red)
            }
        }
        .frame(width: 8, height: 8)
    }

    /// Spoken status, since the dot itself is only a color.
    static func accessibilityText(for status: ItemStatus, isBusy: Bool = false) -> String {
        switch status {
        case .running where isBusy: "Working"
        case .running: "Running"
        case .notStarted: "Not started"
        case .exited(let code): "Exited (code \(code))"
        }
    }
}

extension SidebarItem {
    /// The command slug encoded in a command's session name (`ms-<project>-cmd-<slug>`).
    func commandSlug(in section: ProjectSection) -> String {
        String(id.dropFirst(SessionName.make(projectSlug: section.id, kind: .command, id: "").count))
    }
}
