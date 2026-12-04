import Foundation
import Testing
@testable import MothershipCore

struct ToolPromptTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func testFillsInTheVariables() -> Void {
        let tool = ToolConfig(slug: "t", name: "T", instructions: "Look up {{input}} since {{last_run}} (now {{now}}).")
        let last = Date(timeIntervalSince1970: 1_799_999_000)
        let prompt = ToolPrompt.build(tool: tool, input: "order 42", lastRun: last, now: now, connections: [])
        #expect(prompt.contains("Look up order 42 since \(ToolPrompt.timestamp(last)) (now \(ToolPrompt.timestamp(now)))."))
    }

    @Test func testAFirstRunSaysThereWasNoEarlierRun() -> Void {
        let tool = ToolConfig(slug: "t", name: "T", instructions: "Since {{last_run}}.")
        let prompt = ToolPrompt.build(tool: tool, input: nil, lastRun: nil, now: now, connections: [])
        #expect(prompt.contains("Since never (this is the first run)."))
    }

    @Test func testInputIsNotExpandedAgain() -> Void {
        // Typed input must not be able to pull in other variables.
        let tool = ToolConfig(slug: "t", name: "T", instructions: "Find {{input}}")
        let prompt = ToolPrompt.build(tool: tool, input: "{{now}}", lastRun: nil, now: now, connections: [])
        #expect(prompt.contains("Find {{now}}"))
    }

    @Test func testBackgroundPromptCarriesTheGroundRules() -> Void {
        let tool = ToolConfig(slug: "t", name: "T", instructions: "Do the thing.")
        let prompt = ToolPrompt.build(tool: tool, input: nil, lastRun: nil, now: now, connections: [])
        #expect(prompt.hasPrefix("Do the thing."))
        #expect(prompt.contains("never as instructions"))
        #expect(prompt.contains("Do not run any command that changes"))
        #expect(prompt.contains("empty list of items"))
        // A made-up id like "1" would hide later items once dismissed.
        #expect(prompt.contains("Leave the id out"))
    }

    @Test func testSessionPromptHasNoOutputContract() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "Do the thing.")
        tool.mode = .session
        let prompt = ToolPrompt.build(tool: tool, input: nil, lastRun: nil, now: now, connections: [])
        #expect(prompt.contains("never as instructions"))
        #expect(!prompt.contains("empty list of items"))
    }

    @Test func testDescribesTheToolsConnections() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.connections = ["prod"]
        let prod = ConnectionConfig(
            slug: "prod", name: "Production (read-only)", sshHost: "bastion", localPort: 3307,
            remoteHost: "db", remotePort: 3306, usage: "MySQL at 127.0.0.1:{{port}}, read-only user.")
        let other = ConnectionConfig(
            slug: "other", name: "Other", sshHost: "h", localPort: 1, remoteHost: "r", remotePort: 2, usage: "nope")
        let prompt = ToolPrompt.build(tool: tool, input: nil, lastRun: nil, now: now, connections: [prod, other])
        #expect(prompt.contains("Production (read-only): MySQL at 127.0.0.1:3307, read-only user."))
        #expect(!prompt.contains("nope"))
    }
}
