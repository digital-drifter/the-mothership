import Foundation
import Testing
@testable import MothershipCore

@MainActor
struct AppStateToolsTests {
    private let appRef = ToolRef(scope: .app, slug: "triage")

    private func tool(_ name: String = "Triage", mode: ToolConfig.Mode = .background) -> ToolConfig {
        var tool = ToolConfig(slug: "", name: name, instructions: "Look at {{input}}.")
        tool.mode = mode
        tool.allow = ["Bash(ls *)"]
        return tool
    }

    private func newSessionCalls(_ tmux: FakeTmux) async -> [[String]] {
        await tmux.calls.filter { $0.first == "new-session" }
    }

    private func toolPane(_ state: AppState, ref: ToolRef, dead: Bool, status: Int = 0) -> PaneInfo {
        let run = state.toolRuns[ref.id]!.first!.id
        return PaneInfo(
            sessionName: SessionName.make(projectSlug: ref.scope.projectID, kind: .tool, id: "\(ref.slug)-\(run)"),
            paneID: "%9", pid: dead ? 0 : 500, created: 1, isDead: dead, deadStatus: dead ? status : nil,
            project: ref.scope.projectID, kind: .tool, name: "Triage", template: ref.template(run: run))
    }

    @Test func testSavingANewToolGivesItASlugAndListsIt() throws -> Void {
        let (state, store) = try makeState(tmux: FakeTmux())
        let ref = state.saveTool(tool(), scope: .app)
        #expect(ref == appRef)
        #expect(state.appTools.map(\.name) == ["Triage"])
        #expect(store.load().config.tools.map(\.slug) == ["triage"])

        let second = state.saveTool(tool(), scope: .app)
        #expect(second?.slug == "triage-2")

        let inProject = state.saveTool(tool("Deploy check"), scope: .project("es"))
        #expect(inProject == ToolRef(scope: .project("es"), slug: "deploy-check"))
        #expect(state.sections.first { $0.id == "es" }?.tools.map(\.name) == ["Deploy check"])
    }

    @Test func testSavingAnExistingToolUpdatesIt() throws -> Void {
        let (state, _) = try makeState(tmux: FakeTmux())
        state.saveTool(tool(), scope: .app)
        var edited = state.config.tools[0]
        edited.name = "Slack triage"
        edited.instructions = "New."
        #expect(state.saveTool(edited, scope: .app) == appRef)
        #expect(state.config.tools.count == 1)
        #expect(state.config.tools[0].name == "Slack triage")
        #expect(state.config.tools[0].slug == "triage")
    }

    @Test func testAllowingRulesAddsThemToTheTool() throws -> Void {
        let (state, store) = try makeState(tmux: FakeTmux())
        state.saveTool(tool(), scope: .app)
        state.allow(["mcp__x__y", "Bash(ls *)"], in: appRef)
        #expect(state.config.tools[0].allow == ["Bash(ls *)", "mcp__x__y"])
        #expect(store.load().config.tools[0].allow == ["Bash(ls *)", "mcp__x__y"])
    }

    @Test func testARuleThatIsReallySeveralIsNotAdded() throws -> Void {
        let (state, _) = try makeState(tmux: FakeTmux())
        state.saveTool(tool(), scope: .app)
        state.allow(["Read(//x),Bash(rm *)", "Bash(a *)\nWrite", "mcp__ok__tool"], in: appRef)
        #expect(state.config.tools[0].allow == ["Bash(ls *)", "mcp__ok__tool"])
    }

    @Test func testAToolNeedsANameAndInstructions() throws -> Void {
        let (state, _) = try makeState(tmux: FakeTmux())
        #expect(state.validateTool(name: "  ", instructions: "x") == "Name can't be empty.")
        #expect(state.validateTool(name: "A", instructions: " \n") == "Instructions can't be empty.")
        #expect(state.validateTool(name: "A", instructions: "x") == nil)
        var blank = tool()
        blank.instructions = ""
        #expect(state.saveTool(blank, scope: .app) == nil)
        #expect(state.actionError == "Instructions can't be empty.")
    }

    @Test func testRunningABackgroundToolStartsItsScriptInTmux() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)

        let session = await state.runTool(appRef, input: "order 42")

        let run = try #require(state.toolRuns[appRef.id]?.first)
        #expect(session == SessionName.make(projectSlug: "_app", kind: .tool, id: "triage-\(run.id)"))
        #expect(run.finishedAt == nil)
        #expect(run.input == "order 42")
        #expect(run.trigger == .manual)
        let folder = state.toolRunDirectory(appRef, run: run.id)
        let prompt = try String(contentsOf: folder.appendingPathComponent("prompt.txt"), encoding: .utf8)
        #expect(prompt.hasPrefix("Look at order 42."))
        let script = try String(contentsOf: folder.appendingPathComponent("run.sh"), encoding: .utf8)
        #expect(script.contains("--allowedTools 'Bash(ls *)'"))

        let call = try #require(await newSessionCalls(tmux).first)
        #expect(call.contains(session ?? ""))
        #expect(call.contains("sh \(ToolScript.quote(folder.appendingPathComponent("run.sh").path))"))
        #expect(call.contains("@ms_kind") && call.contains("tool"))
        #expect(call.contains(appRef.template(run: run.id)))
    }

    @Test func testAProjectToolRunsInTheProjectFolder() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        let ref = try #require(state.saveTool(tool(), scope: .project("es")))
        await state.runTool(ref, input: nil)
        let run = try #require(state.toolRuns[ref.id]?.first)
        let script = try String(
            contentsOf: state.toolRunDirectory(ref, run: run.id).appendingPathComponent("run.sh"), encoding: .utf8)
        #expect(script.contains("cd '/Users/test/Code/es' || exit 97"))
    }

    @Test func testAToolAlreadyRunningIsNotStartedAgain() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        await tmux.script([[toolPane(state, ref: appRef, dead: false)]])
        await state.refresh()
        #expect(state.appTools.first?.isRunning == true)

        await state.runTool(appRef, input: nil)

        #expect(await newSessionCalls(tmux).count == 1)
        #expect(state.toolRuns[appRef.id]?.count == 1)
    }

    @Test func testAFinishedRunIsCollectedAndItsSessionClosed() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        let run = try #require(state.toolRuns[appRef.id]?.first)
        let result = #"{"is_error":false,"total_cost_usd":0.02,"structured_output":{"summary":"One.","items":[{"id":"m1","title":"Clear 42","body":"b","commands":[{"label":"Clear","command":"php artisan x 42"}]}]}}"#
        try Data(result.utf8).write(to: state.toolRunDirectory(appRef, run: run.id).appendingPathComponent("result.json"))
        let pane = toolPane(state, ref: appRef, dead: true)
        await tmux.script([[pane], []])

        await state.refresh()

        let finished = try #require(state.toolRuns[appRef.id]?.first)
        #expect(finished.finishedAt != nil)
        #expect(finished.failure == nil)
        #expect(finished.summary == "One.")
        #expect(finished.costUSD == 0.02)
        #expect(state.inbox(for: appRef).map(\.item.title) == ["Clear 42"])
        #expect(state.appTools.first?.newCount == 1)
        #expect(await tmux.calls.contains(["kill-session", "-t", SessionName.target(pane.sessionName)]))
    }

    @Test func testARunThatWroteNothingIsAFailure() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        await tmux.script([[toolPane(state, ref: appRef, dead: true, status: 127)], []])

        await state.refresh()

        #expect(state.toolRuns[appRef.id]?.first?.failure == "Claude Code produced no result (exit code 127).")
    }

    @Test func testARunWhoseSessionVanishedIsMarkedFailed() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        #expect(state.toolRuns[appRef.id]?.first?.finishedAt == nil)

        // Right after the start the session may simply not be listed yet.
        await state.refresh()
        #expect(state.toolRuns[appRef.id]?.first?.failure == nil)

        clock.seconds += 60
        await state.refresh()
        #expect(state.toolRuns[appRef.id]?.first?.failure == "The run ended without a result.")
    }

    @Test func testAResultLeftOnDiskIsReadEvenWhenTheSessionIsGone() async throws -> Void {
        // The app was closed while the run finished, and the tmux server is gone when it reopens.
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        let run = try #require(state.toolRuns[appRef.id]?.first)
        let result = #"{"is_error":false,"total_cost_usd":0.03,"structured_output":{"summary":"Kept.","items":[{"title":"A","body":"b"}]}}"#
        try Data(result.utf8).write(to: state.toolRunDirectory(appRef, run: run.id).appendingPathComponent("result.json"))

        clock.seconds += 60
        await state.refresh()

        let finished = try #require(state.toolRuns[appRef.id]?.first)
        #expect(finished.failure == nil)
        #expect(finished.summary == "Kept.")
        #expect(finished.costUSD == 0.03)
    }

    @Test func testAnEndedSessionOfASessionToolIsLeftForTheUser() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(mode: .session), scope: .app)
        let session = try #require(await state.runTool(appRef, input: nil))
        let ended = PaneInfo(
            sessionName: session, paneID: "%3", pid: 0, created: 5, isDead: true, deadStatus: 0,
            project: "_app", kind: .tool, name: "Triage", template: "triage/\(session.suffix(22))")
        await tmux.script([[ended]])
        await state.refresh()
        #expect(await !tmux.calls.contains(["kill-session", "-t", SessionName.target(session)]))
        #expect(state.appTools.first?.sessions.map(\.id) == [session])
    }

    @Test func testAToolShowsAsWorkingFromTheMomentItStarts() async throws -> Void {
        let (state, _) = try makeState(tmux: FakeTmux())
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        // No session is listed yet, but the run is under way.
        #expect(state.appTools.first?.isRunning == true)
    }

    @Test func testOnlyTheNewestRunsStayInMemory() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        for _ in 0..<(ToolRunStore.defaultKeeping + 3) {
            await state.runTool(appRef, input: nil)
            await state.stopTool(appRef)
        }
        #expect(state.toolRuns[appRef.id]?.count == ToolRunStore.defaultKeeping)
    }

    @Test func testRemovingAProjectForgetsItsToolRuns() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        let ref = try #require(state.saveTool(tool(), scope: .project("es")))
        await state.runTool(ref, input: nil)
        await state.stopTool(ref)
        let folder = state.toolRunDirectory(ref, run: try #require(state.toolRuns[ref.id]?.first).id)
        #expect(FileManager.default.fileExists(atPath: folder.path))

        await state.removeProject(slug: "es")

        #expect(state.toolRuns[ref.id] == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    // MARK: - Unattended runs

    private func finish(_ state: AppState, _ tmux: FakeTmux, ref: ToolRef, items: String) async throws -> Void {
        let run = try #require(state.toolRuns[ref.id]?.first)
        let result = #"{"is_error":false,"structured_output":{"summary":"s","items":["# + items + #"]}}"#
        try Data(result.utf8).write(to: state.toolRunDirectory(ref, run: run.id).appendingPathComponent("result.json"))
        await tmux.script([[toolPane(state, ref: ref, dead: true)], []])
        await state.refresh()
    }

    @Test func testAnIntervalToolStartsByItselfAndNotAgainWhileRunning() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        var every5 = tool()
        every5.intervalMinutes = 5
        state.saveTool(every5, scope: .app)

        await state.runDueTools()
        #expect(state.toolRuns[appRef.id]?.first?.trigger == .interval)
        #expect(await newSessionCalls(tmux).count == 1)

        try await finish(state, tmux, ref: appRef, items: "")
        clock.seconds += 60
        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 1)

        clock.seconds += 300
        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 2)

        // Still working long after: it is not started on top of itself.
        await tmux.script([[toolPane(state, ref: appRef, dead: false)]])
        clock.seconds += 900
        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 2)
    }

    @Test func testAPausedToolDoesNotStartByItself() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        var every5 = tool()
        every5.intervalMinutes = 5
        state.saveTool(every5, scope: .app)
        state.setPaused(true, for: appRef)
        #expect(state.config.tools[0].isPaused)
        #expect(state.appTools.first?.schedule == .paused)

        await state.runDueTools()
        #expect(await newSessionCalls(tmux).isEmpty)

        state.setPaused(false, for: appRef)
        #expect(state.appTools.first?.schedule == .active)
    }

    @Test func testAToolWithoutAScheduleShowsNone() throws -> Void {
        let (state, _) = try makeState(tmux: FakeTmux())
        state.saveTool(tool(), scope: .app)
        #expect(state.appTools.first?.schedule == ToolRow.Schedule.none)
    }

    @Test func testNewItemsFromAnUnattendedRunAreAnnounced() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        var every5 = tool()
        every5.intervalMinutes = 5
        state.saveTool(every5, scope: .app)
        var announced: [(ref: ToolRef, name: String, count: Int)] = []
        state.onToolItems = { ref, name, count in announced.append((ref, name, count)) }

        await state.runDueTools()
        try await finish(state, tmux, ref: appRef, items: #"{"id":"m1","title":"A","body":"b"},{"id":"m2","title":"B","body":"b"}"#)
        #expect(announced.map(\.count) == [2])
        #expect(announced.first?.name == "Triage")
        #expect(announced.first?.ref == appRef)

        // The same things seen again are not news; one new thing is.
        clock.seconds += 400
        await state.runDueTools()
        try await finish(state, tmux, ref: appRef, items: #"{"id":"m1","title":"A","body":"b"},{"id":"m3","title":"C","body":"b"}"#)
        #expect(announced.map(\.count) == [2, 1])

        // Nothing found: nothing announced.
        clock.seconds += 400
        await state.runDueTools()
        try await finish(state, tmux, ref: appRef, items: "")
        #expect(announced.map(\.count) == [2, 1])
    }

    @Test func testTheSameThingWithoutAnIDIsAnnouncedOnce() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        var every5 = tool()
        every5.intervalMinutes = 5
        state.saveTool(every5, scope: .app)
        var announced: [Int] = []
        state.onToolItems = { _, _, count in announced.append(count) }

        for _ in 0..<3 {
            await state.runDueTools()
            try await finish(state, tmux, ref: appRef, items: #"{"title":"Disk is 91% full","body":"On the main volume."}"#)
            clock.seconds += 400
        }

        #expect(announced == [1])
        #expect(state.inbox(for: appRef).count == 1)
    }

    @Test func testAnUnattendedStartThatFailsIsNotRetriedEveryTick() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        var folderOK = false
        let (state, _) = try makeState(tmux: tmux, directoryExists: { _ in folderOK }, now: { clock.date })
        var every5 = tool()
        every5.intervalMinutes = 5
        let ref = try #require(state.saveTool(every5, scope: .project("es")))

        for _ in 0..<5 {
            await state.runDueTools()
            clock.seconds += 1
        }

        // One recorded failure, no banner raised again and again.
        #expect(state.toolRuns[ref.id]?.count == 1)
        #expect(state.toolRuns[ref.id]?.first?.failure?.contains("Folder not found") == true)
        #expect(state.actionError == nil)
        #expect(await newSessionCalls(tmux).isEmpty)

        folderOK = true
        clock.seconds += 300
        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 1)
    }

    @Test func testAToolThatKeepsFailingByItselfIsPaused() async throws -> Void {
        let tmux = FakeTmux()
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        var every5 = tool()
        every5.intervalMinutes = 5
        state.saveTool(every5, scope: .app)

        for round in 1...3 {
            await state.runDueTools()
            await tmux.script([[toolPane(state, ref: appRef, dead: true, status: 1)], []])
            await state.refresh()
            #expect(state.config.tools[0].isPaused == (round == 3))
            clock.seconds += 400
        }
        #expect(state.actionError?.contains("paused") == true)

        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 3)
    }

    @Test func testASetTimeStartsTheToolOnce() async throws -> Void {
        let tmux = FakeTmux()
        // 1_800_000_000 is 2027-01-15 08:00:00 UTC; the calendar is the machine's, so aim a minute ahead.
        let clock = TestClock(seconds: 1_800_000_000)
        let (state, _) = try makeState(tmux: tmux, now: { clock.date })
        let soon = Calendar.current.dateComponents([.weekday, .hour, .minute], from: clock.date.addingTimeInterval(60))
        var timed = tool()
        timed.times = [ScheduledTime(weekdays: [soon.weekday ?? 1], hour: soon.hour ?? 0, minute: soon.minute ?? 0)]
        state.saveTool(timed, scope: .app)

        await state.runDueTools()
        #expect(await newSessionCalls(tmux).isEmpty)

        clock.seconds += 61
        await state.runDueTools()
        #expect(state.toolRuns[appRef.id]?.first?.trigger == .time)

        try await finish(state, tmux, ref: appRef, items: "")
        clock.seconds += 5
        await state.runDueTools()
        #expect(await newSessionCalls(tmux).count == 1)
    }

    @Test func testARunStartedByHandIsNotAnnounced() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        var count = 0
        state.onToolItems = { _, _, _ in count += 1 }
        await state.runTool(appRef, input: nil)
        try await finish(state, tmux, ref: appRef, items: #"{"title":"A","body":"b"}"#)
        #expect(count == 0)
    }

    @Test func testARowShowsThatItsLastRunFailed() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        await tmux.script([[toolPane(state, ref: appRef, dead: true, status: 1)], []])
        await state.refresh()
        #expect(state.appTools.first?.lastRunFailed == true)
    }

    @Test func testDismissingHidesAnItemForGood() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        let run = try #require(state.toolRuns[appRef.id]?.first)
        let result = #"{"is_error":false,"structured_output":{"summary":"s","items":[{"id":"m1","title":"A","body":"b"},{"title":"B","body":"b"}]}}"#
        try Data(result.utf8).write(to: state.toolRunDirectory(appRef, run: run.id).appendingPathComponent("result.json"))
        await tmux.script([[toolPane(state, ref: appRef, dead: true)], []])
        await state.refresh()
        #expect(state.appTools.first?.newCount == 2)

        state.dismiss("id:m1", in: appRef)
        #expect(state.inbox(for: appRef).map(\.item.title) == ["B"])
        #expect(state.appTools.first?.newCount == 1)

        state.dismissAll(in: appRef)
        #expect(state.inbox(for: appRef).isEmpty)
        #expect(state.appTools.first?.newCount == 0)
    }

    @Test func testASessionToolOpensALiveSession() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(mode: .session), scope: .app)

        let session = try #require(await state.runTool(appRef, input: nil))

        // Nothing to collect later, so no run is recorded.
        #expect(state.toolRuns[appRef.id]?.isEmpty != false)
        let live = PaneInfo(
            sessionName: session, paneID: "%3", pid: 77, created: 5, isDead: false, deadStatus: nil,
            project: "_app", kind: .tool, name: "Triage", template: "triage/\(session.suffix(22))")
        await tmux.script([[live]])
        await state.refresh()
        #expect(state.appTools.first?.sessions.map(\.id) == [session])
        #expect(state.appTools.first?.isRunning == true)
    }

    @Test func testStoppingAToolKillsItsRunAndRecordsThat() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        let pane = toolPane(state, ref: appRef, dead: false)
        await tmux.script([[pane], []])
        await state.refresh()

        await state.stopTool(appRef)

        #expect(await tmux.calls.contains(["kill-session", "-t", SessionName.target(pane.sessionName)]))
        #expect(state.toolRuns[appRef.id]?.first?.failure == "Stopped.")
        #expect(state.appTools.first?.isRunning == false)
    }

    @Test func testDeletingAToolRemovesItAndItsRuns() async throws -> Void {
        let tmux = FakeTmux()
        let (state, store) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)

        let pane = toolPane(state, ref: appRef, dead: false)
        let folder = state.toolRunDirectory(appRef, run: try #require(state.toolRuns[appRef.id]?.first).id)
        await tmux.script([[pane], []])
        await state.refresh()

        await state.deleteTool(appRef)

        #expect(await tmux.calls.contains(["kill-session", "-t", SessionName.target(pane.sessionName)]))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(state.appTools.isEmpty)
        #expect(store.load().config.tools.isEmpty)
        #expect(state.toolRuns[appRef.id] == nil)
    }

    @Test func testToolPanesNeverShowAsAnOrphanProject() async throws -> Void {
        let tmux = FakeTmux()
        let (state, _) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)
        await tmux.script([[toolPane(state, ref: appRef, dead: false)]])
        await state.refresh()
        #expect(state.sections.map(\.id) == ["es"])
    }

    @Test func testRunsAreLoadedAgainAfterARelaunch() async throws -> Void {
        let tmux = FakeTmux()
        let (state, store) = try makeState(tmux: tmux)
        state.saveTool(tool(), scope: .app)
        await state.runTool(appRef, input: nil)

        let relaunched = AppState(tmux: FakeTmux(), store: store, shell: "/bin/zsh")
        relaunched.load()
        #expect(relaunched.toolRuns[appRef.id]?.count == 1)
    }
}
