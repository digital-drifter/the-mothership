import Foundation

public struct GitResult: Equatable, Sendable {
    /// -1 when git could not be started; `stderr` then holds the reason.
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: String
    /// The output passed the size cap and git was stopped.
    public var truncated: Bool
    /// Git did not finish in time and was stopped.
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: String, truncated: Bool = false, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.truncated = truncated
        self.timedOut = timedOut
    }

    public var output: String { String(decoding: stdout, as: UTF8.self) }
}

public protocol GitRunning: Sendable {
    func run(_ args: [String], in directory: String) async -> GitResult
}

/// Runs git read-only: it never takes the optional locks that would let it rewrite the index, it is stopped
/// when it takes too long, and its output is read only up to a cap.
public struct GitRunner: GitRunning {
    public let gitPath: String
    public let timeout: Duration
    public let maxOutputBytes: Int

    public init(gitPath: String, timeout: Duration = .seconds(10), maxOutputBytes: Int = 8_000_000) {
        self.gitPath = gitPath
        self.timeout = timeout
        self.maxOutputBytes = maxOutputBytes
    }

    public func run(_ args: [String], in directory: String) async -> GitResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: runBlocking(args, in: directory))
            }
        }
    }

    private func runBlocking(_ args: [String], in directory: String) -> GitResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gitPath)
        // fsmonitor off: a repository's own config could otherwise name a program for git to run.
        process.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "protocol.allow=never"] + args
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = Self.environment(from: ProcessInfo.processInfo.environment)
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return GitResult(exitCode: -1, stdout: Data(), stderr: error.localizedDescription)
        }

        let flags = Flags()
        let deadline = DispatchWorkItem {
            guard process.isRunning else { return }
            flags.setTimedOut()
            process.terminate()
        }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: deadline)

        // Drained on its own queue, so a full error pipe can never stall git.
        let errors = DataBox()
        let errorsRead = DispatchGroup()
        errorsRead.enter()
        DispatchQueue.global().async {
            errors.data = stderr.fileHandleForReading.readDataToEndOfFile()
            errorsRead.leave()
        }

        var output = Data()
        var truncated = false
        let reader = stdout.fileHandleForReading
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            guard !truncated else { continue }
            output.append(chunk)
            if output.count > maxOutputBytes {
                truncated = true
                output = Data()
                process.terminate()
            }
        }
        process.waitUntilExit()
        deadline.cancel()
        errorsRead.wait()

        return GitResult(
            exitCode: process.terminationStatus, stdout: output,
            stderr: String(decoding: errors.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
            truncated: truncated, timedOut: flags.timedOut)
    }

    /// English messages (they are matched), no prompts, no index refresh, no network, and no repository inherited from
    /// whatever launched the app.
    static func environment(from base: [String: String]) -> [String: String] {
        var environment = base
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_EXTERNAL_DIFF"] { environment[key] = nil }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        // A partial clone would otherwise fetch missing objects, through whatever its config names.
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["LC_ALL"] = "C"
        return environment
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}

private final class Flags: @unchecked Sendable {
    private let lock = NSLock()
    private var didTimeOut = false

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTimeOut
    }

    func setTimedOut() -> Void {
        lock.lock()
        didTimeOut = true
        lock.unlock()
    }
}
