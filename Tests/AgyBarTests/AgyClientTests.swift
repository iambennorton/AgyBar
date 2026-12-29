import Foundation
import XCTest
@testable import AgyBarCore

private actor MockCommandRunner: CommandRunning {
    struct Invocation: Sendable {
        let executablePath: String
        let arguments: [String]
        let environment: [String: String]
        let timeout: TimeInterval
    }

    private let handler: @Sendable (Invocation) async throws -> CommandResult
    private(set) var invocations: [Invocation] = []

    init(handler: @escaping @Sendable (Invocation) async throws -> CommandResult) {
        self.handler = handler
    }

    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> CommandResult {
        let invocation = Invocation(
            executablePath: executablePath,
            arguments: arguments,
            environment: environment,
            timeout: timeout
        )
        invocations.append(invocation)
        return try await handler(invocation)
    }

    func invocationCount() -> Int {
        invocations.count
    }

    func lastInvocation() -> Invocation? {
        invocations.last
    }
}

final class AgyClientTests: XCTestCase {
    private let sampleJSON = """
    {
      "status": "SUCCESS",
      "command": {
        "name": "usage",
        "data": {
          "groups": [
            {
              "name": "Gemini Models",
              "buckets": [
                { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.55, "reset_time": "2026-12-28T13:00:00Z" }
              ]
            }
          ]
        }
      }
    }
    """

    private func makeTempCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AgyBarTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("cache.json")
    }

    func testRefreshPassesDisableAutoUpdateEnvAndUsageArgs() async throws {
        let cacheURL = makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let json = self.sampleJSON
        let runner = MockCommandRunner { _ in
            CommandResult(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
        }

        let client = AgyClient(
            runner: runner,
            cacheURL: cacheURL,
            standardSearchPaths: ["/opt/homebrew/bin/agy"],
            isExecutable: { $0 == "/opt/homebrew/bin/agy" },
            shellWhichEnabled: false
        )

        let snapshot = try await client.refresh()
        XCTAssertEqual(snapshot.tightestRemainingPercent, 55)

        let invocation = await runner.lastInvocation()
        XCTAssertEqual(invocation?.executablePath, "/opt/homebrew/bin/agy")
        XCTAssertEqual(invocation?.arguments, ["usage", "--json"])
        XCTAssertEqual(invocation?.environment["AGY_CLI_DISABLE_AUTO_UPDATE"], "true")

        let cached = await client.loadCachedSnapshot()
        XCTAssertEqual(cached?.groups.count, 1)
        XCTAssertEqual(cached?.rawJSON, sampleJSON)
    }

    func testCustomBinaryPathOverrideAndInvalidPathError() async throws {
        let cacheURL = makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let json = self.sampleJSON
        let runner = MockCommandRunner { _ in
            CommandResult(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
        }

        let client = AgyClient(
            runner: runner,
            cacheURL: cacheURL,
            standardSearchPaths: ["/opt/homebrew/bin/agy"],
            isExecutable: { $0 == "/opt/homebrew/bin/agy" || $0 == "/custom/agy" },
            shellWhichEnabled: false
        )

        await client.setCustomBinaryPath("/custom/agy")
        let resolved = try await client.resolveBinaryPath()
        XCTAssertEqual(resolved, "/custom/agy")

        await client.setCustomBinaryPath("/does/not/exist/agy")
        do {
            _ = try await client.resolveBinaryPath()
            XCTFail("Expected binaryNotFound error")
        } catch let error as AgyClientError {
            XCTAssertEqual(error, .binaryNotFound(searchedPaths: ["/does/not/exist/agy"]))
        }
    }

    func testCacheRoundTrip() async throws {
        let cacheURL = makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let runner = MockCommandRunner { _ in
            CommandResult(exitCode: 0, stdout: Data(), stderr: Data())
        }
        let client = AgyClient(runner: runner, cacheURL: cacheURL, shellWhichEnabled: false)

        let expected = try UsageParser.parse(
            data: Data(sampleJSON.utf8),
            fetchedAt: ISO8601DateFormatter().date(from: "2026-12-28T10:00:00Z")!
        )
        try await client.saveCachedSnapshot(expected)

        let loaded = await client.loadCachedSnapshot()
        XCTAssertEqual(loaded, expected)
    }

    func testCapturesLastRawOutputOnNonZeroExitAndParseFailure() async throws {
        let cacheURL = makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let failingRunner = MockCommandRunner { _ in
            CommandResult(exitCode: 2, stdout: Data(), stderr: Data("authentication required".utf8))
        }
        let failingClient = AgyClient(
            runner: failingRunner,
            cacheURL: cacheURL,
            standardSearchPaths: ["/usr/local/bin/agy"],
            isExecutable: { $0 == "/usr/local/bin/agy" },
            shellWhichEnabled: false
        )

        do {
            _ = try await failingClient.refresh()
            XCTFail("Expected nonZeroExit error")
        } catch let error as AgyClientError {
            XCTAssertEqual(error, .nonZeroExit(code: 2, rawOutput: "authentication required"))
        }
        let failRaw = await failingClient.lastRawOutput
        XCTAssertEqual(failRaw, "authentication required")

        let malformedRunner = MockCommandRunner { _ in
            CommandResult(exitCode: 0, stdout: Data("{not json".utf8), stderr: Data())
        }
        let malformedClient = AgyClient(
            runner: malformedRunner,
            cacheURL: cacheURL,
            standardSearchPaths: ["/usr/local/bin/agy"],
            isExecutable: { $0 == "/usr/local/bin/agy" },
            shellWhichEnabled: false
        )

        do {
            _ = try await malformedClient.refresh()
            XCTFail("Expected parseFailed error")
        } catch let error as AgyClientError {
            if case .parseFailed(_, let rawOutput) = error {
                XCTAssertEqual(rawOutput, "{not json")
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
        let malformedRaw = await malformedClient.lastRawOutput
        XCTAssertEqual(malformedRaw, "{not json")
    }

    func testConcurrentRefreshesCoalesceToSingleSubprocessCall() async throws {
        let cacheURL = makeTempCacheURL()
        defer { try? FileManager.default.removeItem(at: cacheURL.deletingLastPathComponent()) }

        let json = self.sampleJSON
        let runner = MockCommandRunner { _ in
            try await Task.sleep(nanoseconds: 150_000_000)
            return CommandResult(exitCode: 0, stdout: Data(json.utf8), stderr: Data())
        }

        let client = AgyClient(
            runner: runner,
            cacheURL: cacheURL,
            standardSearchPaths: ["/opt/homebrew/bin/agy"],
            isExecutable: { $0 == "/opt/homebrew/bin/agy" },
            shellWhichEnabled: false
        )

        async let first = client.refresh()
        async let second = client.refresh()
        let (snap1, snap2) = try await (first, second)

        XCTAssertEqual(snap1, snap2)
        let count = await runner.invocationCount()
        XCTAssertEqual(count, 1)
    }
}
