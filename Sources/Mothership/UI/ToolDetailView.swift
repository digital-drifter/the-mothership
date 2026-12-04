import AppKit
import MothershipCore
import SwiftUI

/// The main pane for a selected tool: run it, and read what its runs left behind.
struct ToolDetailView: View {
    let row: ToolRow
    let subtitle: String
    let state: AppState
    let navigation: SidebarNavigation

    @State private var isEditing = false
    @State private var showsEarlierRuns = false

    private var ref: ToolRef { row.ref }
    private var tool: ToolConfig? { state.config.tool(ref.slug, in: ref.scope) }
    private var runs: [ToolRun] { state.toolRuns[ref.id] ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    refusals
                    results
                    if row.mode == .background, !runs.isEmpty { earlierRuns }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Per tool, so one tool's open "Runs" list or half-typed input doesn't carry over to the next.
        .id(row.id)
        .navigationTitle(row.name)
        .navigationSubtitle(subtitle)
        .sheet(isPresented: $isEditing) {
            ToolSheet(state: state, scope: ref.scope, editing: tool) { _ in }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            ToolRunButton(row: row, inputLabel: tool?.inputLabel, state: state, navigation: navigation, style: .prominent)
            status
            Spacer()
            schedule
            if state.inbox(for: ref).count > 1 {
                Button("Dismiss All") { state.dismissAll(in: ref) }
            }
            Button("Edit\u{2026}") { isEditing = true }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// When the tool next runs by itself, what it has cost today, and a switch for its schedule.
    @ViewBuilder
    private var schedule: some View {
        if row.schedule != .none, let tool {
            // Redrawn each minute so "next run" doesn't go stale while the view is open.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .trailing, spacing: 2) {
                    if row.schedule == .paused {
                        Text("Schedule paused").foregroundStyle(.secondary)
                    } else if let next = ToolScheduler.nextRun(
                        tool: tool, lastStart: runs.map(\.startedAt).max(), now: context.date) {
                        Text(next <= context.date ? "Runs next: now" : "Runs next: \(Self.when(next, from: context.date))")
                            .foregroundStyle(.secondary)
                    }
                    let spent = Self.spentToday(runs, on: context.date)
                    if spent > 0 {
                        Text("Today: \(spent.formatted(.currency(code: "USD").precision(.fractionLength(2))))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
            Button(row.schedule == .paused ? "Resume" : "Pause") { state.setPaused(row.schedule == .active, for: ref) }
                .help(row.schedule == .paused ? "Let it run by itself again" : "Stop it running by itself; Run still works")
        }
    }

    /// "10:45" today, or "Thu 09:30" on another day.
    static func when(_ date: Date, from now: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func spentToday(_ runs: [ToolRun], on day: Date) -> Double {
        runs.filter { Calendar.current.isDate($0.startedAt, inSameDayAs: day) }.reduce(0) { $0 + ($1.costUSD ?? 0) }
    }

    @ViewBuilder
    private var status: some View {
        if row.mode == .session {
            Text(row.sessions.isEmpty ? "Opens a live session." : "\(row.sessions.count) session\(row.sessions.count == 1 ? "" : "s") in the sidebar.")
                .foregroundStyle(.secondary)
        } else if row.isRunning || runs.first?.finishedAt == nil && !runs.isEmpty {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Working\u{2026}").foregroundStyle(.secondary)
            }
        } else if let last = runs.first {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.line(for: last)).foregroundStyle(.secondary)
                if let failure = last.failure {
                    Text(failure).foregroundStyle(.red).textSelection(.enabled).lineLimit(3)
                }
            }
            .font(.callout)
        } else {
            Text("Not run yet.").foregroundStyle(.secondary)
        }
    }

    // MARK: - Refused calls

    /// What the last run was refused, each with a button that allows it from now on.
    @ViewBuilder
    private var refusals: some View {
        if row.mode == .background, let last = runs.first(where: { $0.finishedAt != nil }), !last.denials.isEmpty {
            let suggestions = ToolPermissions.suggestions(denials: last.denials, allowed: tool?.allow ?? [])
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(
                        "The last run was refused \(last.denials.count) call\(last.denials.count == 1 ? "" : "s")",
                        systemImage: "hand.raised")
                        .font(.headline)
                    Spacer()
                    let safe = ToolPermissions.safeRules(in: suggestions)
                    if safe.count > 1 {
                        Button(safe.count == suggestions.count ? "Allow All" : "Allow the \(safe.count) Read-Only Tools") {
                            state.allow(safe, in: ref)
                        }
                    }
                }
                if suggestions.isEmpty {
                    Text("Everything it asked for is allowed now. Run it again.").foregroundStyle(.secondary)
                } else {
                    Text("A tool can read inside its own folder. Anything else it uses has to be allowed: allow what this tool should be able to do, then run it again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(suggestions) { suggestion in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(suggestion.label)
                                Text(suggestion.rule)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                if suggestion.attempt != suggestion.rule {
                                    Text("It tried: \(suggestion.attempt)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .truncationMode(.tail)
                                        .help(suggestion.attempt)
                                }
                                if let caution = suggestion.caution {
                                    Label(caution, systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button("Allow") { state.allow([suggestion.rule], in: ref) }
                                .controlSize(.small)
                                .accessibilityLabel("Allow \(suggestion.label)")
                        }
                    }
                }
            }
            .padding(12)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
        }
    }

    // MARK: - Results

    @ViewBuilder
    private var results: some View {
        let entries = state.inbox(for: ref)
        if row.mode == .session {
            if let tool {
                Text(tool.instructions).textSelection(.enabled).foregroundStyle(.secondary)
            }
        } else if entries.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(runs.isEmpty ? "Run this tool to see its results here." : "Nothing waiting for you.")
                    .font(.title3)
                if let last = runs.first(where: { $0.finishedAt != nil && $0.failure == nil }), !last.items.isEmpty {
                    Text("The last run's \(last.items.count) item\(last.items.count == 1 ? " was" : "s were") already dismissed.")
                        .foregroundStyle(.secondary)
                }
                if let summary = runs.first(where: { $0.finishedAt != nil && $0.failure == nil })?.summary, !summary.isEmpty {
                    Text(summary).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            .padding(.vertical, 8)
        } else {
            ForEach(entries) { entry in
                ToolItemCard(entry: entry) { state.dismiss(entry.key, in: ref) }
            }
        }
    }

    private var earlierRuns: some View {
        DisclosureGroup("Runs", isExpanded: $showsEarlierRuns) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(runs) { run in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.line(for: run)).font(.callout)
                        if let failure = run.failure {
                            Text(failure).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                        } else if !run.summary.isEmpty {
                            Text(run.summary).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if !run.denials.isEmpty {
                            Text("Refused: " + run.denials.joined(separator: "; "))
                                .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                        }
                    }
                    Divider()
                }
            }
            .padding(.top, 6)
        }
    }

    /// "Today 10:42 · by hand · 3 items · $0.02 · 1 call refused"
    static func line(for run: ToolRun) -> String {
        var parts = [run.startedAt.formatted(date: .abbreviated, time: .shortened)]
        switch run.trigger {
        case .manual: parts.append("by hand")
        case .interval: parts.append("on its interval")
        case .time: parts.append("at its set time")
        }
        if run.finishedAt == nil {
            parts.append("working")
        } else if run.failure == nil {
            parts.append("\(run.items.count) item\(run.items.count == 1 ? "" : "s")")
        } else {
            parts.append("failed")
        }
        if let cost = run.costUSD { parts.append(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...3)))) }
        if !run.denials.isEmpty { parts.append("\(run.denials.count) call\(run.denials.count == 1 ? "" : "s") refused") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// One result item: what it is, a drafted reply and proposed commands to copy.
private struct ToolItemCard: View {
    let entry: ToolInboxEntry
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.item.title).font(.headline).textSelection(.enabled)
                Spacer()
                Text(entry.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                Button("Dismiss", action: dismiss).controlSize(.small)
            }
            if let source = entry.item.source {
                Text(source).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text(entry.item.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let reply = entry.item.reply {
                copyBox(title: "Drafted reply", text: reply, monospaced: false)
            }
            ForEach(Array(entry.item.commands.enumerated()), id: \.offset) { _, command in
                copyBox(title: command.label.isEmpty ? "Command" : command.label, text: command.command, monospaced: true)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }

    private func copyBox(title: String, text: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 8) {
                Text(text)
                    .font(monospaced ? .system(size: 12, design: .monospaced) : .body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .controlSize(.small)
                .accessibilityLabel("Copy \(title)")
            }
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
        }
    }
}

/// Runs a tool (asking for its input first when it wants one), or stops it while it works.
struct ToolRunButton: View {
    enum Style {
        case prominent
        case icon
    }

    let row: ToolRow
    let inputLabel: String?
    let state: AppState
    let navigation: SidebarNavigation
    let style: Style

    @State private var isAsking = false
    @State private var input = ""

    /// A background tool does one run at a time; a session tool can always open another session.
    private var isStoppable: Bool { row.mode == .background && row.isRunning }

    var body: some View {
        Group {
            switch style {
            case .prominent:
                Button(isStoppable ? "Stop" : (row.mode == .session ? "Open Session" : "Run"), action: act)
                    .buttonStyle(.borderedProminent)
            case .icon:
                Button(action: act) {
                    Image(systemName: isStoppable ? "stop.fill" : "play.fill").imageScale(.small).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(isStoppable ? "Stop" : "Run")
                .accessibilityLabel("\(isStoppable ? "Stop" : "Run") \(row.name)")
            }
        }
        .alert(row.name, isPresented: $isAsking) {
            TextField(inputLabel ?? "Input", text: $input)
            Button("Run") { run(input: input) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(inputLabel ?? "Input")
        }
    }

    private func act() -> Void {
        if isStoppable {
            Task { await state.stopTool(row.ref) }
        } else if inputLabel != nil {
            input = ""
            isAsking = true
        } else {
            run(input: nil)
        }
    }

    private func run(input: String?) -> Void {
        Task {
            let before = navigation.selection
            let session = await state.runTool(row.ref, input: input)
            // Don't override a selection made while the run was starting.
            guard navigation.selection == before else { return }
            if row.mode == .session {
                // A session is something to watch.
                if let session { navigation.selection = session }
            } else if style == .prominent {
                navigation.selection = row.id
            }
            // A background run started from the sidebar leaves the user where they are; its row shows it working.
        }
    }
}
