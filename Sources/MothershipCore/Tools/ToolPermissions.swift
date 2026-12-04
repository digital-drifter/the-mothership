import Foundation

/// A rule the user could add so a refused call is allowed next time.
public struct RuleSuggestion: Identifiable, Equatable, Sendable {
    /// The Claude Code permission rule.
    public var rule: String
    /// What it allows, in plain words.
    public var label: String

    public var id: String { rule }
}

/// A named set of rules offered in the tool form.
public struct RulePreset: Identifiable, Equatable, Sendable {
    public var name: String
    public var rules: [String]

    public var id: String { name }
}

/// Helps the user say what a tool may use, in Claude Code's permission rules.
public enum ToolPermissions {
    public static let allowPresets = [
        RulePreset(name: "Slack: read and search", rules: [
            "mcp__claude_ai_Slack__slack_read_*", "mcp__claude_ai_Slack__slack_search_*",
            "mcp__claude_ai_Slack__slack_list_*", "mcp__claude_ai_Slack__slack_get_reactions",
        ]),
        RulePreset(name: "Git: look, don't touch", rules: [
            "Bash(git status *)", "Bash(git log *)", "Bash(git diff *)", "Bash(git show *)", "Bash(git branch *)",
        ]),
        RulePreset(name: "Database client (mysql)", rules: ["Bash(mysql *)"]),
        RulePreset(name: "Web: search and fetch pages", rules: ["WebSearch", "WebFetch"]),
    ]

    public static let denyPresets = [
        RulePreset(name: "Slack: sending and changing", rules: [
            "mcp__claude_ai_Slack__slack_send_*", "mcp__claude_ai_Slack__slack_schedule_*",
            "mcp__claude_ai_Slack__slack_create_*", "mcp__claude_ai_Slack__slack_update_*",
            "mcp__claude_ai_Slack__slack_add_*", "mcp__claude_ai_Slack__slack_complete_file_upload",
        ]),
        RulePreset(name: "Changing files", rules: ["Edit", "Write", "NotebookEdit"]),
    ]

    /// `rules` appended to `existing`, without repeats.
    public static func adding(_ rules: [String], to existing: [String]) -> [String] {
        var result = existing
        for rule in rules where !result.contains(rule) { result.append(rule) }
        return result
    }

    /// One suggestion per thing a run was refused, in the order it was refused, leaving out what
    /// `allowed` already covers. `denials` are a run's refused calls as `ToolResult` describes them.
    public static func suggestions(denials: [String], allowed: [String]) -> [RuleSuggestion] {
        var suggestions: [RuleSuggestion] = []
        for denial in denials {
            let found: [RuleSuggestion]
            if denial.hasPrefix("Bash: ") {
                found = programs(in: String(denial.dropFirst("Bash: ".count)))
                    .filter { program in !covers(allowed, program: program) }
                    .map { RuleSuggestion(rule: "Bash(\($0) *)", label: "Run \($0)") }
            } else if denial.hasPrefix("Read: ") {
                let path = String(denial.dropFirst("Read: ".count))
                // In a rule an absolute path starts with two slashes; one slash means the project folder.
                let rule = path.hasPrefix("/") ? "Read(/\(path))" : "Read(\(path))"
                found = allowed.contains(rule) ? [] : [RuleSuggestion(rule: rule, label: "Read \(path)")]
            } else if !denial.contains(": ") {
                found = covers(allowed, tool: denial) ? [] : [RuleSuggestion(rule: denial, label: label(forTool: denial))]
            } else {
                found = []
            }
            for suggestion in found where !suggestions.contains(where: { $0.rule == suggestion.rule }) {
                suggestions.append(suggestion)
            }
        }
        return suggestions
    }

    /// The programs a shell command line runs: the first word of each part between `|`, `;`, `&&` and `||`.
    static func programs(in command: String) -> [String] {
        var segments: [String] = [""]
        var quote: Character?
        var previous: Character?
        for character in command {
            if let open = quote {
                if character == open { quote = nil }
                segments[segments.count - 1].append(character)
            } else if character == "'" || character == "\"" {
                quote = character
                segments[segments.count - 1].append(character)
            } else if character == "|" || character == ";" || character == "&" || character.isNewline {
                if previous != character || character == ";" || character.isNewline { segments.append("") }
            } else {
                segments[segments.count - 1].append(character)
            }
            previous = character
        }
        var programs: [String] = []
        for segment in segments {
            let words = segment.split(whereSeparator: \.isWhitespace)
            // Leading NAME=value words set variables for the command that follows.
            guard let word = words.first(where: { !isAssignment($0) }) else { continue }
            let program = String(word.split(separator: "/").last ?? word)
            if !program.isEmpty, !programs.contains(program) { programs.append(program) }
        }
        return programs
    }

    private static func isAssignment(_ word: Substring) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func covers(_ allowed: [String], program: String) -> Bool {
        allowed.contains { rule in
            ["Bash", "Bash(*)", "Bash(\(program))", "Bash(\(program) *)", "Bash(\(program):*)", "Bash(\(program)*)"].contains(rule)
        }
    }

    private static func covers(_ allowed: [String], tool: String) -> Bool {
        allowed.contains { rule in
            if rule == tool { return true }
            if rule.hasSuffix("*") { return tool.hasPrefix(rule.dropLast()) }
            // A bare server name allows all of that server's tools.
            return tool.hasPrefix(rule + "__")
        }
    }

    /// "mcp__claude_ai_Slack__slack_read_channel" → "Slack: slack read channel".
    private static func label(forTool name: String) -> String {
        let parts = name.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return "Use \(name)" }
        var server = parts[1]
        for prefix in ["claude_ai_", "plugin_"] where server.hasPrefix(prefix) { server.removeFirst(prefix.count) }
        let tool = parts[2...].joined(separator: " ").replacingOccurrences(of: "_", with: " ")
        return "\(server.replacingOccurrences(of: "_", with: " ")): \(tool)"
    }
}
