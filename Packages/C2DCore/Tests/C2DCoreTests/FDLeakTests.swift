import Foundation
import Testing
@testable import C2DCore

/// Every spawned process must give back its pipe fds; a leak once made every git call fail after days of uptime.
@Suite(.serialized) struct FDLeakTests {
    static func openFDs() -> Int { (0..<4096).filter { fcntl(Int32($0), F_GETFD) != -1 }.count }

    @Test func gitAndRunSyncDoNotLeakPipes() async throws {
        let repo = try #require(try await GitRepository.discover(path: FileManager.default.currentDirectoryPath))
        _ = try await repo.run(["rev-parse", "HEAD"], allowFailure: true)
        let before = Self.openFDs()
        for _ in 0..<30 {
            _ = try await repo.run(["rev-parse", "HEAD"], allowFailure: true)
            _ = AgentDiscovery.runSync("/usr/bin/true", [], timeout: 5)
        }
        // Unfixed this grew by ~120; other suites run in parallel and open their own pipes/PTYs, so allow slack.
        #expect(Self.openFDs() - before < 40)
    }
}
