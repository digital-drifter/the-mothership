import Foundation
import Testing
@testable import MothershipCore

struct ToolConfigTests {
    @Test func testAFileWithoutToolsLoadsWithNone() throws -> Void {
        let json = #"{"version":1,"enabledAgents":["claude"],"projects":[{"slug":"a","name":"A","path":"/a","commands":[]}]}"#
        let config = try JSONDecoder().decode(MothershipConfig.self, from: Data(json.utf8))
        #expect(config.tools.isEmpty)
        #expect(config.connections.isEmpty)
        #expect(config.projects[0].tools.isEmpty)
    }

    @Test func testAToolWithOnlyItsEssentialsGetsDefaults() throws -> Void {
        let json = #"{"slug":"triage","name":"Triage","instructions":"Do it."}"#
        let tool = try JSONDecoder().decode(ToolConfig.self, from: Data(json.utf8))
        #expect(tool.mode == .background)
        #expect(tool.model == ToolConfig.defaultModel)
        #expect(tool.maxTurns == ToolConfig.defaultMaxTurns)
        #expect(tool.inputLabel == nil)
        #expect(tool.intervalMinutes == nil)
        #expect(tool.times.isEmpty)
        #expect(!tool.isPaused)
        #expect(tool.allow.isEmpty && tool.deny.isEmpty && tool.connections.isEmpty)
        #expect(tool.maxBudgetUSD == nil)
    }

    @Test func testConfigWithToolsAndConnectionsRoundTrips() throws -> Void {
        var tool = ToolConfig(slug: "triage", name: "Triage", instructions: "Read {{input}}")
        tool.mode = .session
        tool.inputLabel = "Order number"
        tool.intervalMinutes = 5
        tool.times = [ScheduledTime(weekdays: [2, 3], hour: 9, minute: 30)]
        tool.allow = ["Bash(mysql *)"]
        tool.deny = ["mcp__claude_ai_Slack__slack_send_message"]
        tool.connections = ["prod"]
        tool.maxBudgetUSD = 0.5
        let connection = ConnectionConfig(
            slug: "prod", name: "Production (read-only)", sshHost: "bastion", localPort: 3307,
            remoteHost: "db.internal", remotePort: 3306, usage: "MySQL at 127.0.0.1:{{port}}")
        var project = ProjectConfig(slug: "a", name: "A", path: "/a", commands: [])
        project.tools = [tool]
        var config = MothershipConfig(version: 1, enabledAgents: [], projects: [project])
        config.tools = [tool]
        config.connections = [connection]

        let decoded = try JSONDecoder().decode(MothershipConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded == config)
    }

    @Test func testScopeNamesItsProject() -> Void {
        #expect(ToolScope.app.projectID == "_app")
        #expect(ToolScope.project("web").projectID == "web")
        #expect(ToolScope(projectID: "_app") == .app)
        #expect(ToolScope(projectID: "web") == .project("web"))
        // No project can take the app-wide id: slugs never contain an underscore.
        #expect(Slug.make("_app") != ToolScope.app.projectID)
    }

    @Test func testToolsAreFoundByScope() -> Void {
        let appTool = ToolConfig(slug: "one", name: "One", instructions: "x")
        let projectTool = ToolConfig(slug: "two", name: "Two", instructions: "y")
        var project = ProjectConfig(slug: "web", name: "Web", path: "/w", commands: [])
        project.tools = [projectTool]
        var config = MothershipConfig(version: 1, enabledAgents: [], projects: [project])
        config.tools = [appTool]

        #expect(config.tools(in: .app) == [appTool])
        #expect(config.tools(in: .project("web")) == [projectTool])
        #expect(config.tools(in: .project("gone")).isEmpty)
        #expect(config.tool("two", in: .project("web")) == projectTool)
        #expect(config.tool("two", in: .app) == nil)
    }
}
