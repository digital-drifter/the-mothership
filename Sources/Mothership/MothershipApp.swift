import AppKit
import MothershipCore
import SwiftUI

@main
struct MothershipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var launcher = AppLauncher()
    @State private var navigation = SidebarNavigation()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("The Mothership", id: "main") {
            RootView(launcher: launcher, navigation: navigation)
                .frame(minWidth: 720, minHeight: 420)
        }
        .commands { MothershipCommands(launcher: launcher, navigation: navigation) }
        Settings { SettingsRoot(launcher: launcher) }
    }
}

private struct RootView: View {
    let launcher: AppLauncher
    let navigation: SidebarNavigation

    var body: some View {
        Group {
            switch launcher.phase {
            case .launching:
                ProgressView()
            case .tmuxMissing:
                TmuxMissingView { Task { await launcher.launch() } }
            case .ready(let state, let terminals, let changes):
                MainView(state: state, terminals: terminals, changes: changes, navigation: navigation)
                    // Clicking a tool's notification shows that tool.
                    .onAppear { launcher.notifier.onOpen = { navigation.selection = $0 } }
            }
        }
        .task { await launcher.launch() }
    }
}

private struct MainView: View {
    let state: AppState
    let terminals: TerminalSessionCache
    let changes: ChangesModel
    let navigation: SidebarNavigation

    var body: some View {
        NavigationSplitView {
            SidebarView(state: state, changes: changes, navigation: navigation)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
        } detail: {
            detail
                // Overlays, so a banner coming or going never resizes the terminal (SIGWINCH, and a
                // reconnect must seed the view at the size tmux captured).
                .overlay(alignment: .top) {
                    if let actionError = state.actionError {
                        ActionErrorBanner(message: actionError) { state.actionError = nil }
                    }
                }
                // Also an overlay: the changes panel slides over the terminal instead of squeezing it.
                .overlay {
                    GeometryReader { proxy in
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if changes.projectSlug != nil {
                                ChangesPanel(model: changes, availableWidth: proxy.size.width)
                                    .transition(.move(edge: .trailing))
                            }
                        }
                        .animation(.easeOut(duration: 0.2), value: changes.projectSlug != nil)
                    }
                    .clipped()
                }
                // The open panel is remembered like the selection, so it is back after a relaunch.
                .task {
                    if let slug = UserDefaults.standard.string(forKey: Self.changesProjectKey), !slug.isEmpty {
                        changes.open(slug: slug)
                    }
                }
                .onChange(of: changes.projectSlug) { _, slug in
                    UserDefaults.standard.set(slug, forKey: Self.changesProjectKey)
                }
        }
    }

    private static let changesProjectKey = "changesProject"

    @ViewBuilder
    private var detail: some View {
        if let tool = selectedTool {
            ToolDetailView(row: tool.row, subtitle: tool.subtitle, state: state, navigation: navigation)
        } else {
            DetailView(item: selected?.item, section: selected?.section, state: state, navigation: navigation, terminals: terminals)
        }
    }

    /// The tool whose row is selected, with what to show under its name.
    private var selectedTool: (row: ToolRow, subtitle: String)? {
        guard let selection = navigation.selection, selection.hasPrefix("tool:") else { return nil }
        if let row = state.appTools.first(where: { $0.id == selection }) { return (row, "Tools") }
        for section in state.sections {
            if let row = section.tools.first(where: { $0.id == selection }) { return (row, section.name) }
        }
        return nil
    }

    private var selected: (item: SidebarItem, section: ProjectSection)? {
        for section in state.sections {
            let sessions = section.agents + section.commands + section.terminals + section.tools.flatMap(\.sessions)
            if let item = sessions.first(where: { $0.id == navigation.selection }) {
                return (item, section)
            }
        }
        // A session opened by an app-wide tool belongs to no project; it is shown under "Tools".
        if let item = state.appTools.flatMap(\.sessions).first(where: { $0.id == navigation.selection }) {
            let tools = ProjectSection(
                id: ToolScope.appProjectID, name: "Tools", path: nil, isOrphan: false, agents: [], commands: [], terminals: [])
            return (item, tools)
        }
        return nil
    }
}
