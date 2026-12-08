import Foundation
import Testing
@testable import ParloKit

struct WorkspaceTests {
    let root: URL
    let workspace: WorkspaceFileSystem

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        workspace = WorkspaceFileSystem(root: root)
    }

    @Test func refusesPathsOutsideTheWorkspace() throws {
        #expect(throws: WorkspaceError.outside("../secret")) { try workspace.url(for: "../secret") }
        #expect(throws: WorkspaceError.outside("a/../../x")) { try workspace.url(for: "a/../../x") }
        #expect(try workspace.url(for: "/notes/a.txt").path.hasSuffix("/notes/a.txt"))
        #expect(try workspace.url(for: "a/./b/../c.txt").lastPathComponent == "c.txt")
    }

    @Test func refusesLinksThatLeadOutside() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        #expect(throws: WorkspaceError.outside("link/x.txt")) { try workspace.write("link/x.txt", content: "no") }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("x.txt").path))
    }

    @Test func writesReadsAndLists() throws {
        try workspace.write("docs/plan.md", content: "one\ntwo\nthree")
        try workspace.write("a.txt", content: "hi")
        #expect(try workspace.readText("docs/plan.md") == "one\ntwo\nthree")
        #expect(try workspace.read("docs/plan.md", offset: 2, limit: 1) == "two\n[Lines 2–2 of 3. Pass offset to read more.]")
        #expect(try workspace.list() == "docs/\na.txt (2 B)")
        #expect(try workspace.list(depth: 2) == "docs/\n  plan.md (13 B)\na.txt (2 B)")
        #expect(throws: WorkspaceError.notFound("missing.txt")) { try workspace.readText("missing.txt") }
        #expect(throws: WorkspaceError.isFolder("docs")) { try workspace.readText("docs") }
    }

    @Test func refusesBinaryFiles() throws {
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: root.appendingPathComponent("blob.bin"))
        #expect(throws: WorkspaceError.notText("blob.bin")) { try workspace.readText("blob.bin") }
    }

    @Test func editsUniqueText() throws {
        try workspace.write("code.js", content: "let a = 1;\nlet b = 1;\n")
        #expect(throws: WorkspaceError.ambiguous("code.js", 2)) { try workspace.edit("code.js", replacing: "= 1", with: "= 2") }
        #expect(throws: WorkspaceError.textNotFound("code.js")) { try workspace.edit("code.js", replacing: "let c", with: "") }
        try workspace.edit("code.js", replacing: "let b = 1", with: "let b = 3")
        #expect(try workspace.readText("code.js") == "let a = 1;\nlet b = 3;\n")
        try workspace.edit("code.js", replacing: "let", with: "const", replaceAll: true)
        #expect(try workspace.readText("code.js") == "const a = 1;\nconst b = 3;\n")
    }

    @Test func globsAndGreps() throws {
        try workspace.write("README.md", content: "Parlo workspace\nTODO: tests")
        try workspace.write("src/app.js", content: "// TODO: fix\nconsole.log(1)")
        try workspace.write("src/lib/util.ts", content: "export const todo = 1")
        #expect(try workspace.glob("*.md") == ["README.md"])
        #expect(try workspace.glob("src/**/*.{js,ts}") == ["src/app.js", "src/lib/util.ts"])
        #expect(try workspace.glob("src/*.js") == ["src/app.js"])
        #expect(try workspace.glob("**/util.ts") == ["src/lib/util.ts"])
        #expect(try workspace.grep("TODO") == "README.md:2: TODO: tests\nsrc/app.js:1: // TODO: fix")
        #expect(try workspace.grep("todo", in: "src", include: "*.ts", ignoreCase: true) == "src/lib/util.ts:1: export const todo = 1")
        #expect(try workspace.grep("nothing") == "No matches.")
        #expect(throws: WorkspaceError.invalidPattern("(")) { try workspace.grep("(") }
    }

    @Test func movesAndDeletes() throws {
        try workspace.write("a.txt", content: "x")
        try workspace.move("a.txt", to: "old/a.txt")
        #expect(try workspace.readText("old/a.txt") == "x")
        try workspace.write("b.txt", content: "y")
        #expect(throws: WorkspaceError.exists("old/a.txt")) { try workspace.move("b.txt", to: "old/a.txt") }
        try workspace.delete("old")
        #expect(try workspace.glob("**/*") == ["b.txt"])
        #expect(throws: WorkspaceError.outside("/")) { try workspace.delete("/") }
    }
}

struct JavaScriptRunnerTests {
    @Test func capturesConsoleAndValue() async throws {
        let result = try await JavaScriptRunner.run("console.log('sum', 1 + 2, {a: [1]}); [1, 2].map(x => x * 2)")
        #expect(result.output == "sum 3 {\"a\":[1]}")
        #expect(result.value == "[2,4]")
        #expect(result.error == nil)
    }

    @Test func reportsThrownErrors() async throws {
        let result = try await JavaScriptRunner.run("console.log('before'); throw new TypeError('bad input')")
        #expect(result.output == "before")
        #expect(result.error == "TypeError: bad input")
    }

    @Test func waitsForPromisesAndTimers() async throws {
        let result = try await JavaScriptRunner.run("""
            setTimeout(() => console.log('late'), 50);
            setTimeout(() => console.log('early'), 10);
            new Promise(resolve => setTimeout(() => resolve(42), 20))
            """)
        #expect(result.output == "early\nlate")
        #expect(result.value == "42")
    }

    @Test func readsAndWritesWorkspaceFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("js-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = WorkspaceFileSystem(root: root)
        try workspace.write("data.json", content: #"{"n": 20}"#)
        let result = try await JavaScriptRunner.run("""
            const data = JSON.parse(workspace.readFile('data.json'));
            workspace.writeFile('out/result.txt', String(data.n * 2));
            workspace.listFiles('')
            """, workspace: workspace)
        #expect(result.error == nil)
        #expect(result.value == #"["data.json","out/"]"#)
        #expect(try workspace.readText("out/result.txt") == "40")

        let escape = try await JavaScriptRunner.run("workspace.readFile('../../etc/hosts')", workspace: workspace)
        #expect(escape.error?.contains("outside the workspace") == true)
    }

    @Test func givesUpOnEndlessScripts() async {
        await #expect(throws: JavaScriptError.self) {
            try await JavaScriptRunner.run("while (true) {}", timeout: .seconds(1))
        }
    }
}
