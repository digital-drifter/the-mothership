import Foundation

/// Turns `git diff` output (unified format, `a/` and `b/` prefixes) into files, hunks and lines.
public enum DiffParser {
    /// A file with more diff lines than this is reported as `.tooLarge` instead of being drawn.
    public static let maxLinesPerFile = 2000

    public static func parse(_ output: String, maxLinesPerFile: Int = DiffParser.maxLinesPerFile) -> [FileDiff] {
        var files: [FileDiff] = []
        var current: FileBuilder?
        for line in lines(of: output) {
            if let builder = current, builder.isInsideHunk {
                current?.addHunkLine(line)
            } else if line.hasPrefix("diff --git ") {
                if let current { files.append(current.build()) }
                current = FileBuilder(header: String(line.dropFirst("diff --git ".count)), maxLines: maxLinesPerFile)
            } else {
                current?.addHeaderLine(line)
            }
        }
        if let current { files.append(current.build()) }
        return files
    }

    /// A file that exists only in the working tree, as an all-added diff.
    public static func added(
        path: String, contents: String, maxLinesPerFile: Int = DiffParser.maxLinesPerFile
    ) -> FileDiff {
        var texts = lines(of: contents)
        if texts.last == "" { texts.removeLast() }
        guard !texts.isEmpty else {
            return FileDiff(path: path, change: .added, content: .hunks([]), added: 0, removed: 0)
        }
        guard texts.count <= maxLinesPerFile else {
            return FileDiff(path: path, change: .added, content: .tooLarge, added: texts.count, removed: 0)
        }
        let lines = texts.enumerated().map { index, text in
            DiffLine(kind: .added, oldNumber: nil, newNumber: index + 1, text: text)
        }
        let hunk = Hunk(header: "@@ -0,0 +1,\(lines.count) @@", lines: lines)
        return FileDiff(path: path, change: .added, content: .hunks([hunk]), added: lines.count, removed: 0)
    }

    /// Splits on line feeds and drops the carriage return of a CRLF ending. Works on bytes, because in a
    /// Swift string "\r\n" is a single character that a split on "\n" would miss.
    private static func lines(of text: String) -> [String] {
        text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { bytes in
            String(decoding: bytes.last == UInt8(ascii: "\r") ? bytes.dropLast() : bytes, as: UTF8.self)
        }
    }

    /// Undoes git's C-style quoting of unusual paths: `"caf\303\251.txt"` is `café.txt`.
    static func unquote(_ quoted: String) -> String {
        guard quoted.count >= 2, quoted.hasPrefix("\""), quoted.hasSuffix("\"") else { return quoted }
        var bytes: [UInt8] = []
        var input = Array(quoted.utf8.dropFirst().dropLast())[...]
        while let byte = input.popFirst() {
            guard byte == UInt8(ascii: "\\"), let escaped = input.popFirst() else {
                bytes.append(byte)
                continue
            }
            switch escaped {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "a"): bytes.append(0x07)
            case UInt8(ascii: "b"): bytes.append(0x08)
            case UInt8(ascii: "f"): bytes.append(0x0C)
            case UInt8(ascii: "v"): bytes.append(0x0B)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(escaped - UInt8(ascii: "0"))
                for _ in 0..<2 {
                    guard let digit = input.first, (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) else { break }
                    value = value * 8 + Int(digit - UInt8(ascii: "0"))
                    input.removeFirst()
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default: bytes.append(escaped)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Collects one file's header lines and hunks.
private struct FileBuilder {
    private let maxLines: Int
    private var headerOldPath: String?
    private var headerNewPath: String?
    private var oldPath: String?
    private var newPath: String?
    private var renamedFrom: String?
    private var renamedTo: String?
    private var isAdded = false
    private var isDeleted = false
    private var isBinary = false
    private var isTooLarge = false
    private var hunks: [Hunk] = []
    private var added = 0
    private var removed = 0
    private var lineCount = 0
    /// Lines the current hunk still owes on each side, from its header.
    private var oldRemaining = 0
    private var newRemaining = 0
    private var oldNumber = 0
    private var newNumber = 0

    /// Inside a hunk every line is content, even one that looks like a header (`--- a/x` removes `-- a/x`).
    var isInsideHunk: Bool { oldRemaining > 0 || newRemaining > 0 }

    /// `header` is what follows `diff --git `.
    init(header: String, maxLines: Int) {
        self.maxLines = maxLines
        (headerOldPath, headerNewPath) = Self.paths(inHeader: header)
    }

    mutating func addHeaderLine(_ line: String) -> Void {
        if line.hasPrefix("@@ ") {
            startHunk(line)
        } else if line.hasPrefix("\\") {
            // The note about a missing final newline can follow a hunk's last counted line.
            appendLine(DiffLine(kind: .noNewline, oldNumber: nil, newNumber: nil, text: Self.noteText(line)))
        } else if line.hasPrefix("--- ") {
            oldPath = Self.path(inFileLine: line.dropFirst(4))
        } else if line.hasPrefix("+++ ") {
            newPath = Self.path(inFileLine: line.dropFirst(4))
        } else if line.hasPrefix("new file mode ") {
            isAdded = true
        } else if line.hasPrefix("deleted file mode ") {
            isDeleted = true
        } else if line.hasPrefix("rename from ") {
            renamedFrom = DiffParser.unquote(String(line.dropFirst("rename from ".count)))
        } else if line.hasPrefix("rename to ") {
            renamedTo = DiffParser.unquote(String(line.dropFirst("rename to ".count)))
        } else if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") {
            isBinary = true
        }
    }

    mutating func addHunkLine(_ line: String) -> Void {
        switch line.first {
        case "+":
            added += 1
            newRemaining -= 1
            appendLine(DiffLine(kind: .added, oldNumber: nil, newNumber: newNumber, text: String(line.dropFirst())))
            newNumber += 1
        case "-":
            removed += 1
            oldRemaining -= 1
            appendLine(DiffLine(kind: .removed, oldNumber: oldNumber, newNumber: nil, text: String(line.dropFirst())))
            oldNumber += 1
        case "\\":
            appendLine(DiffLine(kind: .noNewline, oldNumber: nil, newNumber: nil, text: Self.noteText(line)))
        default:
            // A context line; an empty one may have lost its leading space on the way.
            oldRemaining -= 1
            newRemaining -= 1
            appendLine(
                DiffLine(kind: .context, oldNumber: oldNumber, newNumber: newNumber, text: String(line.dropFirst())))
            oldNumber += 1
            newNumber += 1
        }
        oldRemaining = max(oldRemaining, 0)
        newRemaining = max(newRemaining, 0)
    }

    func build() -> FileDiff {
        let change: FileDiff.Change
        if isAdded {
            change = .added
        } else if isDeleted {
            change = .deleted
        } else if let renamedFrom {
            change = .renamed(from: renamedFrom)
        } else {
            change = .modified
        }
        let old = oldPath ?? renamedFrom ?? headerOldPath
        let new = renamedTo ?? newPath ?? headerNewPath
        let path = (isDeleted ? old ?? new : new ?? old) ?? ""
        let content: FileDiff.Content = isBinary ? .binary : isTooLarge ? .tooLarge : .hunks(hunks)
        return FileDiff(path: path, change: change, content: content, added: added, removed: removed)
    }

    private mutating func startHunk(_ header: String) -> Void {
        // "@@ -12,3 +12,4 @@ context": a missing count means 1.
        let parts = header.split(separator: " ")
        guard parts.count >= 3, let old = Self.range(parts[1], sign: "-"), let new = Self.range(parts[2], sign: "+")
        else { return }
        (oldNumber, oldRemaining) = old
        (newNumber, newRemaining) = new
        if !isTooLarge { hunks.append(Hunk(header: header, lines: [])) }
    }

    private mutating func appendLine(_ line: DiffLine) -> Void {
        guard !isTooLarge, !hunks.isEmpty else { return }
        lineCount += 1
        if lineCount > maxLines {
            isTooLarge = true
            hunks = []
        } else {
            hunks[hunks.count - 1].lines.append(line)
        }
    }

    private static func range(_ text: Substring, sign: Character) -> (start: Int, count: Int)? {
        guard text.first == sign else { return nil }
        let numbers = text.dropFirst().split(separator: ",")
        guard let first = numbers.first, let start = Int(first) else { return nil }
        return (start, numbers.count > 1 ? Int(numbers[1]) ?? 1 : 1)
    }

    private static func noteText(_ line: String) -> String {
        String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    /// The path in a `--- a/x` or `+++ b/x` line; nil for `/dev/null`.
    private static func path(inFileLine text: Substring) -> String? {
        var path: String
        if text.hasPrefix("\""), let end = text.lastIndex(of: "\""), end > text.startIndex {
            // Quoted; a tab may still follow the closing quote when the path has spaces.
            path = DiffParser.unquote(String(text[...end]))
        } else {
            // Git puts a tab after a path that contains spaces.
            path = String(text.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        }
        if path == "/dev/null" { return nil }
        if path.hasPrefix("a/") || path.hasPrefix("b/") { path.removeFirst(2) }
        return path
    }

    /// Both paths of a `diff --git a/x b/x` line. Used only when no other line names the file.
    private static func paths(inHeader header: String) -> (old: String?, new: String?) {
        if header.hasPrefix("\"") {
            // "a/x" "b/x": the first quoted part ends at the first quote that isn't escaped.
            let characters = Array(header)
            var index = 1
            while index < characters.count, characters[index] != "\"" {
                index += characters[index] == "\\" ? 2 : 1
            }
            guard index < characters.count else { return (nil, nil) }
            let old = DiffParser.unquote(String(characters[...index]))
            let new = DiffParser.unquote(String(characters[min(index + 2, characters.count)...]))
            return (strip(old), strip(new))
        }
        // Unquoted: for anything but a rename the two halves are the same path, which finds the middle
        // even when the path has spaces.
        let bytes = Array(header.utf8)
        let length = (bytes.count - 5) / 2
        if bytes.count >= 5, (bytes.count - 5) % 2 == 0 {
            let old = String(decoding: bytes[..<(length + 2)], as: UTF8.self)
            let new = String(decoding: bytes[(length + 3)...], as: UTF8.self)
            if old.hasPrefix("a/"), new.hasPrefix("b/"), old.dropFirst(2) == new.dropFirst(2) {
                return (strip(old), strip(new))
            }
        }
        guard let middle = header.range(of: " b/") else { return (nil, nil) }
        return (strip(String(header[..<middle.lowerBound])), strip(String(header[middle.lowerBound...].dropFirst())))
    }

    private static func strip(_ path: String) -> String {
        path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }
}
