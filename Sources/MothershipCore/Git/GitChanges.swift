import Foundation

/// A folder's uncommitted work.
public struct ChangeSet: Equatable, Sendable {
    public var files: [FileDiff]
    /// Untracked files past the limit, which are counted but not listed.
    public var omittedUntracked: Int

    public init(files: [FileDiff], omittedUntracked: Int) {
        self.files = files
        self.omittedUntracked = omittedUntracked
    }
}

public enum ChangesOutcome: Equatable, Sendable {
    case notARepository
    /// The diff is larger than the app is willing to read.
    case tooMany
    case failed(String)
    case loaded(ChangeSet)
}

/// Reads what differs from the last commit in a folder: staged and unstaged edits, and untracked files
/// that are not ignored. Never writes to the repository.
public struct GitChanges: Sendable {
    /// A file with a NUL byte this early is treated as binary, as git does.
    static let binaryProbeBytes = 8192

    private let git: GitRunning
    private let maxUntrackedFiles: Int
    private let maxUntrackedBytes: Int

    public init(git: GitRunning, maxUntrackedFiles: Int = 200, maxUntrackedBytes: Int = 1_000_000) {
        self.git = git
        self.maxUntrackedFiles = maxUntrackedFiles
        self.maxUntrackedBytes = maxUntrackedBytes
    }

    public func load(path: String) async -> ChangesOutcome {
        let inside = await git.run(["rev-parse", "--is-inside-work-tree"], in: path)
        if let stopped = Self.stopped(inside) { return stopped }
        guard inside.exitCode == 0 else {
            return inside.stderr.contains("not a git repository") ? .notARepository : Self.failure(inside)
        }
        // "false" inside a `.git` folder or a bare repository: there is no working tree to compare.
        guard inside.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else { return .notARepository }

        let overrides: [String]
        switch await filterOverrides(in: path) {
        case .success(let found): overrides = found
        case .failure(let outcome): return outcome.outcome
        }

        // Without a first commit there is no HEAD; comparing with the empty tree shows everything as added.
        var base = "HEAD"
        let head = await git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: path)
        if let stopped = Self.stopped(head) { return stopped }
        if head.exitCode != 0 {
            let emptyTree = await git.run(["hash-object", "-t", "tree", "/dev/null"], in: path)
            if let stopped = Self.stopped(emptyTree) { return stopped }
            guard emptyTree.exitCode == 0 else { return Self.failure(emptyTree) }
            base = emptyTree.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // The options pin the format, whatever the user's git config says. `diff` rewrites the index after
        // refreshing it, even without optional locks, unless autoRefreshIndex is off.
        let diff = await git.run(
            overrides + [
                "-c", "core.quotePath=false", "-c", "diff.autoRefreshIndex=false", "diff", base, "--no-color", "--no-ext-diff", "--no-textconv",
                // A submodule's own edits would be found by running git inside it, under its config; only
                // a change of the commit it points at is shown.
                "--ignore-submodules=dirty", "--submodule=short",
                "--find-renames", "--unified=3", "--relative", "--src-prefix=a/", "--dst-prefix=b/",
                // Ends the revisions, so a file that happens to be called HEAD is not mistaken for one.
                "--",
            ], in: path)
        if let stopped = Self.stopped(diff) { return stopped }
        guard diff.exitCode == 0 else { return Self.failure(diff) }

        let listed = await git.run(["ls-files", "--others", "--exclude-standard", "-z"], in: path)
        if let stopped = Self.stopped(listed) { return stopped }
        guard listed.exitCode == 0 else { return Self.failure(listed) }
        let untracked = listed.stdout.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }.sorted()

        let files = DiffParser.parse(diff.output)
            + untracked.prefix(maxUntrackedFiles).map { untrackedFile($0, in: path) }
        return .loaded(ChangeSet(files: files, omittedUntracked: max(untracked.count - maxUntrackedFiles, 0)))
    }

    /// `-c` options that switch off every filter the repository's own config defines. A filter is a program
    /// git runs on a changed file before comparing it, and a repository must not get to choose programs
    /// for the app to run. Filters from the user's own (global or system) config, such as Git LFS, stay on.
    private func filterOverrides(in path: String) async -> Result<[String], Stop> {
        let listed = await git.run(
            ["config", "--show-scope", "--name-only", "-z", "--get-regexp", "^filter\\."], in: path)
        if let stopped = Self.stopped(listed) { return .failure(Stop(outcome: stopped)) }
        // Exit code 1 means no such keys. Any other failure leaves the filters unknown, so nothing is diffed.
        if listed.exitCode == 1 { return .success([]) }
        guard listed.exitCode == 0 else { return .failure(Stop(outcome: Self.failure(listed))) }
        let fields = listed.stdout.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        var overrides: [String] = []
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            let scope = fields[index]
            let key = fields[index + 1]
            guard scope != "global", scope != "system" else { continue }
            // `-c key=value` splits at the first "=", so such a name cannot be switched off this way.
            guard !key.contains("="), !key.contains("\n") else {
                return .failure(Stop(outcome: .failed("This repository's git config defines a filter Mothership won't run.")))
            }
            overrides += ["-c", key.hasSuffix(".required") ? "\(key)=false" : "\(key)="]
        }
        return .success(overrides)
    }

    private struct Stop: Error {
        let outcome: ChangesOutcome
    }

    /// Reads an untracked file here instead of asking git, so many new files don't mean many processes.
    private func untrackedFile(_ relativePath: String, in folder: String) -> FileDiff {
        let empty = FileDiff(path: relativePath, change: .added, content: .hunks([]), added: 0, removed: 0)
        let fullPath = folder + "/" + relativePath
        // Not followed through symlinks: a link is listed, never read.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fullPath),
              attributes[.type] as? FileAttributeType == .typeRegular
        else { return empty }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxUntrackedBytes else {
            return FileDiff(path: relativePath, change: .added, content: .tooLarge, added: 0, removed: 0)
        }
        guard let data = FileManager.default.contents(atPath: fullPath) else { return empty }
        if data.prefix(Self.binaryProbeBytes).contains(0) {
            return FileDiff(path: relativePath, change: .added, content: .binary, added: 0, removed: 0)
        }
        return DiffParser.added(path: relativePath, contents: String(decoding: data, as: UTF8.self))
    }

    private static func stopped(_ result: GitResult) -> ChangesOutcome? {
        if result.timedOut { return .failed("git took too long to answer.") }
        if result.truncated { return .tooMany }
        return nil
    }

    private static func failure(_ result: GitResult) -> ChangesOutcome {
        .failed(result.stderr.isEmpty ? "git failed (exit code \(result.exitCode))." : result.stderr)
    }
}
