import Foundation
import Testing
@testable import MothershipCore

struct ToolInboxTests {
    private func item(_ id: String?, _ title: String) -> ToolItem {
        ToolItem(id: id, title: title, source: nil, body: "b", reply: nil, commands: [])
    }

    private func run(_ id: String, at seconds: TimeInterval, _ items: [ToolItem], failure: String? = nil) -> ToolRun {
        ToolRun(
            id: id, startedAt: Date(timeIntervalSince1970: seconds), finishedAt: Date(timeIntervalSince1970: seconds + 1),
            trigger: .manual, input: nil, failure: failure, summary: "", items: items, costUSD: nil, denials: [], sessionID: nil)
    }

    @Test func testListsItemsNewestRunFirst() -> Void {
        let runs = [run("r2", at: 200, [item("b", "B")]), run("r1", at: 100, [item("a", "A")])]
        let entries = ToolInbox.entries(runs: runs, dismissed: [])
        #expect(entries.map(\.item.title) == ["B", "A"])
        #expect(entries.map(\.key) == ["id:b", "id:a"])
        #expect(entries.map(\.runID) == ["r2", "r1"])
    }

    @Test func testTheSameThingSeenAgainShowsOnceFromTheNewestRun() -> Void {
        let runs = [run("r2", at: 200, [item("m1", "newer wording")]), run("r1", at: 100, [item("m1", "older wording")])]
        #expect(ToolInbox.entries(runs: runs, dismissed: []).map(\.item.title) == ["newer wording"])
    }

    @Test func testDismissedItemsStayGone() -> Void {
        let runs = [run("r2", at: 200, [item("m1", "again"), item(nil, "no id")]), run("r1", at: 100, [item("m1", "first")])]
        let entries = ToolInbox.entries(runs: runs, dismissed: ["id:m1"])
        #expect(entries.map(\.item.title) == ["no id"])
        #expect(ToolInbox.newCount(runs: runs, dismissed: ["id:m1", entries[0].key]) == 0)
        #expect(ToolInbox.newCount(runs: runs, dismissed: []) == 2)
    }

    @Test func testRefsRoundTripThroughTheirIDs() -> Void {
        let ref = ToolRef(scope: .project("web"), slug: "triage")
        #expect(ref.id == "tool:web:triage")
        #expect(ToolRef(id: ref.id) == ref)
        #expect(ToolRef(id: "tool:_app:x") == ToolRef(scope: .app, slug: "x"))
        #expect(ToolRef(id: "ms-web-agent-abc") == nil)
        #expect(ToolRef(id: "tool:web") == nil)
    }

    @Test func testRunTemplatesNameTheToolAndTheRun() -> Void {
        let ref = ToolRef(scope: .app, slug: "triage")
        #expect(ref.template(run: "20260101-120000-abc123") == "triage/20260101-120000-abc123")
        #expect(ToolRef.parse(template: "triage/20260101-120000-abc123", projectID: "_app")?.ref == ref)
        #expect(ToolRef.parse(template: "triage/20260101-120000-abc123", projectID: "_app")?.run == "20260101-120000-abc123")
        #expect(ToolRef.parse(template: "Claude Code", projectID: "web") == nil)
    }
}
