import Foundation

/// One thing a tool run wants the user to look at.
public struct ToolItem: Codable, Equatable, Sendable {
    /// Stays the same when a later run reports the same thing, so it isn't shown twice.
    public var id: String?
    public var title: String
    /// Where it came from, for example a channel and a person.
    public var source: String?
    public var body: String
    /// A drafted reply for the user to copy.
    public var reply: String?
    public var commands: [ToolCommand]

    public init(id: String?, title: String, source: String?, body: String, reply: String?, commands: [ToolCommand]) {
        self.id = id
        self.title = title
        self.source = source
        self.body = body
        self.reply = reply
        self.commands = commands
    }
}

/// A command the tool proposes. The app never runs it; the user copies it.
public struct ToolCommand: Codable, Equatable, Sendable {
    public var label: String
    public var command: String

    public init(label: String, command: String) {
        self.label = label
        self.command = command
    }
}

/// What a finished background run produced.
public struct ToolOutcome: Equatable, Sendable {
    /// Why the run produced nothing usable; nil when it worked.
    public var failure: String?
    public var summary: String
    public var items: [ToolItem]
    public var costUSD: Double?
    /// Calls Claude Code refused because the tool's rules don't allow them.
    public var denials: [String]
    public var sessionID: String?
}

/// Reads the JSON that `claude -p --output-format json` printed.
public enum ToolResult {
    public static func parse(_ data: Data, stderr: String, exitCode: Int) -> ToolOutcome {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let lastLine = stderr.split(whereSeparator: \.isNewline).last.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let detail = lastLine.isEmpty ? "." : ": \(lastLine)"
            let failure = exitCode == ToolScript.missingFolderExitCode
                ? "The tool's folder was not found."
                : "Claude Code produced no result (exit code \(exitCode))\(detail)"
            return ToolOutcome(
                failure: failure, summary: "", items: [],
                costUSD: nil, denials: [], sessionID: nil)
        }
        var outcome = ToolOutcome(
            failure: nil, summary: "", items: [], costUSD: (object["total_cost_usd"] as? NSNumber)?.doubleValue,
            denials: denials(in: object), sessionID: object["session_id"] as? String)
        let text = (object["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let subtype = object["subtype"] as? String
        if object["is_error"] as? Bool == true || subtype?.hasPrefix("error") == true {
            outcome.failure = text.isEmpty ? describe(subtype: subtype) : text
            return outcome
        }
        guard let structured = object["structured_output"] as? [String: Any] else {
            outcome.failure = "Claude Code answered without the expected result" + (text.isEmpty ? "." : ": \(text)")
            return outcome
        }
        outcome.summary = structured["summary"] as? String ?? ""
        outcome.items = (structured["items"] as? [Any] ?? []).compactMap(item)
        return outcome
    }

    private static func item(_ value: Any) -> ToolItem? {
        guard let object = value as? [String: Any], let title = object["title"] as? String,
              let body = object["body"] as? String
        else { return nil }
        let commands = (object["commands"] as? [Any] ?? []).compactMap { value -> ToolCommand? in
            guard let object = value as? [String: Any], let command = object["command"] as? String else { return nil }
            return ToolCommand(label: object["label"] as? String ?? "", command: command)
        }
        return ToolItem(
            id: nonEmpty(object["id"]), title: title, source: nonEmpty(object["source"]), body: body,
            reply: nonEmpty(object["reply"]), commands: commands)
    }

    private static func denials(in object: [String: Any]) -> [String] {
        (object["permission_denials"] as? [Any] ?? []).compactMap { value -> String? in
            guard let denial = value as? [String: Any], let tool = denial["tool_name"] as? String else { return nil }
            // What was attempted, where the call has one obvious subject: a command line or a file.
            let input = denial["tool_input"] as? [String: Any]
            let subject = input?["command"] as? String ?? input?["file_path"] as? String
            return subject.map { "\(tool): \($0)" } ?? tool
        }
    }

    private static func describe(subtype: String?) -> String {
        switch subtype {
        case "error_max_turns": "Stopped after reaching the turn limit."
        case "error_max_budget_usd": "Stopped after reaching the spending limit."
        case let other?: "Claude Code reported an error (\(other))."
        case nil: "Claude Code reported an error."
        }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
