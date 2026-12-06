import Darwin
import Foundation

public enum MoleRunnerError: Error, LocalizedError, Sendable {
    case binaryNotFound
    case blockedUnsafeArguments([String])
    case blockedForBundledRuntime
    case launchFailed(String)
    case nonZeroExit(code: Int32, stderr: String, stdout: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到可用的 Mole 运行时（内置运行时缺失且未检测到系统 mo），请重新安装 MoleGUI 或执行 brew install mole"
        case .blockedUnsafeArguments(let args):
            return "安全拦截：禁止对外部卷或受保护目标执行危险参数（\(args.joined(separator: " "))）"
        case .blockedForBundledRuntime:
            return "内置的 Mole 随 MoleGUI 一起更新，请升级 MoleGUI"
        case .launchFailed(let msg):
            return "启动 Mole 进程失败：\(msg)"
        case .nonZeroExit(let code, let stderr, _):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? "Mole 命令退出码异常（\(code)）" : "Mole 命令失败（\(code)）：\(detail)"
        case .cancelled:
            return "操作已取消"
        }
    }
}

public struct MoleCommandResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var combinedOutput: String {
        if stderr.isEmpty { return stdout }
        if stdout.isEmpty { return stderr }
        return stdout + "\n" + stderr
    }

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol MoleRunning: Sendable {
    func binaryPath() -> String?
    func resolution() -> MoleRuntimeResolution?
    func run(
        arguments: [String],
        onOutput: (@Sendable (String) -> Void)?
    ) async throws -> MoleCommandResult
}

public extension MoleRunning {
    func resolution() -> MoleRuntimeResolution? {
        binaryPath().map { MoleRuntimeResolution(path: $0, source: .system, fellBackFrom: nil) }
    }

    func run(arguments: [String]) async throws -> MoleCommandResult {
        try await run(arguments: arguments, onOutput: nil)
    }
}

// MARK: - Process Group Registry (Guarantees zero orphaned Mole child trees on cancel/quit/SIGTERM)

public final class MoleProcessRegistry: @unchecked Sendable {
    public static let shared = MoleProcessRegistry()

    private let lock = NSLock()
    private var activePGIDs: Set<pid_t> = []
    private var signalSources: [DispatchSourceSignal] = []
    private var installedSignals = false

    private init() {}

    public func register(pgid: pid_t) {
        guard pgid > 0 else { return }
        lock.withLock {
            _ = activePGIDs.insert(pgid)
        }
    }

    public func unregister(pgid: pid_t) {
        guard pgid > 0 else { return }
        lock.withLock {
            _ = activePGIDs.remove(pgid)
        }
    }

    public var activeCount: Int {
        lock.withLock { activePGIDs.count }
    }

    /// Terminates a single child process group (SIGTERM immediately, escalating to SIGKILL after `graceMs`).
    public func terminateProcessGroup(_ pgid: pid_t, graceMs: UInt32 = 250) {
        guard pgid > 0 else { return }
        // Send SIGTERM to the entire process group (-pgid)
        _ = Darwin.kill(-pgid, SIGTERM)
        _ = Darwin.kill(pgid, SIGTERM)

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(Int(graceMs))) { [weak self] in
            let stillTracked = self?.lock.withLock { self?.activePGIDs.contains(pgid) ?? false } ?? false
            // Even if the top PID already exited, grandchildren in the process group may remain alive.
            if stillTracked || Darwin.kill(-pgid, 0) == 0 {
                _ = Darwin.kill(-pgid, SIGKILL)
                _ = Darwin.kill(pgid, SIGKILL)
            }
        }
    }

    /// Synchronously kills all active child process groups (used on app quit, SIGTERM, SIGINT, atexit).
    public func terminateAllSynchronously() {
        let pgids = lock.withLock { Array(activePGIDs) }
        guard !pgids.isEmpty else { return }

        for pgid in pgids {
            _ = Darwin.kill(-pgid, SIGTERM)
            _ = Darwin.kill(pgid, SIGTERM)
        }

        // Brief grace period (120ms) for clean shell trap exit, then SIGKILL any surviving descendants.
        usleep(120_000)

        for pgid in pgids {
            if Darwin.kill(-pgid, 0) == 0 || Darwin.kill(pgid, 0) == 0 {
                _ = Darwin.kill(-pgid, SIGKILL)
                _ = Darwin.kill(pgid, SIGKILL)
            }
            unregister(pgid: pgid)
        }
    }

    /// Installs process-wide SIGTERM/SIGINT/atexit handlers so quitting or `pkill MoleGUI`
    /// never leaves orphaned `mo` / `clean.sh` / `analyze-go` child processes behind.
    public func installTerminationHandlers() {
        lock.withLock {
            guard !installedSignals else { return }
            installedSignals = true

            atexit {
                MoleProcessRegistry.shared.terminateAllSynchronously()
            }

            for sig in [SIGTERM, SIGINT] {
                signal(sig, SIG_IGN)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.global(qos: .userInteractive))
                src.setEventHandler {
                    MoleProcessRegistry.shared.terminateAllSynchronously()
                    Darwin._exit(128 + sig)
                }
                src.resume()
                signalSources.append(src)
            }
        }
    }
}

// MARK: - Isolated Process-Group Subprocess Execution (via posix_spawn + POSIX_SPAWN_SETPGROUP)

private final class LockedOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func appendStdout(_ data: Data) {
        lock.withLock { stdoutData.append(data) }
    }

    func appendStderr(_ data: Data) {
        lock.withLock { stderrData.append(data) }
    }

    func snapshot() -> (stdout: String, stderr: String) {
        lock.withLock {
            (String(decoding: stdoutData, as: UTF8.self), String(decoding: stderrData, as: UTF8.self))
        }
    }
}

private final class SpawnedProcessState: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var didCancel = false

    func setPID(_ pid: pid_t) {
        let shouldKill: Bool = lock.withLock {
            self.pid = pid
            return didCancel
        }
        MoleProcessRegistry.shared.register(pgid: pid)
        if shouldKill {
            MoleProcessRegistry.shared.terminateProcessGroup(pid)
        }
    }

    func cancel() {
        let currentPID: pid_t = lock.withLock {
            didCancel = true
            return pid
        }
        if currentPID > 0 {
            MoleProcessRegistry.shared.terminateProcessGroup(currentPID)
        }
    }

    var isCancelled: Bool {
        lock.withLock { didCancel }
    }
}

/// Spawns an executable in its own process group (`POSIX_SPAWN_SETPGROUP`, `pgroup = 0`)
/// so cancellation or exit terminates the entire descendant process tree reliably.
public enum ProcessGroupExecutor {
    public static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async throws -> MoleCommandResult {
        let state = SpawnedProcessState()
        let buffer = LockedOutputBuffer()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Create pipes for stdout and stderr
                var outPipe: [Int32] = [0, 0]
                var errPipe: [Int32] = [0, 0]
                guard pipe(&outPipe) == 0 else {
                    continuation.resume(throwing: MoleRunnerError.launchFailed("创建 stdout 管道失败"))
                    return
                }
                guard pipe(&errPipe) == 0 else {
                    close(outPipe[0]); close(outPipe[1])
                    continuation.resume(throwing: MoleRunnerError.launchFailed("创建 stderr 管道失败"))
                    return
                }

                // Prevent pipe FDs from leaking into unrelated execs
                _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
                _ = fcntl(outPipe[1], F_SETFD, FD_CLOEXEC)
                _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)
                _ = fcntl(errPipe[1], F_SETFD, FD_CLOEXEC)

                let devNullFD = open("/dev/null", O_RDONLY)

                var fileActions: posix_spawn_file_actions_t?
                posix_spawn_file_actions_init(&fileActions)
                if devNullFD >= 0 {
                    posix_spawn_file_actions_adddup2(&fileActions, devNullFD, STDIN_FILENO)
                }
                posix_spawn_file_actions_adddup2(&fileActions, outPipe[1], STDOUT_FILENO)
                posix_spawn_file_actions_adddup2(&fileActions, errPipe[1], STDERR_FILENO)
                posix_spawn_file_actions_addclose(&fileActions, outPipe[0])
                posix_spawn_file_actions_addclose(&fileActions, outPipe[1])
                posix_spawn_file_actions_addclose(&fileActions, errPipe[0])
                posix_spawn_file_actions_addclose(&fileActions, errPipe[1])
                if devNullFD >= 0 {
                    posix_spawn_file_actions_addclose(&fileActions, devNullFD)
                }

                var attr: posix_spawnattr_t?
                posix_spawnattr_init(&attr)
                // Critical: create a new process group with pgid == child pid so kill(-pid, ...) cleans all children!
                var flags = Int16(POSIX_SPAWN_SETPGROUP)
                #if os(macOS)
                flags |= Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
                #endif
                posix_spawnattr_setflags(&attr, flags)
                posix_spawnattr_setpgroup(&attr, 0)

                let argvStrings = [executablePath] + arguments
                let envStrings = environment.map { "\($0.key)=\($0.value)" }
                var cArgv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) } + [nil]
                var cEnvp: [UnsafeMutablePointer<CChar>?] = envStrings.map { strdup($0) } + [nil]

                var childPID: pid_t = 0
                let spawnStatus = posix_spawn(&childPID, executablePath, &fileActions, &attr, &cArgv, &cEnvp)

                // Clean up spawn metadata & parent-side write ends
                for ptr in cArgv { free(ptr) }
                for ptr in cEnvp { free(ptr) }
                posix_spawn_file_actions_destroy(&fileActions)
                posix_spawnattr_destroy(&attr)
                if devNullFD >= 0 { close(devNullFD) }
                close(outPipe[1])
                close(errPipe[1])

                guard spawnStatus == 0, childPID > 0 else {
                    close(outPipe[0])
                    close(errPipe[0])
                    let msg = String(cString: strerror(spawnStatus))
                    continuation.resume(throwing: MoleRunnerError.launchFailed(msg))
                    return
                }

                let spawnedPID = childPID
                state.setPID(spawnedPID)

                let outReadFD = outPipe[0]
                let errReadFD = errPipe[0]
                let ioGroup = DispatchGroup()

                func startReader(fd: Int32, isStderr: Bool) {
                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        var chunkBuf = [UInt8](repeating: 0, count: 4096)
                        while true {
                            let n = Darwin.read(fd, &chunkBuf, chunkBuf.count)
                            if n > 0 {
                                let data = Data(chunkBuf[0..<n])
                                if isStderr {
                                    buffer.appendStderr(data)
                                } else {
                                    buffer.appendStdout(data)
                                }
                                if let onOutput, !state.isCancelled {
                                    let text = String(decoding: data, as: UTF8.self)
                                    if !text.isEmpty {
                                        onOutput(ANSIStripper.clean(text))
                                    }
                                }
                            } else if n == 0 {
                                break
                            } else {
                                if errno == EINTR { continue }
                                break
                            }
                        }
                        close(fd)
                        ioGroup.leave()
                    }
                }

                startReader(fd: outReadFD, isStderr: false)
                startReader(fd: errReadFD, isStderr: true)

                // Reap the process on a dedicated background queue and ensure process group cleanup on exit
                DispatchQueue.global(qos: .userInitiated).async {
                    var status: Int32 = 0
                    while true {
                        let waited = waitpid(spawnedPID, &status, 0)
                        if waited == -1 && errno == EINTR { continue }
                        break
                    }

                    // Ensure any lingering background grandchildren in this process group are terminated too
                    if state.isCancelled || Darwin.kill(-spawnedPID, 0) == 0 {
                        _ = Darwin.kill(-spawnedPID, SIGTERM)
                        usleep(50_000)
                        if Darwin.kill(-spawnedPID, 0) == 0 {
                            _ = Darwin.kill(-spawnedPID, SIGKILL)
                        }
                    }
                    MoleProcessRegistry.shared.unregister(pgid: spawnedPID)

                    // Wait for stdout/stderr readers to drain remaining pipe data
                    ioGroup.wait()

                    let snap = buffer.snapshot()
                    if state.isCancelled {
                        continuation.resume(throwing: MoleRunnerError.cancelled)
                    } else {
                        let exitCode: Int32
                        if (status & 0x7f) == 0 {
                            exitCode = (status >> 8) & 0xff
                        } else {
                            exitCode = 128 + (status & 0x7f)
                        }
                        continuation.resume(
                            returning: MoleCommandResult(
                                exitCode: exitCode,
                                stdout: snap.stdout,
                                stderr: snap.stderr
                            )
                        )
                    }
                }
            }
        } onCancel: {
            state.cancel()
        }
    }
}

// MARK: - LiveMoleRunner

public final class LiveMoleRunner: MoleRunning, @unchecked Sendable {
    /// Subcommands refused when running against the bundled Mole copy.
    public static let blockedBundledSubcommands: Set<String> = ["update", "remove", "touchid"]

    private let lock = NSLock()
    private var preference: MoleRuntimePreference
    private var customBinaryPath: String?
    private var bundledDirectory: URL?
    private var disableSystemRuntime: Bool
    private let systemCandidates: [String]?
    private let pathEnv: String?

    public init(
        preference: MoleRuntimePreference = .automatic,
        customBinaryPath: String? = nil,
        bundledDirectory: URL? = nil,
        disableSystemRuntime: Bool = false,
        systemCandidates: [String]? = nil,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"]
    ) {
        self.preference = preference
        self.customBinaryPath = customBinaryPath
        self.bundledDirectory = bundledDirectory
        self.disableSystemRuntime = disableSystemRuntime
        self.systemCandidates = systemCandidates
        self.pathEnv = pathEnv
    }

    public func setPreference(_ preference: MoleRuntimePreference) {
        lock.withLock {
            self.preference = preference
        }
    }

    public func setCustomBinaryPath(_ path: String?) {
        lock.withLock {
            customBinaryPath = path
        }
    }

    public func setBundledDirectory(_ directory: URL?) {
        lock.withLock {
            bundledDirectory = directory
        }
    }

    public func setDisableSystemRuntime(_ disabled: Bool) {
        lock.withLock {
            disableSystemRuntime = disabled
        }
    }

    public func resolution() -> MoleRuntimeResolution? {
        let snapshot = lock.withLock {
            (preference, customBinaryPath, bundledDirectory, disableSystemRuntime, systemCandidates, pathEnv)
        }
        return MoleBinaryLocator.resolve(
            preference: snapshot.0,
            customPath: snapshot.1,
            bundledDirectory: snapshot.2,
            systemCandidates: snapshot.4,
            pathEnv: snapshot.5,
            disableSystem: snapshot.3
        )
    }

    public func binaryPath() -> String? {
        resolution()?.path
    }

    /// Returns true if the first non-option subcommand is forbidden for the bundled runtime (`update`, `remove`, `touchid`).
    public static func isBlockedForBundledRuntime(_ arguments: [String]) -> Bool {
        for arg in arguments {
            let trimmed = arg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed == "--" { continue }
            if trimmed.hasPrefix("-") { continue }
            return blockedBundledSubcommands.contains(trimmed.lowercased())
        }
        return false
    }

    /// Parses the version string from `mo --version` stdout.
    public static func parseVersionOutput(_ stdout: String) -> String? {
        let cleaned = ANSIStripper.clean(stdout)
        let lines = cleaned.components(separatedBy: .newlines)
        if let line = lines.first(where: { $0.localizedCaseInsensitiveContains("Mole version") }) {
            let range = line.range(of: "Mole version", options: .caseInsensitive)
            let suffix = range.map { String(line[$0.upperBound...]) } ?? line
            let version = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !version.isEmpty {
                return version
            }
        }
        let firstLine = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })
        return firstLine
    }

    /// Runs `<executablePath> --version` in a clean environment and returns the parsed version string.
    public static func probeVersion(
        executablePath: String,
        disableSystemPATH: Bool = false
    ) async -> String? {
        guard MoleBinaryLocator.isExecutableFile(atPath: executablePath) else {
            return nil
        }
        let env = buildChildEnvironment(disableSystemPATH: disableSystemPATH)
        do {
            let result = try await ProcessGroupExecutor.run(
                executablePath: executablePath,
                arguments: ["--version"],
                environment: env,
                onOutput: nil
            )
            guard result.exitCode == 0 else { return nil }
            return parseVersionOutput(result.stdout)
        } catch {
            return nil
        }
    }

    private static func buildChildEnvironment(disableSystemPATH: Bool) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if disableSystemPATH {
            env["PATH"] = MoleBinaryLocator.sanitizedSystemlessPATH
        } else {
            let currentPATH = env["PATH"] ?? ""
            env["PATH"] = MoleBinaryLocator.defaultSearchPATH + (currentPATH.isEmpty ? "" : ":\(currentPATH)")
        }
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        env["CLICOLOR"] = "0"
        return env
    }

    public func run(
        arguments: [String],
        onOutput: (@Sendable (String) -> Void)?
    ) async throws -> MoleCommandResult {
        guard PathSafety.validateArguments(arguments) else {
            throw MoleRunnerError.blockedUnsafeArguments(arguments)
        }
        guard let resolved = resolution() else {
            throw MoleRunnerError.binaryNotFound
        }
        if resolved.source == .bundled && Self.isBlockedForBundledRuntime(arguments) {
            throw MoleRunnerError.blockedForBundledRuntime
        }

        let noSystem = lock.withLock { disableSystemRuntime }
        let env = Self.buildChildEnvironment(disableSystemPATH: noSystem)

        return try await ProcessGroupExecutor.run(
            executablePath: resolved.path,
            arguments: arguments,
            environment: env,
            onOutput: onOutput
        )
    }
}
