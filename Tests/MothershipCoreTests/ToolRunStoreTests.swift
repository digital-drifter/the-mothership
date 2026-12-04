import Foundation
import Testing
@testable import MothershipCore

struct ToolRunStoreTests {
    private func makeStore(keeping: Int = 50) -> ToolRunStore {
        ToolRunStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent("ms-runs-\(UUID().uuidString)"),
            keeping: keeping)
    }

    private func run(_ id: String, at seconds: TimeInterval, items: [ToolItem] = []) -> ToolRun {
        ToolRun(
            id: id, startedAt: Date(timeIntervalSince1970: seconds), finishedAt: Date(timeIntervalSince1970: seconds + 5),
            trigger: .manual, input: nil, failure: nil, summary: "s", items: items, costUSD: 0.01, denials: [], sessionID: nil)
    }

    @Test func testRunIDsSortByTimeAndAreSafeInNames() -> Void {
        let early = ToolRunStore.newRunID(at: Date(timeIntervalSince1970: 1_800_000_000))
        let late = ToolRunStore.newRunID(at: Date(timeIntervalSince1970: 1_800_000_060))
        #expect(early < late)
        #expect(early.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" })
        #expect(ToolRunStore.newRunID(at: Date(timeIntervalSince1970: 1_800_000_000)) != early)
    }

    @Test func testSavedRunsComeBackNewestFirst() throws -> Void {
        let store = makeStore()
        try store.save(run("a", at: 100), tool: "t", scope: .app)
        try store.save(run("b", at: 200), tool: "t", scope: .app)
        try store.save(run("z", at: 300), tool: "other", scope: .app)
        try store.save(run("p", at: 400), tool: "t", scope: .project("web"))

        #expect(store.runs(tool: "t", scope: .app).map(\.id) == ["b", "a"])
        #expect(store.runs(tool: "t", scope: .project("web")).map(\.id) == ["p"])
        #expect(store.runs(tool: "none", scope: .app).isEmpty)
    }

    @Test func testOnlyTheNewestRunsAreKept() throws -> Void {
        let store = makeStore(keeping: 2)
        for (index, id) in ["a", "b", "c", "d"].enumerated() {
            try store.save(run(id, at: Double(index) * 100), tool: "t", scope: .app)
        }
        #expect(store.runs(tool: "t", scope: .app).map(\.id) == ["d", "c"])
        #expect(!FileManager.default.fileExists(atPath: store.runDirectory(tool: "t", scope: .app, run: "a").path))
    }

    @Test func testDismissedItemsAreRemembered() throws -> Void {
        let store = makeStore()
        #expect(store.dismissed(tool: "t", scope: .app).isEmpty)
        try store.setDismissed(["x", "y"], tool: "t", scope: .app)
        #expect(store.dismissed(tool: "t", scope: .app) == ["x", "y"])
        #expect(store.dismissed(tool: "t", scope: .project("web")).isEmpty)
    }

    @Test func testDeletingAToolRemovesItsRuns() throws -> Void {
        let store = makeStore()
        try store.save(run("a", at: 100), tool: "t", scope: .app)
        store.delete(tool: "t", scope: .app)
        #expect(store.runs(tool: "t", scope: .app).isEmpty)
    }

    @Test func testDeletingAnAppToolRemovesItsWorkFolder() throws -> Void {
        let store = makeStore()
        let work = store.workspace(tool: "t")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        store.delete(tool: "t", scope: .app)
        #expect(!FileManager.default.fileExists(atPath: work.path))
    }

    @Test func testDeletingAProjectRemovesAllItsToolRuns() throws -> Void {
        let store = makeStore()
        try store.save(run("a", at: 100), tool: "t", scope: .project("web"))
        try store.save(run("b", at: 100), tool: "t", scope: .app)
        store.delete(scope: .project("web"))
        #expect(store.runs(tool: "t", scope: .project("web")).isEmpty)
        #expect(store.runs(tool: "t", scope: .app).map(\.id) == ["b"])
    }

    @Test func testFoldersOfClosedSessionsAreRemoved() throws -> Void {
        let store = makeStore()
        try store.save(run("recorded", at: 100), tool: "t", scope: .app)
        for id in ["open", "closed"] {
            let folder = store.runDirectory(tool: "t", scope: .app, run: id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("prompt.txt"))
        }
        store.removeUnrecordedRuns(tool: "t", scope: .app, keeping: ["open"])
        let exists = { (id: String) -> Bool in
            FileManager.default.fileExists(atPath: store.runDirectory(tool: "t", scope: .app, run: id).path)
        }
        #expect(exists("open"))
        #expect(exists("recorded"))
        #expect(!exists("closed"))
    }

    @Test func testAnUnreadableRunIsSkipped() throws -> Void {
        let store = makeStore()
        try store.save(run("a", at: 100), tool: "t", scope: .app)
        let broken = store.runDirectory(tool: "t", scope: .app, run: "b")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("nope".utf8).write(to: broken.appendingPathComponent("run.json"))
        #expect(store.runs(tool: "t", scope: .app).map(\.id) == ["a"])
    }

    @Test func testItemKeysFallBackToThePositionInTheRun() -> Void {
        let items = [
            ToolItem(id: "m1", title: "a", source: nil, body: "b", reply: nil, commands: []),
            ToolItem(id: nil, title: "c", source: nil, body: "d", reply: nil, commands: []),
        ]
        let saved = run("r1", at: 1, items: items)
        #expect(saved.itemKeys == ["m1", "r1#1"])
    }
}
