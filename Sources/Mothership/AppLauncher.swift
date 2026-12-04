import AppKit
import Foundation
import MothershipCore
import Observation

/// Runs the launch sequence once and owns what lives for the whole app run:
/// the `AppState` and the 1 s refresh loop.
@MainActor @Observable
final class AppLauncher {
    enum Phase {
        case launching
        case tmuxMissing
        case ready(AppState, TerminalSessionCache, ChangesModel)
    }

    let options: LaunchOptions
    private(set) var phase: Phase = .launching
    /// Set once tmux is found; shared with every tmux client the app creates.
    private(set) var tmux: TmuxEnvironment?

    /// Tells the user when a tool that ran by itself found something.
    @ObservationIgnored let notifier = ToolNotifier()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    init(options: LaunchOptions = .current()) {
        self.options = options
    }

    /// The tmux that release builds ship inside the app (absent in plain source builds).
    private static var bundledTmuxPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tmux").path
    }

    /// The changes panel's model: reads git in a project's folder, when there is a git to run.
    private static func makeChangesModel(_ state: AppState, environmentPath: String?) -> ChangesModel {
        var load: (@Sendable (String) async -> ChangesOutcome)?
        if let gitPath = GitLocator.find(environmentPath: environmentPath) {
            let changes = GitChanges(git: GitRunner(gitPath: gitPath))
            load = { path in await changes.load(path: path) }
        }
        return ChangesModel(load: load) { slug in
            state.config.projects.first { $0.slug == slug }.map { (name: $0.name, path: $0.path) }
        }
    }

    /// Starts the app, or shows the missing-tmux screen. Safe to call again ("Check Again").
    func launch() async -> Void {
        guard !started else { return }
        let environment = ProcessInfo.processInfo.environment
        guard !options.forceTmuxMissing,
              let tmuxPath = TmuxLocator.find(bundled: Self.bundledTmuxPath, environmentPath: environment["PATH"])
        else {
            phase = .tmuxMissing
            return
        }
        started = true

        var setupError: String?
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mothership")
        let tmuxConfURL = supportDirectory.appendingPathComponent("tmux.conf")
        do {
            _ = try TmuxConfig.install(in: supportDirectory)
        } catch {
            setupError = "Could not write \(tmuxConfURL.path): \(error.localizedDescription)"
        }

        let tmux = TmuxEnvironment(tmuxPath: tmuxPath, tmuxConfPath: tmuxConfURL.path, socketName: options.socketName)
        let state = AppState(
            tmux: tmux.makeClient(), store: ProjectStore(url: options.dataURL),
            shell: environment["SHELL"] ?? "/bin/zsh")
        let terminals = TerminalSessionCache(tmux: tmux)
        state.onRespawn = { [weak terminals] names in terminals?.reseed(names) }
        notifier.start()
        state.onToolItems = { [notifier] tool, name, count in notifier.post(tool: tool, name: name, count: count) }
        self.tmux = tmux
        phase = .ready(state, terminals, Self.makeChangesModel(state, environmentPath: environment["PATH"]))

        state.load()
        await state.refresh()
        Self.prune(terminals, to: state)
        await state.runAutostart()
        if let setupError { state.actionError = setupError }

        startRefreshLoop(state, terminals)
    }

    /// Refreshes on `RefreshPolicy`'s schedule (slower while the app is in the background); each refresh
    /// finishes before the next sleep. Coming back to the front refreshes at once, so nothing looks stale.
    private func startRefreshLoop(_ state: AppState, _ terminals: TerminalSessionCache) -> Void {
        refreshLoop = Task {
            while !Task.isCancelled {
                let isActive = NSApp.isActive
                try? await Task.sleep(
                    for: RefreshPolicy.interval(appIsActive: isActive),
                    tolerance: RefreshPolicy.tolerance(appIsActive: isActive))
                await state.refresh()
                Self.prune(terminals, to: state)
                // Tools with an interval or a set time start from here, so only while the app is open.
                await state.runDueTools()
            }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                _ = Task {
                    await state.refresh()
                    Self.prune(terminals, to: state)
                }
            }
        }
    }

    /// Drops terminal sessions whose items are no longer in the sidebar.
    private static func prune(_ terminals: TerminalSessionCache, to state: AppState) -> Void {
        var items: [SidebarItem] = state.appTools.flatMap(\.sessions)
        for section in state.sections {
            items += section.agents + section.commands + section.terminals
            items += section.tools.flatMap(\.sessions)
        }
        let names = items.map(\.id)
        terminals.prune(keeping: Set(names))
    }
}
