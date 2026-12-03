import Foundation

public struct CommandResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String

    public var succeeded: Bool { status == 0 }

    /// ford's own error text, falling back to the exit status when stderr is empty.
    public var failureMessage: String {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "ford exited with status \(status)" : text
    }
}

public struct CLIError: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Runs the `ford` executable with argument arrays. No shell is involved.
public struct FordCLI: Sendable {
    public let executable: URL
    /// Environment for ford; `nil` inherits the app's environment. Tests use this to isolate state directories.
    public let environment: [String: String]?

    public init(executable: URL, environment: [String: String]? = nil) {
        self.executable = executable
        self.environment = environment
    }

    /// Finds ford: the copy bundled with the app, then `FORD_BIN`, then common installation directories.
    /// GUI apps do not inherit the login shell's PATH, so the directories are listed explicitly.
    public static func locate(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment)
        -> FordCLI?
    {
        var candidates: [URL] = []
        if let bundled = bundle.url(forAuxiliaryExecutable: "ford") { candidates.append(bundled) }
        if let path = environment["FORD_BIN"], path.hasPrefix("/") { candidates.append(URL(fileURLWithPath: path)) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        candidates += [
            home.appending(path: ".local/bin/ford"),
            home.appending(path: ".cargo/bin/ford"),
            URL(fileURLWithPath: "/opt/homebrew/bin/ford"),
            URL(fileURLWithPath: "/usr/local/bin/ford"),
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map { FordCLI(executable: $0) }
    }

    public func list() async throws -> [Session] {
        let result = try await run(["list", "--all", "--json"], timeout: 15)
        guard result.succeeded else { throw CLIError(result.failureMessage) }
        return try Session.decodeList(Data(result.stdout.utf8))
    }

    public func open(_ rule: Rule) async throws -> CommandResult {
        try await run(rule.openArguments, timeout: 60)
    }

    /// Closes by full session ID; ford waits for confirmed SSH exit and reaping.
    public func close(id: String) async throws -> CommandResult {
        try await run(["close", id], timeout: 30)
    }

    public func logs(id: String, lines: Int = 200) async throws -> CommandResult {
        try await run(["logs", id, "--lines", "\(lines)"], timeout: 15)
    }

    public func version() async throws -> String {
        try await run(["--version"], timeout: 10).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs ford and collects its output. On timeout only this ford CLI process is terminated; sessions belong to
    /// their own supervisors and are not touched.
    public func run(_ arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        try await Subprocess.run(executable, arguments, environment: environment, timeout: timeout)
    }
}

/// Runs an executable with an argument array and collects its output. No shell is involved.
public enum Subprocess {
    /// On timeout only this process is terminated, and the outcome is reported as unknown.
    public static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]? = nil, timeout: TimeInterval
    ) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try runBlocking(executable, arguments, environment: environment, timeout: timeout)
                })
            }
        }
    }

    private static func runBlocking(
        _ executable: URL, _ arguments: [String], environment: [String: String]?, timeout: TimeInterval
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()

        // Drain both pipes concurrently so a full pipe cannot stall the process.
        let group = DispatchGroup()
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()
        DispatchQueue.global().async(group: group) { outData = out.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: group) { errData = err.fileHandleForReading.readDataToEndOfFile() }

        let command = ([executable.lastPathComponent] + arguments).joined(separator: " ")
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            exited.wait()
            throw CLIError("\(command) did not finish within \(Int(timeout)) seconds; the outcome is unknown.")
        }
        // The process has exited; its output pipes close unless a descendant kept them open.
        if group.wait(timeout: .now() + 5) == .timedOut {
            throw CLIError("\(command) exited with status \(process.terminationStatus) but its output stayed open.")
        }
        return CommandResult(
            status: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
