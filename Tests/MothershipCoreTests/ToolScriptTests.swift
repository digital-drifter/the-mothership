import Foundation
import Testing
@testable import MothershipCore

struct ToolScriptTests {
    @Test func testQuotesForTheShell() -> Void {
        #expect(ToolScript.quote("plain") == "'plain'")
        #expect(ToolScript.quote("it's $HOME; rm") == "'it'\\''s $HOME; rm'")
    }

    @Test func testBackgroundScriptRunsClaudeHeadless() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.allow = ["Bash(mysql *)", "mcp__claude_ai_Slack__slack_read_channel"]
        tool.deny = ["mcp__claude_ai_Slack__slack_send_message"]
        tool.model = "haiku"
        tool.maxTurns = 12
        tool.maxBudgetUSD = 0.5
        let script = ToolScript.make(tool: tool, runDirectory: "/runs/it's/1", workingDirectory: "/work dir")

        #expect(script.hasPrefix("#!/bin/sh\n"))
        #expect(script.contains("unset ANTHROPIC_API_KEY"))
        #expect(script.contains("cd '/work dir' || exit 97"))
        #expect(script.contains("'claude' -p --output-format json --json-schema "))
        #expect(script.contains("--permission-mode dontAsk"))
        // Only the user's own settings: a project's settings must not widen what a run may do.
        #expect(script.contains("--setting-sources user"))
        #expect(script.contains("--model 'haiku'"))
        #expect(script.contains("--max-turns 12"))
        #expect(script.contains("--max-budget-usd 0.5"))
        #expect(script.contains("--allowedTools 'Bash(mysql *),mcp__claude_ai_Slack__slack_read_channel'"))
        #expect(script.contains("--disallowedTools 'mcp__claude_ai_Slack__slack_send_message'"))
        #expect(script.contains("< '/runs/it'\\''s/1/prompt.txt' > '/runs/it'\\''s/1/result.json' 2> '/runs/it'\\''s/1/stderr.log'"))
    }

    @Test func testOptionalFlagsAreLeftOutWhenUnset() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.model = ""
        let script = ToolScript.make(tool: tool, runDirectory: "/r", workingDirectory: "/w")
        #expect(!script.contains("--model"))
        #expect(!script.contains("--max-budget-usd"))
        #expect(!script.contains("--allowedTools"))
        #expect(!script.contains("--disallowedTools"))
    }

    @Test func testSessionScriptStartsAnInteractiveClaudeWithThePrompt() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.mode = .session
        tool.allow = ["Bash(ls *)"]
        let script = ToolScript.make(tool: tool, runDirectory: "/r", workingDirectory: "/w")
        #expect(!script.contains(" -p "))
        #expect(!script.contains("--json-schema"))
        #expect(!script.contains("dontAsk"))
        #expect(!script.contains("--setting-sources"))
        #expect(script.contains("--allowedTools 'Bash(ls *)'"))
        #expect(script.contains("exec 'claude' "))
        #expect(script.contains("-- \"$(cat '/r/prompt.txt')\""))
    }

    @Test func testTheSchemaIsValidJSONNamingTheResultFields() throws -> Void {
        let object = try JSONSerialization.jsonObject(with: Data(ToolScript.resultSchema.utf8)) as? [String: Any]
        let properties = object?["properties"] as? [String: Any]
        #expect(properties?["summary"] != nil)
        #expect(properties?["items"] != nil)
    }

    @Test func testRulesWithAQuoteCannotBreakOutOfTheScript() -> Void {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.allow = ["Bash(echo 'hi'; touch /tmp/x)"]
        let script = ToolScript.make(tool: tool, runDirectory: "/r", workingDirectory: "/w")
        #expect(script.contains("--allowedTools 'Bash(echo '\\''hi'\\''; touch /tmp/x)'"))
    }
}
