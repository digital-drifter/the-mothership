import Testing
import MothershipCore

struct GitLocatorTests {
    @Test func testPrefersHomebrewGit() -> Void {
        let found = GitLocator.find(environmentPath: "/x/bin", fileExists: { _ in true }, developerToolsInstalled: { true })
        #expect(found == "/opt/homebrew/bin/git")
    }

    @Test func testFindsGitOnThePath() -> Void {
        let found = GitLocator.find(
            environmentPath: "/y/bin:/x/bin", fileExists: { $0 == "/x/bin/git" }, developerToolsInstalled: { false })
        #expect(found == "/x/bin/git")
    }

    @Test func testUsesTheSystemGitWhenDeveloperToolsAreInstalled() -> Void {
        let found = GitLocator.find(
            environmentPath: nil, fileExists: { $0 == "/usr/bin/git" }, developerToolsInstalled: { true })
        #expect(found == "/usr/bin/git")
    }

    @Test func testNeverReturnsTheSystemStubWithoutDeveloperTools() -> Void {
        let found = GitLocator.find(
            environmentPath: "/usr/bin:/bin", fileExists: { $0 == "/usr/bin/git" }, developerToolsInstalled: { false })
        #expect(found == nil)
    }
}
