import Foundation

public enum GitLocator {
    /// Homebrew's git, then anything on `PATH`, then the system one. `/usr/bin/git` is a stub that asks to
    /// install the developer tools when they are missing, so it only counts once they are installed.
    public static func find(
        environmentPath: String?,
        fileExists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        developerToolsInstalled: () -> Bool = GitLocator.developerToolsInstalled
    ) -> String? {
        let system = "/usr/bin/git"
        let onPath = (environmentPath ?? "").split(separator: ":").map { "\($0)/git" }
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git"] + onPath
        if let found = candidates.first(where: { $0 != system && fileExists($0) }) { return found }
        return fileExists(system) && developerToolsInstalled() ? system : nil
    }

    /// True when Xcode or the command line tools are installed (`xcode-select -p` succeeds).
    public static func developerToolsInstalled() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["-p"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
