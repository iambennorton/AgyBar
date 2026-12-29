import Darwin
import Foundation

/// Captured result from executing an external CLI command.
public struct CommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }

    /// Returns pure stdout when stderr is empty so valid JSON can be copied cleanly.
    public var combinedRawOutput: String {
        let out = stdoutString.trimmingCharacters(in: .newlines)
        let err = stderrString.trimmingCharacters(in: .newlines)
        switch (out.isEmpty, err.isEmpty) {
        case (false, true):
            return out
        case (true, false):
            return err
        case (false, false):
            return "\(out)\n--- stderr ---\n\(err)"
        case (true, true):
            return ""
        }
    }
}

/// Abstraction over process execution for unit testing.
public protocol CommandRunning: Sendable {
    func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> CommandResult
}

/// Errors returned by `AgyClient`.
public enum AgyClientError: Error, LocalizedError, Equatable, Sendable {
    case binaryNotFound(searchedPaths: [String])
    case timedOut(seconds: TimeInterval, rawOutput: String?)
    case nonZeroExit(code: Int32, rawOutput: String)
    case parseFailed(reason: String, rawOutput: String)
    case processLaunchFailed(reason: String)

    public var rawOutput: String? {
        switch self {
        case .binaryNotFound, .processLaunchFailed:
            return nil
        case .timedOut(_, let rawOutput):
            return rawOutput
        case .nonZeroExit(_, let rawOutput):
            return rawOutput
        case .parseFailed(_, let rawOutput):
            return rawOutput
        }
    }

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(let paths):
            let joined = paths.joined(separator: ", ")
            return "Could not find the 'agy' CLI binary. Searched: \(joined)."
        case .timedOut(let seconds, _):
            return "Timed out waiting for 'agy usage --json' after \(Int(seconds.rounded()))s."
        case .nonZeroExit(let code, let rawOutput):
            let snippet = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if snippet.isEmpty {
                return "'agy usage --json' exited with status \(code)."
            }
            return "'agy usage --json' exited with status \(code): \(String(snippet.prefix(160)))"
        case .parseFailed(let reason, _):
            return "Failed to parse 'agy usage --json' output: \(reason)"
        case .processLaunchFailed(let reason):
            return "Failed to launch 'agy': \(reason)"
        }
    }
}

/// Real subprocess runner using `Foundation.Process` with continuous pipe draining and timeout enforcement.
public struct SystemProcessRunner: CommandRunning {
    public init() {}

    public func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval
    ) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments
            process.environment = environment
            process.standardInput = FileHandle.nullDevice

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let stdoutBuffer = LockedDataBuffer()
            let stderrBuffer = LockedDataBuffer()
            let resumeOnce = ResumeOnce<CommandResult>(continuation: continuation)

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stdoutBuffer.append(chunk)
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    stderrBuffer.append(chunk)
                }
            }

            let timeoutWorkItem = DispatchWorkItem {
                guard resumeOnce.markResumed() else { return }

                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let pid = process.processIdentifier
                if process.isRunning {
                    process.terminate()
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                        if process.isRunning && pid > 0 {
                            Darwin.kill(pid, SIGKILL)
                        }
                    }
                }

                let partial = CommandResult(
                    exitCode: -1,
                    stdout: stdoutBuffer.snapshot(),
                    stderr: stderrBuffer.snapshot()
                ).combinedRawOutput
                resumeOnce.finish(
                    throwing: AgyClientError.timedOut(
                        seconds: timeout,
                        rawOutput: partial.isEmpty ? nil : partial
                    )
                )
            }

            process.terminationHandler = { terminatedProcess in
                timeoutWorkItem.cancel()
                guard resumeOnce.markResumed() else { return }

                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let trailingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                if !trailingOut.isEmpty {
                    stdoutBuffer.append(trailingOut)
                }
                let trailingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                if !trailingErr.isEmpty {
                    stderrBuffer.append(trailingErr)
                }

                let result = CommandResult(
                    exitCode: terminatedProcess.terminationStatus,
                    stdout: stdoutBuffer.snapshot(),
                    stderr: stderrBuffer.snapshot()
                )
                resumeOnce.finish(returning: result)
            }

            do {
                try process.run()
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + max(timeout, 0.1),
                    execute: timeoutWorkItem
                )
            } catch {
                timeoutWorkItem.cancel()
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                if resumeOnce.markResumed() {
                    resumeOnce.finish(
                        throwing: AgyClientError.processLaunchFailed(reason: error.localizedDescription)
                    )
                }
            }
        }
    }
}

private final class LockedDataBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        let copy = data
        lock.unlock()
        return copy
    }
}

private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var didClaim = false
    private let continuation: CheckedContinuation<Value, Error>

    init(continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    func markResumed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !didClaim else { return false }
        didClaim = true
        return true
    }

    func finish(returning value: Value) {
        continuation.resume(returning: value)
    }

    func finish(throwing error: Error) {
        continuation.resume(throwing: error)
    }
}

/// Actor serializing `agy usage --json` subprocess execution, PATH discovery, timeout, raw output capture, and disk caching.
public actor AgyClient {
    public static var defaultCacheURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("AgyBar", isDirectory: true)
            .appendingPathComponent("cache.json", isDirectory: false)
    }

    public static var defaultSearchPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
    }

    private let runner: any CommandRunning
    private let cacheURL: URL
    private let timeout: TimeInterval
    private let standardSearchPaths: [String]
    private let isExecutable: @Sendable (String) -> Bool
    private let shellWhichEnabled: Bool

    private var customBinaryPath: String?
    private var cachedShellWhichPath: String?
    private var didAttemptShellWhich = false
    private var inFlightRefresh: Task<UsageSnapshot, Error>?

    public private(set) var lastRawOutput: String?

    public var isRefreshing: Bool {
        inFlightRefresh != nil
    }

    public init(
        runner: any CommandRunning = SystemProcessRunner(),
        cacheURL: URL = AgyClient.defaultCacheURL,
        timeout: TimeInterval = 20.0,
        standardSearchPaths: [String] = AgyClient.defaultSearchPaths,
        isExecutable: @escaping @Sendable (String) -> Bool = {
            FileManager.default.isExecutableFile(atPath: $0)
        },
        shellWhichEnabled: Bool = true
    ) {
        self.runner = runner
        self.cacheURL = cacheURL
        self.timeout = timeout
        self.standardSearchPaths = standardSearchPaths
        self.isExecutable = isExecutable
        self.shellWhichEnabled = shellWhichEnabled
    }

    public func setCustomBinaryPath(_ path: String?) {
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        customBinaryPath = trimmed.isEmpty ? nil : trimmed
    }

    public func resolveBinaryPath() async throws -> String {
        if let customBinaryPath {
            let expanded = (customBinaryPath as NSString).expandingTildeInPath
            if isExecutable(expanded) {
                return expanded
            }
            throw AgyClientError.binaryNotFound(searchedPaths: [expanded])
        }

        for candidate in standardSearchPaths where isExecutable(candidate) {
            return candidate
        }

        if let cachedShellWhichPath, isExecutable(cachedShellWhichPath) {
            return cachedShellWhichPath
        }

        var searched = standardSearchPaths
        if shellWhichEnabled && !didAttemptShellWhich {
            didAttemptShellWhich = true
            let whichEnv = subprocessEnvironment(binaryPath: nil)
            if let result = try? await runner.run(
                executablePath: "/bin/zsh",
                arguments: ["-lc", "which agy"],
                environment: whichEnv,
                timeout: 5.0
            ), result.exitCode == 0 {
                let candidate = result.stdoutString
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { $0.hasPrefix("/") }
                if let candidate {
                    searched.append(candidate)
                    if isExecutable(candidate) {
                        cachedShellWhichPath = candidate
                        return candidate
                    }
                }
            }
        }

        throw AgyClientError.binaryNotFound(searchedPaths: searched)
    }

    public func loadCachedSnapshot() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(UsageSnapshot.self, from: data) else {
            return nil
        }
        if lastRawOutput == nil, let rawJSON = snapshot.rawJSON {
            lastRawOutput = rawJSON
        }
        return snapshot
    }

    public func saveCachedSnapshot(_ snapshot: UsageSnapshot) throws {
        let directory = cacheURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: cacheURL, options: [.atomic])
    }

    public func refresh(now: @escaping @Sendable () -> Date = { Date() }) async throws -> UsageSnapshot {
        if let existingTask = inFlightRefresh {
            return try await existingTask.value
        }

        let task = Task<UsageSnapshot, Error> {
            try await self.performRefresh(now: now)
        }
        inFlightRefresh = task
        defer { inFlightRefresh = nil }
        return try await task.value
    }

    private func performRefresh(now: @Sendable () -> Date) async throws -> UsageSnapshot {
        let binaryPath = try await resolveBinaryPath()
        let environment = subprocessEnvironment(binaryPath: binaryPath)

        let result: CommandResult
        do {
            result = try await runner.run(
                executablePath: binaryPath,
                arguments: ["usage", "--json"],
                environment: environment,
                timeout: timeout
            )
        } catch let error as AgyClientError {
            if let raw = error.rawOutput, !raw.isEmpty {
                lastRawOutput = raw
            }
            throw error
        }

        let rawOutput = result.combinedRawOutput
        lastRawOutput = rawOutput

        guard result.exitCode == 0 else {
            throw AgyClientError.nonZeroExit(code: result.exitCode, rawOutput: rawOutput)
        }

        let snapshot: UsageSnapshot
        do {
            snapshot = try UsageParser.parse(data: result.stdout, fetchedAt: now())
        } catch {
            throw AgyClientError.parseFailed(reason: error.localizedDescription, rawOutput: rawOutput)
        }

        try? saveCachedSnapshot(snapshot)
        return snapshot
    }

    private func subprocessEnvironment(binaryPath: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"

        var pathParts: [String] = []
        if let binaryPath {
            let dir = URL(fileURLWithPath: binaryPath).deletingLastPathComponent().path
            if !dir.isEmpty {
                pathParts.append(dir)
            }
        }
        for candidate in standardSearchPaths {
            let dir = URL(fileURLWithPath: candidate).deletingLastPathComponent().path
            if !dir.isEmpty && !pathParts.contains(dir) {
                pathParts.append(dir)
            }
        }
        if let existing = env["PATH"], !existing.isEmpty {
            for part in existing.split(separator: ":").map(String.init) where !pathParts.contains(part) {
                pathParts.append(part)
            }
        }
        env["PATH"] = pathParts.joined(separator: ":")
        return env
    }
}
