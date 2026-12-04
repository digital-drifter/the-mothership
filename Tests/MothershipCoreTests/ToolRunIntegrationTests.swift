import Foundation
import Testing
@testable import MothershipCore

private let tmuxPath = TmuxLocator.find(environmentPath: ProcessInfo.processInfo.environment["PATH"])

/// A tool run end to end through a real tmux server, with a stand-in for Claude Code.
@Suite(.enabled(if: tmuxPath != nil), .serialized)
@MainActor
struct ToolRunIntegrationTests {
    private let socket = "ms-test-\(UUID().uuidString.prefix(8))"
    private let directory: URL
    private let client: TmuxClient
    private let state: AppState

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(socket)
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        // Records how it was called, then answers the way `claude -p --output-format json` does.
        let fake = """
            #!/bin/sh
            echo "$@" > "\(directory.path)/argv.txt"
            cat > "\(directory.path)/stdin.txt"
            [ -n "$FAKE_CLAUDE_FAILS" ] && { echo "boom" >&2; exit 3; }
            echo '{"is_error":false,"total_cost_usd":0.01,"structured_output":{"summary":"Done.","items":[{"id":"a1","title":"Found it","body":"In the folder."}]}}'
            """
        let claude = bin.appendingPathComponent("claude")
        try Data(fake.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)

        let config = try TmuxConfig.install(in: directory)
        client = TmuxClient(tmuxPath: tmuxPath ?? "", configPath: config.path, socketName: socket)
        let store = ProjectStore(url: directory.appendingPathComponent("data/projects.json"))
        try store.save(MothershipConfig(version: 1, enabledAgents: [], projects: []))
        state = AppState(tmux: client, store: store, shell: "/bin/sh")
        // By full path: a login shell puts the user's own PATH first, and would find the real Claude Code.
        state.claudeCommand = claude.path
        state.load()
    }

    private func cleanup() async -> Void {
        try? await client.killServer()
        removeTmuxSocket(named: socket)
        try? FileManager.default.removeItem(at: directory)
    }

    private func waitForFinishedRun(_ ref: ToolRef) async throws -> ToolRun? {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            await state.refresh()
            if let run = state.toolRuns[ref.id]?.first, run.finishedAt != nil { return run }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    @Test func testABackgroundRunEndsUpAsAResult() async throws -> Void {
        var tool = ToolConfig(slug: "", name: "Finder", instructions: "Find {{input}}.")
        tool.allow = ["Bash(ls *)"]
        let ref = try #require(state.saveTool(tool, scope: .app))

        let session = await state.runTool(ref, input: "the file")
        let finished = try await waitForFinishedRun(ref)
        let stillListed = try await client.listPanes().map(\.sessionName)
        let argv = (try? String(contentsOf: directory.appendingPathComponent("argv.txt"), encoding: .utf8)) ?? ""
        let stdin = (try? String(contentsOf: directory.appendingPathComponent("stdin.txt"), encoding: .utf8)) ?? ""
        await cleanup()
        let run = try #require(finished)

        #expect(run.failure == nil)
        #expect(run.summary == "Done.")
        #expect(run.items.map(\.title) == ["Found it"])
        #expect(run.costUSD == 0.01)
        #expect(argv.contains("-p --output-format json --json-schema"))
        #expect(argv.contains("--permission-mode dontAsk"))
        #expect(argv.contains("--allowedTools Bash(ls *)"))
        #expect(stdin.hasPrefix("Find the file."))
        // The finished run's session is closed.
        #expect(session != nil)
        #expect(stillListed.isEmpty)
    }
}
