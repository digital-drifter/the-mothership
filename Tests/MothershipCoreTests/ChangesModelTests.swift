import Foundation
import Observation
import Testing
import MothershipCore

/// Stands in for git: records the folders it was asked about and can hold an answer back.
private actor Loader {
    private(set) var calls: [String] = []
    private var outcomes: [String: ChangesOutcome] = [:]
    private var held: Set<String> = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

    func load(_ path: String) async -> ChangesOutcome {
        calls.append(path)
        if held.contains(path) {
            await withCheckedContinuation { waiting[path] = $0 }
        }
        return outcomes[path] ?? .loaded(ChangeSet(files: [], omittedUntracked: 0))
    }

    func answer(_ path: String, with outcome: ChangesOutcome) -> Void {
        outcomes[path] = outcome
    }

    func hold(_ path: String) -> Void {
        held.insert(path)
    }

    func release(_ path: String) -> Void {
        held.remove(path)
        waiting.removeValue(forKey: path)?.resume()
    }

    /// Returns once `count` loads have started.
    func waitForCalls(_ count: Int) async -> Void {
        while calls.count < count { await Task.yield() }
    }
}

@MainActor
private final class Projects {
    var all: [String: (name: String, path: String)] = ["a": ("Alpha", "/a"), "b": ("Beta", "/b")]
}

private func file(_ path: String, added: Int = 1, removed: Int = 0) -> FileDiff {
    FileDiff(path: path, change: .modified, content: .hunks([]), added: added, removed: removed)
}

private func set(_ files: FileDiff..., omitted: Int = 0) -> ChangeSet {
    ChangeSet(files: files, omittedUntracked: omitted)
}

@MainActor
struct ChangesModelTests {
    private let loader = Loader()
    private let projects = Projects()

    private func makeModel(git: Bool = true, folderExists: Bool = true) -> ChangesModel {
        let loader = loader
        let projects = projects
        var load: (@Sendable (String) async -> ChangesOutcome)?
        if git { load = { path in await loader.load(path) } }
        return ChangesModel(
            load: load,
            project: { slug in projects.all[slug] },
            directoryExists: { _ in folderExists })
    }

    @Test func testOpenShowsLoadingThenTheChanges() async -> Void {
        await loader.answer("/a", with: .loaded(set(file("x.txt"))))
        let model = makeModel()

        model.open(slug: "a")
        #expect(model.projectSlug == "a")
        #expect(model.projectName == "Alpha")
        #expect(model.content == .loading)

        await model.refresh()
        #expect(model.content == .loaded(set(file("x.txt"))))
        #expect(await loader.calls == ["/a"])
    }

    @Test func testToggleTheSameProjectCloses() -> Void {
        let model = makeModel()
        model.toggle(slug: "a")
        #expect(model.projectSlug == "a")
        model.toggle(slug: "a")
        #expect(model.projectSlug == nil)
    }

    @Test func testToggleAnotherProjectSwitchesAndClearsCollapsed() async -> Void {
        let model = makeModel()
        model.toggle(slug: "a")
        await model.refresh()
        model.toggleCollapsed("x.txt")

        model.toggle(slug: "b")

        #expect(model.projectSlug == "b")
        #expect(model.projectName == "Beta")
        #expect(model.content == .loading)
        #expect(model.collapsed.isEmpty)
    }

    @Test func testRefreshWithoutGitShowsGitMissing() async -> Void {
        let model = makeModel(git: false)
        model.open(slug: "a")
        await model.refresh()
        #expect(model.content == .gitMissing)
    }

    @Test func testAMissingFolderShowsFolderMissing() async -> Void {
        let model = makeModel(folderExists: false)
        model.open(slug: "a")
        await model.refresh()
        #expect(model.content == .folderMissing)
        #expect(await loader.calls.isEmpty)
    }

    @Test func testARemovedProjectClosesThePanel() async -> Void {
        let model = makeModel()
        model.open(slug: "a")
        await model.refresh()

        projects.all["a"] = nil
        await model.refresh()

        #expect(model.projectSlug == nil)
    }

    @Test func testARenameShowsOnTheNextRefresh() async -> Void {
        let model = makeModel()
        model.open(slug: "a")
        projects.all["a"] = ("Renamed", "/a")
        await model.refresh()
        #expect(model.projectName == "Renamed")
    }

    @Test func testAFolderChangeReloadsAndClearsCollapsed() async -> Void {
        await loader.answer("/a", with: .loaded(set(file("old.txt"))))
        await loader.answer("/moved", with: .loaded(set(file("new.txt"))))
        let model = makeModel()
        model.open(slug: "a")
        await model.refresh()
        model.toggleCollapsed("old.txt")

        projects.all["a"] = ("Alpha", "/moved")
        await model.refresh()

        #expect(await loader.calls == ["/a", "/moved"])
        #expect(model.content == .loaded(set(file("new.txt"))))
        #expect(model.collapsed.isEmpty)
    }

    @Test func testAResultForAPreviousProjectIsDiscarded() async -> Void {
        await loader.answer("/a", with: .loaded(set(file("from-a.txt"))))
        await loader.hold("/a")
        let model = makeModel()
        model.open(slug: "a")
        let slow = Task { await model.refresh() }
        await loader.waitForCalls(1)

        model.open(slug: "b")
        await loader.release("/a")
        await slow.value

        #expect(model.projectSlug == "b")
        #expect(model.content == .loading)

        // The held load for A must not block B's own refresh.
        await loader.answer("/b", with: .loaded(set(file("from-b.txt"))))
        await model.refresh()
        #expect(model.content == .loaded(set(file("from-b.txt"))))
    }

    @Test func testAResultAfterCloseIsDiscarded() async -> Void {
        await loader.answer("/a", with: .loaded(set(file("from-a.txt"))))
        await loader.hold("/a")
        let model = makeModel()
        model.open(slug: "a")
        let slow = Task { await model.refresh() }
        await loader.waitForCalls(1)

        model.close()
        await loader.release("/a")
        await slow.value

        #expect(model.projectSlug == nil)
        #expect(model.content == .loading)
    }

    @Test func testARefreshWhileOneIsRunningIsSkipped() async -> Void {
        await loader.hold("/a")
        let model = makeModel()
        model.open(slug: "a")
        let slow = Task { await model.refresh() }
        await loader.waitForCalls(1)

        await model.refresh()
        await loader.release("/a")
        await slow.value

        #expect(await loader.calls == ["/a"])
    }

    @Test func testCollapsedSurvivesARefresh() async -> Void {
        let model = makeModel()
        model.open(slug: "a")
        await model.refresh()
        model.toggleCollapsed("x.txt")
        #expect(model.isCollapsed("x.txt"))

        await model.refresh()
        #expect(model.isCollapsed("x.txt"))

        model.toggleCollapsed("x.txt")
        #expect(!model.isCollapsed("x.txt"))
    }

    @Test func testEqualContentIsNotReassigned() async -> Void {
        await loader.answer("/a", with: .loaded(set(file("x.txt"))))
        let model = makeModel()
        model.open(slug: "a")
        await model.refresh()

        let changed = Changed()
        withObservationTracking {
            _ = model.content
            _ = model.projectName
        } onChange: {
            changed.value = true
        }
        await model.refresh()

        #expect(!changed.value)
    }

    @Test func testEachOutcomeMapsToItsContent() async -> Void {
        let cases: [(ChangesOutcome, ChangesContent)] = [
            (.notARepository, .notARepository), (.tooMany, .tooMany), (.failed("x"), .failed("x")),
        ]
        for (outcome, expected) in cases {
            await loader.answer("/a", with: outcome)
            let model = makeModel()
            model.open(slug: "a")
            await model.refresh()
            #expect(model.content == expected)
        }
    }

    @Test func testSummaryCountsFilesAndLines() -> Void {
        let content = ChangesContent.loaded(set(file("a", added: 40, removed: 2), file("b", added: 2, removed: 5)))
        #expect(content.summary?.files == 2)
        #expect(content.summary?.added == 42)
        #expect(content.summary?.removed == 7)
        #expect(ChangesContent.loading.summary == nil)
    }

    @Test func testDefaultWidthIsFortyFivePercent() -> Void {
        #expect(ChangesPanelLayout.width(stored: nil, available: 1000) == 450)
    }

    @Test func testWidthIsNeverBelowTheMinimum() -> Void {
        #expect(ChangesPanelLayout.width(stored: nil, available: 600) == 320)
        #expect(ChangesPanelLayout.width(stored: 100, available: 1000) == 320)
    }

    @Test func testWidthLeavesAMargin() -> Void {
        #expect(ChangesPanelLayout.width(stored: 900, available: 1000) == 900)
        #expect(ChangesPanelLayout.width(stored: 5000, available: 1000) == 920)
    }

    @Test func testANarrowAreaStillGetsTheMinimum() -> Void {
        #expect(ChangesPanelLayout.width(stored: nil, available: 300) == 320)
    }
}

private final class Changed: @unchecked Sendable {
    var value = false
}
