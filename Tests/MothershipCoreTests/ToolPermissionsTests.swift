import Foundation
import Testing
@testable import MothershipCore

struct ToolPermissionsTests {
    @Test func testFindsTheProgramsInAShellCommand() -> Void {
        #expect(ToolPermissions.programs(in: "ls -la") == ["ls"])
        #expect(ToolPermissions.programs(in: "grep -E '^(DB_|SSH)' .env | sed -E 's/x/y/' ; ls ~/.ssh | head -30")
            == ["grep", "sed", "ls", "head"])
        #expect(ToolPermissions.programs(in: "cd /tmp && FOO=1 /usr/bin/env python3 x.py || echo no") == ["cd", "env", "echo"])
        #expect(ToolPermissions.programs(in: "echo 'a | b; c' | wc -l") == ["echo", "wc"])
        #expect(ToolPermissions.programs(in: "  ") == [])
    }

    @Test func testSuggestsARulePerRefusedCall() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: [
                "Bash: ps aux | grep ssh", "mcp__claude_ai_Slack__slack_search_channels",
                "mcp__claude_ai_Slack__slack_search_channels", "Read: /etc/hosts", "Bash: grep x y",
            ], allowed: [])
        #expect(suggestions.map(\.rule) == [
            "Bash(ps *)", "Bash(grep *)", "mcp__claude_ai_Slack__slack_search_channels", "Read(//etc/hosts)",
        ])
        #expect(suggestions.map(\.label) == [
            "Run ps", "Run grep", "Slack: slack search channels", "Read /etc/hosts",
        ])
    }

    @Test func testACraftedCallCannotSmuggleInAnotherRule() -> Void {
        // What a run tried is shaped by what it read, so it is never trusted as rule text.
        let suggestions = ToolPermissions.suggestions(
            denials: [
                "Read: /x),Bash(rm *", "Read: /tmp/a,b", "Read: /tmp/star*", "Read: /tmp/two\nlines",
                "Bash: evil),Bash(rm x", "Bash: 'quoted prog' y", "mcp__s__t),Bash(rm *", "mcp__s__t,Write", "Write",
            ], allowed: [])
        #expect(suggestions.map(\.rule) == ["Write"])
        for suggestion in suggestions {
            #expect(!suggestion.rule.contains(","))
            #expect(suggestion.rule.filter { $0 == "(" }.count <= 1)
        }
    }

    @Test func testProgramsThatRunOtherProgramsCarryAWarning() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: ["Bash: env FOO=1 python3 x.py | grep ok; sudo ls; bash -c 'rm -rf x'; xargs rm"], allowed: [])
        let cautioned = suggestions.filter { $0.caution?.contains("runs other programs") == true }.map(\.rule)
        #expect(cautioned == ["Bash(env *)", "Bash(sudo *)", "Bash(bash *)", "Bash(xargs *)"])
        #expect(suggestions.first { $0.rule == "Bash(grep *)" }?.caution == nil)
        // "Allow All" never includes a shell rule: even a program that only looks has flags that do more.
        #expect(ToolPermissions.safeRules(in: suggestions).isEmpty)
    }

    @Test func testOnlyProgramsKnownToJustLookAreFreeOfWarnings() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: ["Bash: ls ~ | grep x | head -2; Python3.11 x.py; BASH -c y; mystery --flag; sed -i s/a/b/ f"], allowed: [])
        let clean = suggestions.filter { $0.caution == nil }.map(\.rule)
        #expect(clean == ["Bash(ls *)", "Bash(grep *)", "Bash(head *)"])
        #expect(suggestions.first { $0.rule == "Bash(Python3.11 *)" }?.caution?.contains("runs other programs") == true)
        #expect(suggestions.first { $0.rule == "Bash(BASH *)" }?.caution?.contains("runs other programs") == true)
        #expect(suggestions.first { $0.rule == "Bash(mystery *)" }?.caution != nil)
        #expect(suggestions.first { $0.rule == "Bash(sed *)" }?.caution != nil)
    }

    @Test func testBroadOrOddReadRulesAreWarnedAboutOrDropped() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: ["Read: /etc/hosts", "Read: /Users/x/", "Read: /", "Read: ~", "Read: /tmp/a[b]", "Read: /tmp/q?", "Read: /tmp/!x", "Read: /tmp/b\\c"],
            allowed: [])
        #expect(suggestions.map(\.rule) == ["Read(//etc/hosts)", "Read(//Users/x/)", "Read(//)", "Read(~)"])
        #expect(suggestions.map { $0.caution == nil } == [true, false, false, false])
    }

    @Test func testWholeToolsAndToolsThatSendAreNeverAllowedInBulk() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: [
                "Bash", "Write", "WebFetch", "mcp__claude_ai_Slack__slack_read_channel",
                "mcp__claude_ai_Slack__slack_send_message", "mcp__x__delete_record", "mcp__x__create_thing",
            ], allowed: [])
        // A bare Bash rule would allow every command, so it is never offered.
        #expect(!suggestions.contains { $0.rule == "Bash" })
        #expect(ToolPermissions.safeRules(in: suggestions) == ["mcp__claude_ai_Slack__slack_read_channel"])
        #expect(suggestions.first { $0.rule == "mcp__claude_ai_Slack__slack_send_message" }?.caution != nil)
    }

    @Test func testProgramsWithFlagsThatWriteOrRunAreWarnedAbout() -> Void {
        let suggestions = ToolPermissions.suggestions(denials: ["Bash: sort x | rg y | tree"], allowed: [])
        #expect(suggestions.map { $0.caution != nil } == [true, true, true])
    }

    @Test func testOnlyConnectorToolsThatClearlyReadAreAllowedInBulk() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: [
                "mcp__a__read_channel", "mcp__a__searchUsers", "mcp__a__list-items", "mcp__a__get_thing",
                "mcp__a__sendMessage", "mcp__a__mystery", "mcp__a__read_and_delete", "mcp__a__run_query",
                "Bash: ls", "Read: /etc/hosts",
            ], allowed: [])
        #expect(ToolPermissions.safeRules(in: suggestions) == [
            "mcp__a__read_channel", "mcp__a__searchUsers", "mcp__a__list-items", "mcp__a__get_thing",
        ])
        for rule in ["mcp__a__sendMessage", "mcp__a__mystery", "mcp__a__read_and_delete", "mcp__a__run_query"] {
            #expect(suggestions.first { $0.rule == rule }?.caution != nil)
        }
    }

    @Test func testAReadingWordMustLeadTheNameAndNothingElseMayAct() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: [
                "mcp__a__slack_read_channel", "mcp__a__get_and_purge", "mcp__a__records_bulk_get", "mcp__a__list_then_revoke",
                "mcp__a__search_public_and_private",
            ], allowed: [])
        #expect(ToolPermissions.safeRules(in: suggestions) == ["mcp__a__slack_read_channel", "mcp__a__search_public_and_private"])
    }

    @Test func testAReadRuleIsOnlyFreeOfWarningsForAnExistingFile() -> Void {
        let files: Set<String> = ["/data/report.txt"]
        let suggestions = ToolPermissions.suggestions(
            denials: ["Read: /data/report.txt", "Read: /data", "Read: /data/missing.txt", "Read: /data/../etc/x", "Read: ~/notes"],
            allowed: [], isRegularFile: { files.contains($0) })
        #expect(suggestions.map { $0.caution == nil } == [true, false, false, false, false])
        #expect(ToolPermissions.safeRules(in: suggestions).isEmpty)
    }

    @Test func testASuggestionShowsTheCallItCameFrom() -> Void {
        let suggestions = ToolPermissions.suggestions(denials: ["Bash: ps aux | grep ssh"], allowed: [])
        #expect(suggestions.map(\.attempt) == ["ps aux | grep ssh", "ps aux | grep ssh"])
    }

    @Test func testLeavesOutWhatIsAlreadyAllowed() -> Void {
        let suggestions = ToolPermissions.suggestions(
            denials: ["Bash: ls ~ | head", "mcp__claude_ai_Slack__slack_read_channel", "mcp__x__y"],
            allowed: ["Bash(ls *)", "mcp__claude_ai_Slack__slack_read_*", "Bash(head:*)"])
        #expect(suggestions.map(\.rule) == ["mcp__x__y"])
    }

    @Test func testPresetsHaveNamesAndRules() -> Void {
        #expect(!ToolPermissions.allowPresets.isEmpty && !ToolPermissions.denyPresets.isEmpty)
        for preset in ToolPermissions.allowPresets + ToolPermissions.denyPresets {
            #expect(!preset.name.isEmpty)
            #expect(!preset.rules.isEmpty)
        }
        let slackRead = ToolPermissions.allowPresets.first { $0.name.contains("Slack") }
        #expect(slackRead?.rules.contains("mcp__claude_ai_Slack__slack_read_*") == true)
        // Reading Slack must never bring a way to post with it.
        #expect(slackRead?.rules.contains { $0.contains("send") || $0.contains("create") } == false)
    }

    @Test func testAddingRulesKeepsOrderAndSkipsRepeats() -> Void {
        #expect(ToolPermissions.adding(["b", "c", "a"], to: ["a", "b"]) == ["a", "b", "c"])
    }
}
