import Foundation
import Testing
@testable import C2DCore

/// Deterministic checks: nothing here spawns a process.
@Suite struct PTYSessionConfigurationTests {
    private let env = ["PATH": "/usr/bin:/bin"]

    @Test func validConfigurationPasses() throws {
        try PTYSessionConfiguration(executable: "/bin/sh", environment: env, workingDirectory: "/tmp").validate()
    }

    @Test func missingExecutableIsRejected() {
        let c = PTYSessionConfiguration(executable: "/nonexistent/shell", environment: env, workingDirectory: "/tmp")
        #expect(throws: PTYError.invalidExecutable(path: "/nonexistent/shell")) { try c.validate() }
    }

    @Test func relativeExecutableIsRejected() {
        let c = PTYSessionConfiguration(executable: "sh", environment: env, workingDirectory: "/tmp")
        #expect(throws: PTYError.invalidExecutable(path: "sh")) { try c.validate() }
    }

    @Test func missingWorkingDirectoryIsRejected() {
        let c = PTYSessionConfiguration(executable: "/bin/sh", environment: env, workingDirectory: "/no/such/dir")
        #expect(throws: PTYError.invalidWorkingDirectory(path: "/no/such/dir")) { try c.validate() }
    }

    @Test func fileAsWorkingDirectoryIsRejected() {
        let c = PTYSessionConfiguration(executable: "/bin/sh", environment: env, workingDirectory: "/bin/sh")
        #expect(throws: PTYError.invalidWorkingDirectory(path: "/bin/sh")) { try c.validate() }
    }

    @Test func zeroSizeIsRejected() {
        let c = PTYSessionConfiguration(executable: "/bin/sh", environment: env, workingDirectory: "/tmp",
                                        initialSize: TerminalSize(rows: 0, columns: 80))
        #expect(throws: PTYError.invalidSize) { try c.validate() }
    }

    @Test func environmentKeyWithEqualsIsRejected() {
        let c = PTYSessionConfiguration(executable: "/bin/sh", environment: ["A=B": "x"], workingDirectory: "/tmp")
        #expect(throws: PTYError.invalidEnvironmentKey("A=B")) { try c.validate() }
    }

    @Test func loginShellIsAnAbsoluteExecutable() throws {
        let shell = try PTYSessionConfiguration.loginShell()
        #expect(shell.hasPrefix("/"))
        #expect(access(shell, X_OK) == 0)
    }

    @Test func inheritedEnvironmentSetsTERM() {
        #expect(PTYSessionConfiguration.inheritedEnvironment(term: "dumb")["TERM"] == "dumb")
    }

    @Test func missingLocaleGetsUTF8Lang() {
        let has: (String) -> Bool = { $0 == "tr_TR.UTF-8" }
        #expect(PTYSessionConfiguration.withUTF8Locale([:], localeID: "tr_TR", localeExists: has)["LANG"] == "tr_TR.UTF-8")
        #expect(PTYSessionConfiguration.withUTF8Locale([:], localeID: "en_TR", localeExists: has)["LANG"] == "en_US.UTF-8")
        #expect(PTYSessionConfiguration.withUTF8Locale(["LANG": "C"], localeID: "tr_TR", localeExists: has)["LANG"] == "C")
        #expect(PTYSessionConfiguration.withUTF8Locale(["LC_ALL": "C"], localeID: "tr_TR", localeExists: has)["LANG"] == nil)
    }

    @Test func inheritedEnvironmentDropsClaudeSessionMarkers() {
        setenv("CLAUDECODE", "1", 1); setenv("CLAUDE_CODE_CHILD_SESSION", "1", 1); setenv("CLAUDE_CONFIG_DIR", "/tmp/c2d-test", 1)
        defer { unsetenv("CLAUDECODE"); unsetenv("CLAUDE_CODE_CHILD_SESSION"); unsetenv("CLAUDE_CONFIG_DIR") }
        let env = PTYSessionConfiguration.inheritedEnvironment()
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["CLAUDE_CODE_CHILD_SESSION"] == nil)
        #expect(env["CLAUDE_CONFIG_DIR"] == "/tmp/c2d-test")
    }

    @Test func errorsCarryNoEnvironmentValues() {
        // The error type can only hold paths, keys and errno values by construction.
        let e: PTYError = .spawnFailed(errno: 13)
        #expect(String(describing: e) == "spawnFailed(errno: 13)")
    }
}
