import Testing
@testable import MothershipCore

struct DiffParserTests {
    private static let modified = """
        diff --git a/src/a.swift b/src/a.swift
        index 1111111..2222222 100644
        --- a/src/a.swift
        +++ b/src/a.swift
        @@ -1,3 +1,3 @@ func a()
         one
        -two
        +2
         three

        """

    private func numbers(_ lines: [DiffLine]) -> [[Int?]] {
        lines.map { [$0.oldNumber, $0.newNumber] }
    }

    private func hunks(_ file: FileDiff) -> [Hunk] {
        if case .hunks(let hunks) = file.content { return hunks }
        return []
    }

    @Test func testParsesAModifiedFile() -> Void {
        let files = DiffParser.parse(Self.modified)
        #expect(files.count == 1)
        let file = files[0]
        #expect(file.path == "src/a.swift")
        #expect(file.change == .modified)
        #expect(file.added == 1)
        #expect(file.removed == 1)
        let hunk = hunks(file)[0]
        #expect(hunk.header == "@@ -1,3 +1,3 @@ func a()")
        #expect(hunk.lines.map(\.kind) == [.context, .removed, .added, .context])
        #expect(hunk.lines.map(\.text) == ["one", "two", "2", "three"])
        #expect(numbers(hunk.lines) == [[1, 1], [2, nil], [nil, 2], [3, 3]])
    }

    @Test func testParsesTwoFilesAndTwoHunks() -> Void {
        let output = """
            diff --git a/a.txt b/a.txt
            index 1..2 100644
            --- a/a.txt
            +++ b/a.txt
            @@ -1,2 +1,2 @@
            -a
            +A
             b
            @@ -40,2 +40,3 @@
             x
            +y
             z
            diff --git a/b.txt b/b.txt
            index 3..4 100644
            --- a/b.txt
            +++ b/b.txt
            @@ -7 +7 @@
            -old
            +new

            """
        let files = DiffParser.parse(output)
        #expect(files.map(\.path) == ["a.txt", "b.txt"])
        #expect(hunks(files[0]).count == 2)
        #expect(numbers(hunks(files[0])[1].lines) == [[40, 40], [nil, 41], [41, 42]])
        #expect(files[0].added == 2)
        #expect(files[0].removed == 1)
        #expect(numbers(hunks(files[1])[0].lines) == [[7, nil], [nil, 7]])
    }

    @Test func testParsesAnAddedAndADeletedFile() -> Void {
        let output = """
            diff --git a/new.txt b/new.txt
            new file mode 100644
            index 0000000..1111111
            --- /dev/null
            +++ b/new.txt
            @@ -0,0 +1,2 @@
            +a
            +b
            diff --git a/gone.txt b/gone.txt
            deleted file mode 100644
            index 1111111..0000000
            --- a/gone.txt
            +++ /dev/null
            @@ -1 +0,0 @@
            -bye

            """
        let files = DiffParser.parse(output)
        #expect(files.map(\.path) == ["new.txt", "gone.txt"])
        #expect(files.map(\.change) == [.added, .deleted])
        #expect(files[0].added == 2)
        #expect(files[1].removed == 1)
        #expect(numbers(hunks(files[0])[0].lines) == [[nil, 1], [nil, 2]])
    }

    @Test func testParsesARename() -> Void {
        let output = """
            diff --git a/old.txt b/new.txt
            similarity index 80%
            rename from old.txt
            rename to new.txt
            index 1..2 100644
            --- a/old.txt
            +++ b/new.txt
            @@ -1 +1 @@
            -a
            +b
            diff --git a/x y.txt b/z.txt
            similarity index 100%
            rename from x y.txt
            rename to z.txt

            """
        let files = DiffParser.parse(output)
        #expect(files.map(\.path) == ["new.txt", "z.txt"])
        #expect(files[0].change == .renamed(from: "old.txt"))
        #expect(files[1].change == .renamed(from: "x y.txt"))
        #expect(files[1].content == .hunks([]))
    }

    @Test func testParsesABinaryFile() -> Void {
        let output = """
            diff --git a/x.png b/x.png
            index 1..2 100644
            Binary files a/x.png and b/x.png differ

            """
        let files = DiffParser.parse(output)
        #expect(files.map(\.path) == ["x.png"])
        #expect(files[0].content == .binary)
        #expect(files[0].added == 0)
        #expect(files[0].removed == 0)
    }

    @Test func testParsesAModeOnlyChange() -> Void {
        let output = """
            diff --git a/bin/my run.sh b/bin/my run.sh
            old mode 100644
            new mode 100755

            """
        let files = DiffParser.parse(output)
        #expect(files.map(\.path) == ["bin/my run.sh"])
        #expect(files[0].change == .modified)
        #expect(files[0].content == .hunks([]))
    }

    @Test func testParsesAQuotedPath() -> Void {
        let output = """
            diff --git "a/caf\\303\\251 \\"x\\".txt" "b/caf\\303\\251 \\"x\\".txt"
            index 1..2 100644
            --- "a/caf\\303\\251 \\"x\\".txt"
            +++ "b/caf\\303\\251 \\"x\\".txt"
            @@ -1 +1 @@
            -a
            +b

            """
        #expect(DiffParser.parse(output).map(\.path) == ["café \"x\".txt"])
    }

    @Test func testParsesAQuotedPathWithSpaces() -> Void {
        // A path with a space and a quote is quoted and still gets the tab git puts after spaces.
        let output = "diff --git \"a/my dir/caf\\303\\251 \\\"q\\\".txt\" \"b/my dir/caf\\303\\251 \\\"q\\\".txt\"\n"
            + "index 1..2 100644\n--- \"a/my dir/caf\\303\\251 \\\"q\\\".txt\"\t\n+++ \"b/my dir/caf\\303\\251 \\\"q\\\".txt\"\t\n"
            + "@@ -1 +1 @@\n-a\n+b\n"
        #expect(DiffParser.parse(output).map(\.path) == ["my dir/café \"q\".txt"])
    }

    @Test func testParsesAQuotedPathWithoutHunks() -> Void {
        let output = """
            diff --git "a/caf\\303\\251.sh" "b/caf\\303\\251.sh"
            old mode 100644
            new mode 100755

            """
        #expect(DiffParser.parse(output).map(\.path) == ["café.sh"])
    }

    @Test func testParsesAPathWithSpaces() -> Void {
        let output = "diff --git a/my file.txt b/my file.txt\nindex 1..2 100644\n--- a/my file.txt\t\n+++ b/my file.txt\t\n@@ -1 +1 @@\n-a\n+b\n"
        #expect(DiffParser.parse(output).map(\.path) == ["my file.txt"])
    }

    @Test func testNoNewlineMarkerIsNotCounted() -> Void {
        let output = """
            diff --git a/a.txt b/a.txt
            index 1..2 100644
            --- a/a.txt
            +++ b/a.txt
            @@ -1,2 +1,2 @@
             keep
            -old
            \\ No newline at end of file
            +new
            \\ No newline at end of file

            """
        let file = DiffParser.parse(output)[0]
        let lines = hunks(file)[0].lines
        #expect(lines.map(\.kind) == [.context, .removed, .noNewline, .added, .noNewline])
        #expect(numbers(lines) == [[1, 1], [2, nil], [nil, nil], [nil, 2], [nil, nil]])
        #expect(file.added == 1)
        #expect(file.removed == 1)
    }

    @Test func testAFileOverTheLimitIsTooLarge() -> Void {
        let output = """
            diff --git a/big.txt b/big.txt
            new file mode 100644
            --- /dev/null
            +++ b/big.txt
            @@ -0,0 +1,5 @@
            +1
            +2
            +3
            +4
            +5
            diff --git a/small.txt b/small.txt
            index 1..2 100644
            --- a/small.txt
            +++ b/small.txt
            @@ -1 +1 @@
            -a
            +b

            """
        let files = DiffParser.parse(output, maxLinesPerFile: 3)
        #expect(files.map(\.path) == ["big.txt", "small.txt"])
        #expect(files[0].content == .tooLarge)
        #expect(files[0].added == 5)
        #expect(files[0].change == .added)
        #expect(hunks(files[1]).count == 1)
    }

    @Test func testKeepsCarriageReturnsOutOfTheText() -> Void {
        let output = "diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-a\r\n+b\r\n"
        let lines = hunks(DiffParser.parse(output)[0])[0].lines
        #expect(lines.map(\.text) == ["a", "b"])
    }

    @Test func testALineThatLooksLikeAHeaderInsideAHunkIsContent() -> Void {
        let output = """
            diff --git a/a.md b/a.md
            index 1..2 100644
            --- a/a.md
            +++ b/a.md
            @@ -1,2 +1,2 @@
            ---- a/not-a-header
            +++ b/also-content
             tail

            """
        let file = DiffParser.parse(output)[0]
        #expect(file.path == "a.md")
        #expect(hunks(file)[0].lines.map(\.text) == ["--- a/not-a-header", "++ b/also-content", "tail"])
    }

    @Test func testEmptyOutputIsNoFiles() -> Void {
        #expect(DiffParser.parse("") == [])
    }

    @Test func testAddedBuildsAnAllAddedFile() -> Void {
        let file = DiffParser.added(path: "n.txt", contents: "a\nb\n")
        #expect(file.path == "n.txt")
        #expect(file.change == .added)
        #expect(file.added == 2)
        #expect(file.removed == 0)
        #expect(hunks(file)[0].header == "@@ -0,0 +1,2 @@")
        #expect(hunks(file)[0].lines.map(\.text) == ["a", "b"])
        #expect(numbers(hunks(file)[0].lines) == [[nil, 1], [nil, 2]])

        #expect(DiffParser.added(path: "e.txt", contents: "").content == .hunks([]))
        #expect(DiffParser.added(path: "one.txt", contents: "a").added == 1)
        #expect(DiffParser.added(path: "crlf.txt", contents: "a\r\nb\r\n").added == 2)
    }

    @Test func testAddedOverTheLimitIsTooLarge() -> Void {
        let file = DiffParser.added(path: "n.txt", contents: "1\n2\n3\n4\n", maxLinesPerFile: 3)
        #expect(file.content == .tooLarge)
        #expect(file.added == 4)
    }

    @Test func testTextRendersTheDiffForCopying() -> Void {
        #expect(DiffParser.parse(Self.modified)[0].text == "@@ -1,3 +1,3 @@ func a()\n one\n-two\n+2\n three")
    }
}
