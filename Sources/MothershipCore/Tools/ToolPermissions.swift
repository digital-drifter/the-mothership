import Foundation

/// A rule the user could add so a refused call is allowed next time.
public struct RuleSuggestion: Identifiable, Equatable, Sendable {
    /// The Claude Code permission rule.
    public var rule: String
    /// What it allows, in plain words.
    public var label: String
    /// The refused call it came from, as the run attempted it.
    public var attempt: String
    /// Set when the rule allows far more than it looks like.
    public var caution: String?
    /// True only for a connector tool that plainly just reads; only these are allowed several at a time.
    public var isBulkSafe = false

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

    /// Programs that run whatever they are given, so a rule for one of them allows almost anything.
    static let wrappers: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish", "env", "sudo", "doas", "xargs", "nohup", "time", "timeout",
        "watch", "eval", "exec", "command", "nice", "find", "awk", "python", "python3", "perl", "ruby", "node",
        "php", "osascript", "ssh",
    ]

    /// Programs that only look at things. Only these are suggested without a caution: a list of what is
    /// known to be harmless holds up better than a list of what is known to be dangerous.
    static let lookers: Set<String> = [
        "ls", "cat", "head", "tail", "grep", "egrep", "fgrep", "wc", "uniq", "cut", "tr", "diff",
        "file", "stat", "du", "df", "ps", "pwd", "whoami", "date", "echo", "printf", "basename", "dirname",
        "which", "jq",
    ]

    /// Words in a connector tool's name that mean it reads.
    static let readingWords: Set<String> = ["read", "get", "list", "search", "find", "view", "fetch", "lookup", "show"]

    /// Words in a connector tool's name that mean it sends or changes something.
    static let actingWords = [
        "send", "post", "create", "update", "delete", "remove", "add", "write", "schedule", "upload", "edit",
        "set", "move", "archive", "invite", "reply", "complete", "trash", "share", "merge", "close", "run", "exec",
        "execute", "purge", "revoke", "drop", "clear", "kill", "destroy", "cancel", "approve", "reject", "publish",
        "submit", "import", "sync", "grant", "reset", "rename", "mark", "assign", "toggle", "enable", "disable",
        "start", "stop", "restart", "deploy", "trigger", "call", "pay", "charge", "refund", "transfer", "order",
        "book", "register", "subscribe", "unsubscribe", "join", "leave", "lock", "unlock", "rotate", "generate",
        "put", "patch", "insert", "modify", "change", "save", "apply", "accept", "decline", "forward", "draft",
    ]

    /// What to warn about before allowing every use of this program, or nil for one that only looks.
    static func caution(forProgram program: String) -> String? {
        var name = program.lowercased()
        // "python3.11" is still python.
        while let last = name.last, last.isNumber || last == "." { name.removeLast() }
        if wrappers.contains(name) || wrappers.contains(program.lowercased()) {
            return "\(program) runs other programs, so this allows almost anything."
        }
        return lookers.contains(program) ? nil : "Check what \(program) can do before allowing every use of it."
    }

    /// What to warn about before allowing this whole tool, or nil for a connector tool that plainly just
    /// reads. Fails closed: a name that doesn't say it reads is warned about.
    static func caution(forTool tool: String) -> String? {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return "This allows every use of \(tool)." }
        let words = Self.words(in: parts[2...].joined(separator: "_"))
        if words.contains(where: { actingWords.contains($0) }) { return "This looks like it sends or changes something." }
        // The name has to lead with what it does ("read_channel", "slack_read_channel"); a reading word
        // further in ("records_bulk_get") doesn't say enough. Names are only a hint, so anything unclear is
        // warned about and left for the user to allow one at a time.
        return words.prefix(2).contains(where: { readingWords.contains($0) })
            ? nil : "Check what this tool does before allowing it."
    }

    /// "read_channel", "searchUsers" and "list-items" as lowercase words.
    static func words(in name: String) -> [String] {
        var words: [String] = [""]
        for character in name {
            if character == "_" || character == "-" || character == " " {
                words.append("")
            } else if character.isUppercase, words.last?.last?.isLowercase == true {
                words.append(character.lowercased())
            } else {
                words[words.count - 1] += character.lowercased()
            }
        }
        return words.filter { !$0.isEmpty }
    }

    /// The rules that may be allowed in one go: connector tools that plainly just read. A shell program or a
    /// file rule is never among them, because even one that only looks can usually be made to do more.
    public static func safeRules(in suggestions: [RuleSuggestion]) -> [String] {
        suggestions.filter(\.isBulkSafe).map(\.rule)
    }

    /// True when the text is one well-formed rule and cannot be read as several: no comma or line break,
    /// and at most one pair of brackets, closing at the end. Suggestions are built from what a run
    /// attempted, which is shaped by what it read, so they are checked before they are stored.
    public static func isSingleRule(_ rule: String) -> Bool {
        guard !rule.isEmpty, !rule.contains(","), !rule.contains(where: { $0.isNewline }) else { return false }
        let opens = rule.filter { $0 == "(" }.count
        let closes = rule.filter { $0 == ")" }.count
        guard opens == closes, opens <= 1 else { return false }
        return opens == 0 || (rule.hasSuffix(")") && !rule.hasPrefix("("))
    }

    /// `rules` appended to `existing`, without repeats.
    public static func adding(_ rules: [String], to existing: [String]) -> [String] {
        var result = existing
        for rule in rules where !result.contains(rule) { result.append(rule) }
        return result
    }

    /// One suggestion per thing a run was refused, in the order it was refused, leaving out what
    /// `allowed` already covers. `denials` are a run's refused calls as `ToolResult` describes them.
    public static func suggestions(
        denials: [String], allowed: [String],
        isRegularFile: (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            let expanded = (path as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
    ) -> [RuleSuggestion] {
        var suggestions: [RuleSuggestion] = []
        for denial in denials {
            let found: [RuleSuggestion]
            if denial.hasPrefix("Bash: ") {
                let command = String(denial.dropFirst("Bash: ".count))
                found = programs(in: command)
                    .filter { program in isPlainName(program, extra: ".+-") && !covers(allowed, program: program) }
                    .map { program in
                        RuleSuggestion(
                            rule: "Bash(\(program) *)", label: "Run \(program)", attempt: command,
                            caution: caution(forProgram: program))
                    }
            } else if denial.hasPrefix("Read: ") {
                let path = String(denial.dropFirst("Read: ".count))
                // In a rule an absolute path starts with two slashes; one slash means the project folder.
                let rule = path.hasPrefix("/") ? "Read(/\(path))" : "Read(\(path))"
                // Nothing that is a pattern character in a rule; such a path can't be offered safely.
                let isPlainPath = !path.contains { "(),*?[]!\\".contains($0) || $0.isNewline }
                // Judged by what is on disk, not by how the path looks: only one existing file is free of warnings.
                let isOneFile = path.hasPrefix("/") && !path.hasSuffix("/")
                    && !path.components(separatedBy: "/").contains("..") && isRegularFile(path)
                found = !isPlainPath || allowed.contains(rule) ? [] : [
                    RuleSuggestion(
                        rule: rule, label: "Read \(path)", attempt: path,
                        caution: isOneFile ? nil : "This isn't one existing file, so it may allow reading a whole folder."),
                ]
            } else if !denial.contains(": ") {
                // A bare "Bash" would allow every command, so it is never offered at all.
                let caution = caution(forTool: denial)
                found = denial == "Bash" || !isPlainName(denial, extra: "_-") || covers(allowed, tool: denial) ? [] : [
                    RuleSuggestion(
                        rule: denial, label: label(forTool: denial), attempt: denial, caution: caution,
                        isBulkSafe: caution == nil),
                ]
            } else {
                found = []
            }
            for suggestion in found
            where isSingleRule(suggestion.rule) && !suggestions.contains(where: { $0.rule == suggestion.rule }) {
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

    /// Only ASCII letters, digits and the given extra characters: nothing that means something in a rule.
    private static func isPlainName(_ name: String, extra: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { scalar in
            (scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))) || extra.unicodeScalars.contains(scalar)
        }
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
