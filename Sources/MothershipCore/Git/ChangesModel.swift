import Foundation
import Observation

/// What the changes panel shows.
public enum ChangesContent: Equatable, Sendable {
    case loading
    case gitMissing
    case folderMissing
    case notARepository
    case tooMany
    case failed(String)
    case loaded(ChangeSet)

    /// How many files changed, and how many lines were added and removed in those that were counted.
    public var summary: (files: Int, added: Int, removed: Int)? {
        guard case .loaded(let set) = self else { return nil }
        return (set.files.count, set.files.reduce(0) { $0 + $1.added }, set.files.reduce(0) { $0 + $1.removed })
    }
}

/// Which project's changes panel is open, and what it shows.
@MainActor @Observable
public final class ChangesModel {
    /// The project whose changes are shown; nil while the panel is closed.
    public private(set) var projectSlug: String?
    public private(set) var projectName = ""
    public private(set) var content = ChangesContent.loading
    /// Paths of the files whose diff is folded away.
    public private(set) var collapsed: Set<String> = []

    /// Nil when git was not found.
    @ObservationIgnored private let load: (@Sendable (String) async -> ChangesOutcome)?
    /// Looks a project up by slug, so a rename or a new folder is picked up at the next refresh.
    @ObservationIgnored private let project: @MainActor (String) -> (name: String, path: String)?
    @ObservationIgnored private let directoryExists: (String) -> Bool
    /// Bumped whenever what is shown changes (another project, another folder, closed); a load that
    /// started under an older value is discarded.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadingGeneration: Int?
    @ObservationIgnored private var shownPath: String?

    public init(
        load: (@Sendable (String) async -> ChangesOutcome)?,
        project: @escaping @MainActor (String) -> (name: String, path: String)?,
        directoryExists: @escaping (String) -> Bool = { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    ) {
        self.load = load
        self.project = project
        self.directoryExists = directoryExists
    }

    /// Shows `slug`'s panel, empty until the next `refresh()`.
    public func open(slug: String) -> Void {
        guard slug != projectSlug else { return }
        reset()
        projectSlug = slug
        projectName = project(slug)?.name ?? ""
    }

    /// Opens the panel for `slug`, or closes it when it already shows that project.
    public func toggle(slug: String) -> Void {
        if slug == projectSlug { close() } else { open(slug: slug) }
    }

    public func close() -> Void {
        guard projectSlug != nil else { return }
        reset()
        projectSlug = nil
    }

    public func refresh() async -> Void {
        guard let slug = projectSlug else { return }
        guard let found = project(slug) else {
            close()
            return
        }
        if projectName != found.name { projectName = found.name }
        if let shownPath, shownPath != found.path { reset() }
        shownPath = found.path

        guard let load else { return show(.gitMissing) }
        guard directoryExists(found.path) else { return show(.folderMissing) }
        guard loadingGeneration != generation else { return }
        let started = generation
        loadingGeneration = started
        let outcome = await load(found.path)
        if loadingGeneration == started { loadingGeneration = nil }
        guard started == generation else { return }

        switch outcome {
        case .notARepository: show(.notARepository)
        case .tooMany: show(.tooMany)
        case .failed(let message): show(.failed(message))
        case .loaded(let set): show(.loaded(set))
        }
    }

    public func isCollapsed(_ path: String) -> Bool {
        collapsed.contains(path)
    }

    public func toggleCollapsed(_ path: String) -> Void {
        if collapsed.contains(path) { collapsed.remove(path) } else { collapsed.insert(path) }
    }

    private func reset() -> Void {
        generation += 1
        shownPath = nil
        show(.loading)
        if !collapsed.isEmpty { collapsed = [] }
    }

    /// Equal content is left alone, so a refresh that found nothing new redraws nothing.
    private func show(_ new: ChangesContent) -> Void {
        if content != new { content = new }
    }
}
