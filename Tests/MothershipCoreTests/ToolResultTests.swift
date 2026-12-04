import Foundation
import Testing
@testable import MothershipCore

struct ToolResultTests {
    private func parse(_ json: String, stderr: String = "", exitCode: Int = 0) -> ToolOutcome {
        ToolResult.parse(Data(json.utf8), stderr: stderr, exitCode: exitCode)
    }

    @Test func testParsesASuccessfulRun() -> Void {
        let outcome = parse("""
            {"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"abc",
             "total_cost_usd":0.0123,"permission_denials":[],
             "structured_output":{"summary":"One request.","items":[
               {"id":"171.5","title":"Clear order 42","source":"#ops · Dana","body":"Dana asks to clear it.",
                "reply":"On it.","commands":[{"label":"Clear","command":"php artisan orders:clear 42"}]},
               {"title":"FYI","body":"Nothing to do."}]}}
            """)
        #expect(outcome.failure == nil)
        #expect(outcome.summary == "One request.")
        #expect(outcome.costUSD == 0.0123)
        #expect(outcome.sessionID == "abc")
        #expect(outcome.items.count == 2)
        #expect(outcome.items[0] == ToolItem(
            id: "171.5", title: "Clear order 42", source: "#ops · Dana", body: "Dana asks to clear it.",
            reply: "On it.", commands: [ToolCommand(label: "Clear", command: "php artisan orders:clear 42")]))
        #expect(outcome.items[1].commands.isEmpty)
        #expect(outcome.items[1].reply == nil)
    }

    @Test func testListsDeniedCalls() -> Void {
        let outcome = parse("""
            {"subtype":"success","is_error":false,"structured_output":{"summary":"s","items":[]},
             "permission_denials":[{"tool_name":"Bash","tool_input":{"command":"rm -rf /"}},
                                   {"tool_name":"Read","tool_input":{"file_path":"/etc/hosts"}},
                                   {"tool_name":"mcp__claude_ai_Slack__slack_send_message","tool_input":{}}]}
            """)
        #expect(outcome.denials == ["Bash: rm -rf /", "Read: /etc/hosts", "mcp__claude_ai_Slack__slack_send_message"])
    }

    @Test func testAnErrorResultIsAFailure() -> Void {
        let outcome = parse(#"{"subtype":"error_max_turns","is_error":true,"total_cost_usd":0.2}"#, exitCode: 1)
        #expect(outcome.failure == "Stopped after reaching the turn limit.")
        #expect(outcome.costUSD == 0.2)
    }

    @Test func testAnErrorSubtypeIsAFailureEvenWhenNotFlagged() -> Void {
        let outcome = parse(#"{"subtype":"error_max_turns","is_error":false}"#)
        #expect(outcome.failure == "Stopped after reaching the turn limit.")
    }

    @Test func testAMissingFolderIsNamed() -> Void {
        #expect(parse("", exitCode: 97).failure == "The tool's folder was not found.")
    }

    @Test func testAnErrorWithTextShowsTheText() -> Void {
        let outcome = parse(#"{"subtype":"error_during_execution","is_error":true,"result":"Credit balance is too low"}"#)
        #expect(outcome.failure == "Credit balance is too low")
    }

    @Test func testASuccessWithoutStructuredOutputIsAFailure() -> Void {
        let outcome = parse(#"{"subtype":"success","is_error":false,"result":"I could not comply."}"#)
        #expect(outcome.failure == "Claude Code answered without the expected result: I could not comply.")
    }

    @Test func testNoOutputReportsWhatWasPrinted() -> Void {
        let outcome = parse("", stderr: "line one\nzsh: command not found: claude\n", exitCode: 127)
        #expect(outcome.failure == "Claude Code produced no result (exit code 127): zsh: command not found: claude")
    }

    @Test func testNoOutputAndNothingPrinted() -> Void {
        #expect(parse("", exitCode: 3).failure == "Claude Code produced no result (exit code 3).")
    }

    @Test func testGarbageIsAFailure() -> Void {
        #expect(parse("not json", exitCode: 0).failure?.hasPrefix("Claude Code produced no result") == true)
    }

    @Test func testItemsMissingTheirTextAreSkipped() -> Void {
        let outcome = parse(#"{"is_error":false,"structured_output":{"summary":"s","items":[{"title":"t"},{"title":"ok","body":"b"},7]}}"#)
        #expect(outcome.items.map(\.title) == ["ok"])
    }
}
