import AppKit
import MothershipCore
import SwiftUI

/// A project's uncommitted changes as a unified diff, shown over the right side of the detail area.
struct ChangesPanel: View {
    let model: ChangesModel
    /// The width of the detail area the panel lies over.
    let availableWidth: Double

    /// The width the user dragged the panel to; 0 until they have.
    @AppStorage("changesPanelWidth") private var storedWidth = 0.0
    @State private var widthAtDragStart: Double?
    @FocusState private var hasFocus: Bool

    private static let handleWidth = 8.0
    private static let refreshInterval = Duration.seconds(3)

    private var width: Double {
        ChangesPanelLayout.width(stored: storedWidth > 0 ? storedWidth : nil, available: availableWidth)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        // The shadow belongs to the backdrop alone; on the whole panel it would fall under every row too.
        .background {
            Rectangle().fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 8, x: -2)
        }
        .overlay(alignment: .leading) { resizeHandle }
        // Opening the panel leaves the keyboard with the terminal; a click in the panel takes it, and
        // Escape then closes the panel.
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($hasFocus)
        .simultaneousGesture(TapGesture().onEnded { hasFocus = true })
        .onExitCommand { closeAndReturnFocus() }
        .task(id: model.projectSlug) {
            await model.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval)
                if !Task.isCancelled, NSApp.isActive { await model.refresh() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changes in \(model.projectName)")
    }

    /// Closing from inside the panel (its button, or Escape) means the panel had the keyboard; it goes
    /// back to the terminal, or typing would reach nothing until the next click.
    private func closeAndReturnFocus() -> Void {
        let window = NSApp.keyWindow
        model.close()
        // After SwiftUI has taken the panel out of the window.
        DispatchQueue.main.async { PaneTerminalView.focusFirst(in: window) }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Changes").font(.headline)
                Text(model.projectName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh")
                .accessibilityLabel("Refresh")
                Button {
                    closeAndReturnFocus()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close")
                .accessibilityLabel("Close")
            }
            if let summary = model.content.summary, summary.files > 0 {
                HStack(spacing: 10) {
                    Text("\(summary.files) file\(summary.files == 1 ? "" : "s")").foregroundStyle(.secondary)
                    LineCounts(added: summary.added, removed: summary.removed)
                }
                .font(.callout)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.content {
        case .loading:
            ProgressView().controlSize(.small)
        case .gitMissing:
            ContentUnavailableView(
                "Git isn't installed", systemImage: "questionmark.folder",
                description: Text("Install Apple's developer tools (xcode-select --install) or git from Homebrew, then reopen Mothership."))
        case .folderMissing:
            ContentUnavailableView(
                "Folder not found", systemImage: "folder.badge.questionmark",
                description: Text("This project's folder is no longer on disk."))
        case .notARepository:
            ContentUnavailableView(
                "Not a git repository", systemImage: "folder",
                description: Text("Changes are read from git, and this project's folder isn't in a repository."))
        case .tooMany:
            ContentUnavailableView(
                "Too many changes to show", systemImage: "doc.on.doc",
                description: Text("The diff is larger than Mothership reads."))
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't read the changes", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message).textSelection(.enabled)
            }
        case .loaded(let set):
            if set.files.isEmpty && set.omittedUntracked == 0 {
                ContentUnavailableView(
                    "No changes", systemImage: "checkmark.circle",
                    description: Text("Everything matches the last commit."))
            } else {
                fileList(set)
            }
        }
    }

    private func fileList(_ set: ChangeSet) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(set.files) { file in
                    Section {
                        if !model.isCollapsed(file.id) {
                            FileBody(file: file, minWidth: width)
                        }
                    } header: {
                        FileHeader(file: file, isCollapsed: model.isCollapsed(file.id)) {
                            model.toggleCollapsed(file.id)
                        }
                    }
                }
                if set.omittedUntracked > 0 {
                    Text("and \(set.omittedUntracked) more untracked file\(set.omittedUntracked == 1 ? "" : "s")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(12)
                }
            }
        }
    }

    // MARK: - Resizing

    /// An invisible strip on the left edge; dragging it changes the panel's width.
    private var resizeHandle: some View {
        Color.clear
            .frame(width: Self.handleWidth)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .leading) { Divider() }
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let start = widthAtDragStart ?? width
                        widthAtDragStart = start
                        storedWidth = ChangesPanelLayout.width(
                            stored: start - drag.translation.width, available: availableWidth)
                    }
                    .onEnded { _ in widthAtDragStart = nil }
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Files

/// "+42 −7", each part only when it isn't zero.
private struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            if added > 0 { Text("+\(added)").foregroundStyle(.green) }
            if removed > 0 { Text("\u{2212}\(removed)").foregroundStyle(.red) }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(added) added, \(removed) removed")
    }
}

/// A file's row: click to fold or unfold its diff.
private struct FileHeader: View {
    let file: FileDiff
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(title)
                if let tag {
                    Text(tag)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 8)
                LineCounts(added: file.added, removed: file.removed).font(.callout)
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Opaque: the header stays pinned while its lines scroll underneath.
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
        .contextMenu {
            Button("Copy Path") { copy(file.path) }
            Button("Copy Diff") { copy(file.text) }.disabled(file.text.isEmpty)
        }
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
    }

    private var title: String {
        if case .renamed(let from) = file.change { return "\(from) \u{2192} \(file.path)" }
        return file.path
    }

    private var tag: String? {
        switch file.change {
        case .added: "new"
        case .deleted: "deleted"
        case .renamed: "renamed"
        case .modified: nil
        }
    }
}

/// A file's hunks, or one line saying why there is nothing to draw.
private struct FileBody: View {
    let file: FileDiff
    /// The panel's width, so line tints reach its right edge even when every line is short.
    let minWidth: Double

    var body: some View {
        switch file.content {
        case .binary:
            note("Binary file")
        case .tooLarge:
            note("Too large to show")
        case .hunks(let hunks) where hunks.isEmpty:
            note("No text to show")
        case .hunks(let hunks):
            let digits = Self.digits(in: hunks)
            // Long lines scroll sideways with their file instead of wrapping.
            ScrollView(.horizontal) {
                FullWidthRows(minWidth: minWidth) {
                    ForEach(Array(hunks.enumerated()), id: \.offset) { _, hunk in
                        Text(hunk.header)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05))
                        ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                            DiffLineRow(line: line, digits: digits)
                        }
                    }
                }
                .font(.system(size: 12, design: .monospaced))
            }
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Divider() }
    }

    /// How many digits the widest line number in the file needs.
    private static func digits(in hunks: [Hunk]) -> Int {
        let largest = hunks.flatMap(\.lines).reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }
        return String(largest).count
    }
}

/// One line of a diff: old number, new number, marker, text.
private struct DiffLineRow: View {
    let line: DiffLine
    let digits: Int

    var body: some View {
        HStack(spacing: 0) {
            Text(gutter).foregroundStyle(.secondary)
            Text(line.kind == .noNewline ? line.text : line.text.replacingOccurrences(of: "\t", with: "    "))
                .foregroundStyle(line.kind == .noNewline ? .secondary : .primary)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint)
        .contextMenu {
            Button("Copy Line") { copy(line.text) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var gutter: String {
        "\(pad(line.oldNumber)) \(pad(line.newNumber)) \(marker) "
    }

    private var marker: String {
        switch line.kind {
        case .added: "+"
        case .removed: "\u{2212}"
        case .context, .noNewline: " "
        }
    }

    private var tint: Color {
        switch line.kind {
        case .added: Color.green.opacity(0.18)
        case .removed: Color.red.opacity(0.18)
        case .context, .noNewline: Color.clear
        }
    }

    private var spoken: String {
        switch line.kind {
        case .added: "Added: \(line.text)"
        case .removed: "Removed: \(line.text)"
        case .context, .noNewline: line.text
        }
    }

    private func pad(_ number: Int?) -> String {
        let text = number.map(String.init) ?? ""
        return String(repeating: " ", count: max(digits - text.count, 0)) + text
    }
}

/// Stacks rows and gives each the width of the widest one (at least `minWidth`), so backgrounds line up.
/// A plain VStack inside a horizontal scroll view leaves every row at its own text's width.
private struct FullWidthRows: Layout {
    let minWidth: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> CGSize {
        if cache.count != subviews.count { cache = subviews.map { $0.sizeThatFits(.unspecified) } }
        let width = cache.reduce(CGFloat(minWidth)) { max($0, $1.width) }
        return CGSize(width: width, height: cache.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGSize]) -> Void {
        if cache.count != subviews.count { cache = subviews.map { $0.sizeThatFits(.unspecified) } }
        var y = bounds.minY
        for (subview, size) in zip(subviews, cache) {
            subview.place(
                at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: size.height))
            y += size.height
        }
    }

    func makeCache(subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(.unspecified) }
    }
}

private func copy(_ text: String) -> Void {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
