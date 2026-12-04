import Foundation

/// One changed file in a project's uncommitted work.
public struct FileDiff: Identifiable, Equatable, Sendable {
    public enum Change: Equatable, Sendable {
        case added
        case deleted
        case modified
        case renamed(from: String)
    }

    public enum Content: Equatable, Sendable {
        /// Empty for a change without text, such as a pure rename or a mode change.
        case hunks([Hunk])
        case binary
        /// Too many lines (or bytes) to be worth drawing.
        case tooLarge
    }

    /// The new path; the old one for a deletion. Relative to the project folder.
    public var path: String
    public var change: Change
    public var content: Content
    public var added: Int
    public var removed: Int

    /// The path and the kind of change: one path can be listed twice, for example deleted from the index
    /// and still on disk as a new file.
    public var id: String {
        switch change {
        case .added: "added:\(path)"
        case .deleted: "deleted:\(path)"
        case .modified: "modified:\(path)"
        case .renamed: "renamed:\(path)"
        }
    }

    public init(path: String, change: Change, content: Content, added: Int, removed: Int) {
        self.path = path
        self.change = change
        self.content = content
        self.added = added
        self.removed = removed
    }

    /// The file's diff as plain text, for copying.
    public var text: String {
        guard case .hunks(let hunks) = content else { return "" }
        return hunks.flatMap { hunk in [hunk.header] + hunk.lines.map { $0.kind.marker + $0.text } }
            .joined(separator: "\n")
    }
}

public struct Hunk: Equatable, Sendable {
    /// The `@@ -1,3 +1,4 @@ context` line, as git printed it.
    public var header: String
    public var lines: [DiffLine]

    public init(header: String, lines: [DiffLine]) {
        self.header = header
        self.lines = lines
    }
}

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case context
        case added
        case removed
        /// Git's "\ No newline at end of file" note about the line above it.
        case noNewline

        /// What a unified diff puts in front of such a line.
        public var marker: String {
            switch self {
            case .context: " "
            case .added: "+"
            case .removed: "-"
            case .noNewline: "\\ "
            }
        }
    }

    public var kind: Kind
    public var oldNumber: Int?
    public var newNumber: Int?
    public var text: String

    public init(kind: Kind, oldNumber: Int?, newNumber: Int?, text: String) {
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
    }
}
