import MothershipCore
import SwiftUI

/// Adds a tool, or edits an existing one (prefilled).
struct ToolSheet: View {
    let state: AppState
    let scope: ToolScope
    /// The tool being edited. Nil means a new tool.
    let editing: ToolConfig?
    /// Called with the tool after a successful save.
    let onSaved: (ToolRef) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var instructions: String
    @State private var mode: ToolConfig.Mode
    @State private var asksForInput: Bool
    @State private var inputLabel: String
    @State private var allow: String
    @State private var deny: String
    @State private var model: String
    @State private var maxTurns: Int
    @State private var budget: String
    @State private var hasInterval: Bool
    /// Text, read when saving: a number field only takes what was typed once it loses focus, which a click
    /// on Save does not cause.
    @State private var interval: String
    @State private var times: [TimeRow]

    /// A set time with an identity of its own, so removing one row can't leave another's controls
    /// pointing at the wrong place.
    private struct TimeRow: Identifiable {
        let id = UUID()
        var time: ScheduledTime
    }
    @State private var problem: String?

    /// What the model menu offers; a tool saved with another model keeps it as an extra entry.
    private static let models = [("haiku", "Haiku (cheapest)"), ("sonnet", "Sonnet"), ("opus", "Opus"), ("", "Claude Code's default")]

    init(state: AppState, scope: ToolScope, editing: ToolConfig?, onSaved: @escaping (ToolRef) -> Void) {
        self.state = state
        self.scope = scope
        self.editing = editing
        self.onSaved = onSaved
        let tool = editing ?? ToolConfig(slug: "", name: "", instructions: "")
        _name = State(initialValue: tool.name)
        _instructions = State(initialValue: tool.instructions)
        _mode = State(initialValue: tool.mode)
        _asksForInput = State(initialValue: tool.inputLabel != nil)
        _inputLabel = State(initialValue: tool.inputLabel ?? "")
        _allow = State(initialValue: tool.allow.joined(separator: "\n"))
        _deny = State(initialValue: tool.deny.joined(separator: "\n"))
        _model = State(initialValue: tool.model)
        _maxTurns = State(initialValue: tool.maxTurns)
        _budget = State(initialValue: tool.maxBudgetUSD.map { String($0) } ?? "")
        _hasInterval = State(initialValue: (tool.intervalMinutes ?? 0) >= 1)
        _interval = State(initialValue: String(max(tool.intervalMinutes ?? 15, 1)))
        _times = State(initialValue: tool.times.map { TimeRow(time: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing == nil ? "New Tool" : "Edit Tool").font(.headline)
            TextField("Name", text: $name)

            field("Instructions", note: "What Claude Code should do. {{input}} is what you type when running it, "
                + "{{last_run}} the time of the last successful run, {{now}} the current time.") {
                editor($instructions, height: 120, monospaced: false)
            }

            Picker("When run", selection: $mode) {
                Text("Works in the background and leaves a result").tag(ToolConfig.Mode.background)
                Text("Opens a live Claude Code session").tag(ToolConfig.Mode.session)
            }
            Toggle("Ask me for a line of input first", isOn: $asksForInput)
            if asksForInput {
                TextField("Ask for", text: $inputLabel, prompt: Text("Order number"))
            }

            HStack(alignment: .top, spacing: 12) {
                field("May use without asking", presets: ToolPermissions.allowPresets, into: $allow,
                      note: "One rule per line. Reading inside the tool's folder is always allowed; list what else it "
                        + "needs. After a run, its view offers a button for each call that was refused.") {
                    editor($allow, height: 70, monospaced: true)
                }
                field("Must never use", presets: ToolPermissions.denyPresets, into: $deny, note: mode == .background
                    ? "Refused whatever else allows it, including rules you have allowed for all of Claude Code "
                        + "in your own settings."
                    : "Refused even if you'd otherwise be asked.") {
                    editor($deny, height: 70, monospaced: true)
                }
            }

            HStack(spacing: 16) {
                Picker("Model", selection: $model) {
                    ForEach(modelChoices, id: \.0) { value, label in Text(label).tag(value) }
                }
                .frame(maxWidth: 260)
                if mode == .background {
                    Stepper("Up to \(maxTurns) steps", value: $maxTurns, in: 1...200)
                    HStack(spacing: 6) {
                        Text("Stop above $")
                        TextField("Spending limit in dollars", text: $budget, prompt: Text("no limit"))
                            .labelsHidden()
                            .frame(width: 80)
                    }
                    .help("Ends a run once it has cost more than this many dollars. Leave blank for no limit.")
                }
            }

            if mode == .background { scheduleFields }

            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    // MARK: - Running by itself

    private var scheduleFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Runs by itself").font(.callout.weight(.medium))
            HStack(spacing: 6) {
                Toggle("Every", isOn: $hasInterval)
                TextField("Minutes", text: $interval)
                    .labelsHidden()
                    .frame(width: 56)
                    .disabled(!hasInterval)
                Text("minutes").foregroundStyle(hasInterval ? .primary : .secondary)
            }
            ForEach($times) { $row in
                HStack(spacing: 6) {
                    Text("At")
                    DatePicker("Time", selection: Self.clock($row.time), displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .frame(width: 90)
                    ForEach(Self.weekdays, id: \.number) { weekday in
                        Toggle(weekday.short, isOn: Self.day(weekday.number, in: $row.time))
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .accessibilityLabel(weekday.name)
                    }
                    Button {
                        let id = row.id
                        times.removeAll { $0.id == id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove this time")
                }
            }
            Button("Add a Time") {
                // Weekdays at nine, as a starting point.
                times.append(TimeRow(time: ScheduledTime(weekdays: [2, 3, 4, 5, 6], hour: 9, minute: 0)))
            }
            .controlSize(.small)
            Text("Only while Mothership is open. Every run costs what a run by hand costs, so a short interval adds up; "
                + "the tool's view shows what it has spent today.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The days of the week in the user's order, with their calendar numbers (1 is Sunday).
    private static let weekdays: [(number: Int, short: String, name: String)] = {
        let calendar = Calendar.current
        return (0..<7).map { offset in
            let number = (calendar.firstWeekday - 1 + offset) % 7 + 1
            return (number, calendar.veryShortWeekdaySymbols[number - 1], calendar.weekdaySymbols[number - 1])
        }
    }()

    /// A set time's hour and minute as the date a time picker edits.
    private static func clock(_ time: Binding<ScheduledTime>) -> Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: time.wrappedValue.hour, minute: time.wrappedValue.minute, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                time.wrappedValue.hour = parts.hour ?? 0
                time.wrappedValue.minute = parts.minute ?? 0
            })
    }

    private static func day(_ weekday: Int, in time: Binding<ScheduledTime>) -> Binding<Bool> {
        Binding(
            get: { time.wrappedValue.weekdays.contains(weekday) },
            set: { isOn in
                if isOn { time.wrappedValue.weekdays.insert(weekday) } else { time.wrappedValue.weekdays.remove(weekday) }
            })
    }

    private var modelChoices: [(String, String)] {
        Self.models.contains { $0.0 == model } ? Self.models : Self.models + [(model, model)]
    }

    /// `presets` adds a menu of common rule sets that append their rules to `rules`.
    private func field<Content: View>(
        _ title: String, presets: [RulePreset] = [], into rules: Binding<String>? = nil, note: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                if let rules, !presets.isEmpty {
                    Menu("Add") {
                        ForEach(presets) { preset in
                            Button(preset.name) {
                                rules.wrappedValue = ToolPermissions.adding(preset.rules, to: Self.rules(rules.wrappedValue))
                                    .joined(separator: "\n")
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Add common rules to \(title)")
                }
            }
            content()
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editor(_ text: Binding<String>, height: CGFloat, monospaced: Bool) -> some View {
        TextEditor(text: text)
            .font(monospaced ? .system(size: 12, design: .monospaced) : .body)
            .frame(height: height)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
    }

    private static func rules(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func save() -> Void {
        if let message = state.validateTool(name: name, instructions: instructions) {
            problem = message
            return
        }
        let limit = budget.trimmingCharacters(in: .whitespaces)
        if !limit.isEmpty, !(Double(limit).map { $0.isFinite && $0 > 0 } ?? false) {
            problem = "The spending limit must be a number above zero, or blank."
            return
        }
        // Never guessed: a mistyped interval that was quietly "corrected" could run far more often than meant.
        var minutes: Int?
        if mode == .background, hasInterval {
            guard let typed = Int(interval.trimmingCharacters(in: .whitespaces)), (1...1440).contains(typed) else {
                problem = "The interval must be a whole number of minutes from 1 to 1440."
                return
            }
            minutes = typed
        }
        if mode == .background, times.contains(where: { $0.time.weekdays.isEmpty }) {
            problem = "Pick at least one day for each set time, or remove it."
            return
        }
        var tool = editing ?? ToolConfig(slug: "", name: name, instructions: instructions)
        tool.name = name
        tool.instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        tool.mode = mode
        let label = inputLabel.trimmingCharacters(in: .whitespaces)
        tool.inputLabel = asksForInput ? (label.isEmpty ? "Input" : label) : nil
        tool.allow = Self.rules(allow)
        tool.deny = Self.rules(deny)
        tool.model = model
        tool.maxTurns = maxTurns
        tool.maxBudgetUSD = limit.isEmpty ? nil : Double(limit)
        // A live session needs someone at it, so only a background tool keeps a schedule.
        tool.intervalMinutes = minutes
        tool.times = mode == .background ? times.map(\.time) : []
        guard let ref = state.saveTool(tool, scope: scope) else {
            problem = state.actionError
            state.actionError = nil
            return
        }
        onSaved(ref)
        dismiss()
    }
}
