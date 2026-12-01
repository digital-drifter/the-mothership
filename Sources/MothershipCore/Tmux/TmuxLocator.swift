import Foundation

public enum TmuxLocator {
    /// `bundled` is the tmux shipped inside the app, checked first; then Homebrew's, then `PATH`.
    public static func find(
        bundled: String? = nil,
        environmentPath: String?,
        fileExists: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        var candidates = (bundled.map { [$0] } ?? []) + ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
        for entry in (environmentPath ?? "").split(separator: ":") where !entry.isEmpty {
            candidates.append("\(entry)/tmux")
        }
        return candidates.first(where: fileExists)
    }
}
