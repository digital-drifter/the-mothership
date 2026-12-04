import Foundation

/// A saved recipe: written instructions that Claude Code carries out, and how the tool may start.
public struct ToolConfig: Codable, Equatable, Sendable, Identifiable {
    public enum Mode: String, Codable, Sendable, CaseIterable {
        /// Runs out of sight and leaves a result to read.
        case background
        /// Opens as a live Claude Code session the user can steer.
        case session
    }

    public static let defaultModel = "sonnet"
    public static let defaultMaxTurns = 30

    /// Stored and never changed, so run folders and session names stay valid across renames.
    public var slug: String
    public var name: String
    /// What to do. May use `{{input}}`, `{{last_run}}` and `{{now}}`.
    public var instructions: String
    public var mode: Mode
    /// When set, running the tool by hand first asks for one line under this label.
    public var inputLabel: String?
    /// Runs unattended every this many minutes while the app is open. Background tools only.
    public var intervalMinutes: Int?
    /// Runs unattended at these times while the app is open. Background tools only.
    public var times: [ScheduledTime]
    /// Stops the unattended runs; running by hand still works.
    public var isPaused: Bool
    /// Slugs of the connections opened for each run.
    public var connections: [String]
    /// Claude Code permission rules the tool may use without asking, such as `Bash(mysql *)`.
    public var allow: [String]
    /// Rules the tool may never use, whatever else allows them.
    public var deny: [String]
    /// A Claude Code model name or alias; empty uses Claude Code's own default.
    public var model: String
    public var maxTurns: Int
    public var maxBudgetUSD: Double?

    public var id: String { slug }

    public init(slug: String, name: String, instructions: String) {
        self.slug = slug
        self.name = name
        self.instructions = instructions
        mode = .background
        times = []
        isPaused = false
        connections = []
        allow = []
        deny = []
        model = Self.defaultModel
        maxTurns = Self.defaultMaxTurns
    }

    private enum CodingKeys: String, CodingKey {
        case slug, name, instructions, mode, inputLabel, intervalMinutes, times, isPaused, connections, allow, deny
        case model, maxTurns, maxBudgetUSD
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        name = try container.decode(String.self, forKey: .name)
        instructions = try container.decode(String.self, forKey: .instructions)
        mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .background
        inputLabel = try container.decodeIfPresent(String.self, forKey: .inputLabel)
        intervalMinutes = try container.decodeIfPresent(Int.self, forKey: .intervalMinutes)
        times = try container.decodeIfPresent([ScheduledTime].self, forKey: .times) ?? []
        isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        connections = try container.decodeIfPresent([String].self, forKey: .connections) ?? []
        allow = try container.decodeIfPresent([String].self, forKey: .allow) ?? []
        deny = try container.decodeIfPresent([String].self, forKey: .deny) ?? []
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? Self.defaultModel
        maxTurns = try container.decodeIfPresent(Int.self, forKey: .maxTurns) ?? Self.defaultMaxTurns
        maxBudgetUSD = try container.decodeIfPresent(Double.self, forKey: .maxBudgetUSD)
    }
}

/// A time of day on some days of the week.
public struct ScheduledTime: Codable, Equatable, Sendable {
    /// Calendar weekdays: 1 is Sunday, 7 is Saturday.
    public var weekdays: Set<Int>
    public var hour: Int
    public var minute: Int

    public init(weekdays: Set<Int>, hour: Int, minute: Int) {
        self.weekdays = weekdays
        self.hour = hour
        self.minute = minute
    }
}

/// An SSH tunnel a tool can have opened for the length of a run, for example to a read-only database.
/// The app stores no passwords or keys: SSH uses the user's own configuration.
public struct ConnectionConfig: Codable, Equatable, Sendable, Identifiable {
    public var slug: String
    public var name: String
    /// A host from the user's SSH config, or `user@host`.
    public var sshHost: String
    public var localPort: Int
    public var remoteHost: String
    public var remotePort: Int
    /// Told to the agent: what this is and how to use it. `{{port}}` is the local port.
    public var usage: String

    public var id: String { slug }

    public init(
        slug: String, name: String, sshHost: String, localPort: Int, remoteHost: String, remotePort: Int, usage: String
    ) {
        self.slug = slug
        self.name = name
        self.sshHost = sshHost
        self.localPort = localPort
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.usage = usage
    }
}

/// Where a tool lives: in the app as a whole, or in one project (and then it runs in that project's folder).
public enum ToolScope: Hashable, Sendable {
    case app
    case project(String)

    /// Stands in for a project slug in session names and metadata. Slugs never contain an underscore.
    public static let appProjectID = "_app"

    public init(projectID: String) {
        self = projectID == Self.appProjectID ? .app : .project(projectID)
    }

    public var projectID: String {
        switch self {
        case .app: Self.appProjectID
        case .project(let slug): slug
        }
    }
}

extension MothershipConfig {
    public func tools(in scope: ToolScope) -> [ToolConfig] {
        switch scope {
        case .app: tools
        case .project(let slug): projects.first { $0.slug == slug }?.tools ?? []
        }
    }

    public func tool(_ slug: String, in scope: ToolScope) -> ToolConfig? {
        tools(in: scope).first { $0.slug == slug }
    }
}
