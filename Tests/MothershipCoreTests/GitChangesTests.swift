import Foundation
import Testing
@testable import MothershipCore

private let gitPath = GitLocator.find(environmentPath: ProcessInfo.processInfo.environment["PATH"])

/// A throwaway git repository in the temporary folder.
private final class TestRepo {
    let url: URL
    private var ownsFolder = true

    init(initialize: Bool = true) throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("ms-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if initialize { git("init", "-q") }
    }

    /// An existing repository inside another test repository, which owns the folder.
    init(at url: URL) throws {
        self.url = url
        ownsFolder = false
    }

    deinit {
        if ownsFolder { try? FileManager.default.removeItem(at: url) }
    }

    var path: String { url.path }

    func write(_ path: String, _ contents: String) throws -> Void {
        try write(path, Data(contents.utf8))
    }

    func write(_ path: String, _ data: Data) throws -> Void {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    @discardableResult
    func git(_ args: String...) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath ?? "/usr/bin/git")
        process.arguments = [
            "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
        ] + args
        process.currentDirectoryURL = url
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try? process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    func commitAll() -> Void {
        git("add", "-A")
        git("commit", "-q", "-m", "commit")
    }
}

/// Answers `git config` with a failure and everything else as an empty success.
private struct ConfigFailsGit: GitRunning {
    func run(_ args: [String], in directory: String) async -> GitResult {
        if args.first == "config" { return GitResult(exitCode: 128, stdout: Data(), stderr: "fatal: bad config") }
        let isInsideCheck = args.contains("--is-inside-work-tree")
        return GitResult(exitCode: 0, stdout: Data((isInsideCheck ? "true\n" : "").utf8), stderr: "")
    }
}

struct GitSafetyTests {
    @Test func testAFilterCheckThatFailsStopsTheLoad() async -> Void {
        let outcome = await GitChanges(git: ConfigFailsGit()).load(path: "/tmp")
        #expect(outcome == .failed("fatal: bad config"))
    }

    @Test func testGitNeverFetchesOrPrompts() -> Void {
        let environment = GitRunner.environment(from: ["GIT_DIR": "/elsewhere", "HOME": "/home"])
        #expect(environment["GIT_NO_LAZY_FETCH"] == "1")
        #expect(environment["GIT_OPTIONAL_LOCKS"] == "0")
        #expect(environment["GIT_TERMINAL_PROMPT"] == "0")
        #expect(environment["GIT_DIR"] == nil)
        #expect(environment["HOME"] == "/home")
    }
}

/// One at a time: each test waits on git processes, and waiting on many at once uses up the few threads
/// Swift's concurrency has on a small machine, which stalls timers in unrelated tests.
@Suite(.enabled(if: gitPath != nil), .serialized)
struct GitChangesTests {
    private func changes(maxUntrackedFiles: Int = 200, maxUntrackedBytes: Int = 1_000_000) -> GitChanges {
        GitChanges(
            git: GitRunner(gitPath: gitPath ?? ""), maxUntrackedFiles: maxUntrackedFiles,
            maxUntrackedBytes: maxUntrackedBytes)
    }

    private func files(_ outcome: ChangesOutcome) -> [FileDiff] {
        if case .loaded(let set) = outcome { return set.files }
        Issue.record("expected loaded changes, got \(outcome)")
        return []
    }

    @Test func testACleanRepositoryHasNoChanges() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        #expect(await changes().load(path: repo.path) == .loaded(ChangeSet(files: [], omittedUntracked: 0)))
    }

    @Test func testShowsStagedUnstagedAndUntrackedChanges() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        repo.commitAll()
        try repo.write("a.txt", "A\n")
        try repo.write("b.txt", "B\n")
        repo.git("add", "b.txt")
        try repo.write("c.txt", "c\n")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["a.txt", "b.txt", "c.txt"])
        #expect(found.map(\.change) == [.modified, .modified, .added])
        #expect(found.map(\.added) == [1, 1, 1])
    }

    @Test func testShowsADeletedFile() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        try FileManager.default.removeItem(at: repo.url.appendingPathComponent("a.txt"))

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["a.txt"])
        #expect(found.map(\.change) == [.deleted])
    }

    @Test func testIgnoredFilesAreLeftOut() async throws -> Void {
        let repo = try TestRepo()
        try repo.write(".gitignore", "*.log\n")
        repo.commitAll()
        try repo.write("x.log", "noise\n")
        #expect(files(await changes().load(path: repo.path)).isEmpty)
    }

    @Test func testListsAnUntrackedFileWithSpacesAndAccents() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        try repo.write("my café.txt", "hi\n")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["my café.txt"])
        #expect(found.map(\.added) == [1])
    }

    @Test func testTrackedPathsWithAccentsAreNotQuoted() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("café.txt", "a\n")
        repo.commitAll()
        try repo.write("café.txt", "b\n")
        #expect(files(await changes().load(path: repo.path)).map(\.path) == ["café.txt"])
    }

    @Test func testASubfolderProjectShowsOnlyItsOwnChanges() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("sub/in.txt", "a\n")
        try repo.write("out.txt", "a\n")
        repo.commitAll()
        try repo.write("sub/in.txt", "b\n")
        try repo.write("out.txt", "b\n")
        try repo.write("sub/new.txt", "n\n")
        try repo.write("elsewhere.txt", "n\n")

        let found = files(await changes().load(path: repo.path + "/sub"))
        #expect(found.map(\.path) == ["in.txt", "new.txt"])
    }

    @Test func testARepositoryWithoutCommitsShowsEverythingAsAdded() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("staged.txt", "s\n")
        repo.git("add", "staged.txt")
        try repo.write("loose.txt", "l\n")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["staged.txt", "loose.txt"])
        #expect(found.map(\.change) == [.added, .added])
    }

    @Test func testAFolderOutsideAnyRepositoryIsNotARepository() async throws -> Void {
        let folder = try TestRepo(initialize: false)
        #expect(await changes().load(path: folder.path) == .notARepository)
    }

    @Test func testALargeUntrackedFileIsNotRead() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("big.txt", String(repeating: "x\n", count: 25))

        let found = files(await changes(maxUntrackedBytes: 10).load(path: repo.path))
        #expect(found.map(\.content) == [.tooLarge])
        #expect(found.map(\.added) == [0])
    }

    @Test func testAnUntrackedBinaryFileIsBinary() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("blob.bin", Data([0x89, 0x50, 0x00, 0x01, 0x0A]))
        #expect(files(await changes().load(path: repo.path)).map(\.content) == [.binary])
    }

    @Test func testUntrackedFilesBeyondTheLimitAreCounted() async throws -> Void {
        let repo = try TestRepo()
        for name in ["a", "b", "c", "d", "e"] { try repo.write("\(name).txt", "x\n") }

        let outcome = await changes(maxUntrackedFiles: 2).load(path: repo.path)
        guard case .loaded(let set) = outcome else {
            Issue.record("expected loaded changes, got \(outcome)")
            return
        }
        #expect(set.files.map(\.path) == ["a.txt", "b.txt"])
        #expect(set.omittedUntracked == 3)
    }

    @Test func testAnUntrackedSymlinkIsListedWithoutContent() async throws -> Void {
        let repo = try TestRepo()
        try FileManager.default.createSymbolicLink(
            atPath: repo.path + "/link", withDestinationPath: "/etc/hosts")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["link"])
        #expect(found.map(\.change) == [.added])
        #expect(found.map(\.content) == [.hunks([])])
    }

    @Test func testTheRepositoryIsNotModified() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        try repo.write("b.txt", "b\n")
        repo.commitAll()
        // Same contents, newer timestamp: a git that may refresh the index would rewrite it now.
        let later = Date().addingTimeInterval(120)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: repo.path + "/a.txt")
        try repo.write("b.txt", "B\n")
        try repo.write("new.txt", "n\n")
        let index = repo.url.appendingPathComponent(".git/index")
        let before = try Data(contentsOf: index)

        _ = await changes().load(path: repo.path)

        #expect(try Data(contentsOf: index) == before)
        #expect(repo.git("status", "--porcelain").contains("?? new.txt"))
    }

    @Test func testOutputOverTheCapIsTooMany() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        try repo.write("a.txt", String(repeating: "a much longer line than before\n", count: 100))

        let capped = GitChanges(git: GitRunner(gitPath: gitPath ?? "", maxOutputBytes: 200))
        #expect(await capped.load(path: repo.path) == .tooMany)
    }

    @Test func testAGitThatCannotStartIsAFailure() async throws -> Void {
        let repo = try TestRepo()
        let outcome = await GitChanges(git: GitRunner(gitPath: "/nonexistent/git")).load(path: repo.path)
        guard case .failed(let message) = outcome else {
            Issue.record("expected a failure, got \(outcome)")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func testAGitThatHangsIsStopped() async throws -> Void {
        let repo = try TestRepo()
        // A stand-in for a git that never answers. `exec`, so stopping it leaves nothing holding its output open.
        let script = repo.path + "/slow-git"
        try repo.write("slow-git", "#!/bin/sh\nexec sleep 30\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        let started = Date()
        let result = await GitRunner(gitPath: script, timeout: .milliseconds(200)).run(["status"], in: repo.path)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(result.timedOut)
    }

    @Test func testAProgramNamedInTheRepositoryConfigIsNotRun() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        // `core.fsmonitor` names a program git runs whenever it reads the working tree.
        let marker = repo.path + "/.git/ran"
        let hook = repo.path + "/.git/monitor.sh"
        try repo.write(".git/monitor.sh", "#!/bin/sh\ntouch '\(marker)'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
        repo.git("config", "core.fsmonitor", hook)
        try repo.write("a.txt", "b\n")

        let found = files(await changes().load(path: repo.path))

        #expect(found.map(\.path) == ["a.txt"])
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func testAFilterNamedInTheRepositoryConfigIsNotRun() async throws -> Void {
        let repo = try TestRepo()
        let marker = repo.path + "/.git/ran"
        let filter = repo.path + "/.git/filter.sh"
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        // A clean filter is a program git runs on a changed file before comparing it.
        try repo.write(".git/filter.sh", "#!/bin/sh\ntouch '\(marker)'\ncat\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: filter)
        try repo.write(".gitattributes", "*.txt filter=evil\n")
        repo.git("config", "filter.evil.clean", filter)
        repo.git("config", "filter.evil.process", filter)
        repo.git("config", "filter.evil.required", "true")
        try repo.write("a.txt", "b\n")

        let found = files(await changes().load(path: repo.path))

        #expect(found.map(\.path) == [".gitattributes", "a.txt"] || found.map(\.path) == ["a.txt", ".gitattributes"])
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func testGitIsNotRunInsideASubmodule() async throws -> Void {
        let inner = try TestRepo()
        try inner.write("lib.txt", "a\n")
        inner.commitAll()
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        repo.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", inner.path, "sub")
        repo.commitAll()
        // Seeing this edit would take a git run inside the submodule, under the submodule's own config.
        try repo.write("sub/lib.txt", "changed\n")
        try repo.write("a.txt", "b\n")

        #expect(files(await changes().load(path: repo.path)).map(\.path) == ["a.txt"])
    }

    @Test func testASubmoduleThatMovedIsOneEntryWhateverTheConfigAsksFor() async throws -> Void {
        let inner = try TestRepo()
        try inner.write("lib.txt", "a\n")
        inner.commitAll()
        let repo = try TestRepo()
        repo.git("-c", "protocol.file.allow=always", "submodule", "add", "-q", inner.path, "sub")
        repo.commitAll()
        // The submodule now points at a new commit, and the config asks git to diff inside it.
        let sub = try TestRepo(at: repo.url.appendingPathComponent("sub"))
        try sub.write("lib.txt", "b\n")
        sub.commitAll()
        repo.git("config", "diff.submodule", "diff")
        repo.git("config", "submodule.recurse", "true")

        #expect(files(await changes().load(path: repo.path)).map(\.path) == ["sub"])
    }

    @Test func testAFileNamedLikeARevisionDoesNotConfuseGit() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("HEAD", "a\n")
        repo.commitAll()
        try repo.write("HEAD", "b\n")
        #expect(files(await changes().load(path: repo.path)).map(\.path) == ["HEAD"])
    }

    @Test func testAPathListedTwiceHasTwoDifferentIDs() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        // Out of the index but still on disk: deleted for the diff, and a new untracked file.
        repo.git("rm", "-q", "--cached", "a.txt")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["a.txt", "a.txt"])
        #expect(Set(found.map(\.id)).count == 2)
    }

    @Test func testUserDiffConfigDoesNotChangeTheOutput() async throws -> Void {
        let repo = try TestRepo()
        try repo.write("a.txt", "a\n")
        repo.commitAll()
        repo.git("config", "diff.noprefix", "true")
        repo.git("config", "diff.mnemonicPrefix", "true")
        repo.git("config", "color.ui", "always")
        repo.git("config", "diff.external", "/usr/bin/false")
        try repo.write("a.txt", "b\n")

        let found = files(await changes().load(path: repo.path))
        #expect(found.map(\.path) == ["a.txt"])
        #expect(found.map(\.added) == [1])
    }
}
