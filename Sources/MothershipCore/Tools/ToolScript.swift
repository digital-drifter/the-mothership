import Foundation

/// The shell script one tool run executes inside its tmux session.
public enum ToolScript {
    public static let promptFile = "prompt.txt"
    public static let resultFile = "result.json"
    public static let errorFile = "stderr.log"
    public static let scriptFile = "run.sh"
    /// The script's exit code when the tool's folder is gone.
    public static let missingFolderExitCode = 97

    /// What a background run must answer with; passed to Claude Code as `--json-schema`.
    public static let resultSchema = """
        {"type":"object","properties":{"summary":{"type":"string"},"items":{"type":"array","items":{"type":"object",\
        "properties":{"id":{"type":"string"},"title":{"type":"string"},"source":{"type":"string"},\
        "body":{"type":"string"},"reply":{"type":"string"},"commands":{"type":"array","items":{"type":"object",\
        "properties":{"label":{"type":"string"},"command":{"type":"string"}},"required":["label","command"]}}},\
        "required":["title","body"]}}},"required":["summary","items"]}
        """

    /// `claude` is the Claude Code command: its name, to be found on the login shell's PATH, or a full path.
    public static func make(
        tool: ToolConfig, runDirectory: String, workingDirectory: String, claude: String = "claude"
    ) -> String {
        var flags: [String] = []
        if tool.mode == .background {
            // dontAsk: anything the tool's rules don't allow is refused, never asked about.
            flags += ["-p", "--output-format json", "--json-schema \(quote(resultSchema))", "--permission-mode dontAsk"]
            // Only the user's own Claude Code settings apply; a project's settings can't widen an unattended run.
            flags.append("--setting-sources user")
            flags.append("--max-turns \(tool.maxTurns)")
            if let budget = tool.maxBudgetUSD { flags.append("--max-budget-usd \(budget)") }
        }
        let model = tool.model.trimmingCharacters(in: .whitespaces)
        if !model.isEmpty { flags.append("--model \(quote(model))") }
        // One comma-separated argument each, so the option never swallows what follows it.
        if !tool.allow.isEmpty { flags.append("--allowedTools \(quote(tool.allow.joined(separator: ",")))") }
        if !tool.deny.isEmpty { flags.append("--disallowedTools \(quote(tool.deny.joined(separator: ",")))") }

        let prompt = quote(runDirectory + "/" + promptFile)
        var lines = [
            "#!/bin/sh",
            "# Written by The Mothership for one tool run.",
            // A key in the environment would be used (and billed) instead of the signed-in subscription.
            "unset ANTHROPIC_API_KEY",
            "cd \(quote(workingDirectory)) || exit \(missingFolderExitCode)",
        ]
        switch tool.mode {
        case .background:
            let result = quote(runDirectory + "/" + resultFile)
            let errors = quote(runDirectory + "/" + errorFile)
            lines.append("\(quote(claude)) \(flags.joined(separator: " ")) < \(prompt) > \(result) 2> \(errors)")
        case .session:
            lines.append("exec \(quote(claude)) \(flags.joined(separator: " ")) -- \"$(cat \(prompt))\"")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Wraps text so the shell reads it as one literal word.
    public static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
