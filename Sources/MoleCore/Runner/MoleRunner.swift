import Foundation

public enum MoleRunnerError: Error, LocalizedError, Sendable {
    case binaryNotFound
    case blockedUnsafeArguments([String])
    case launchFailed(String)
    case nonZeroExit(code: Int32, stderr: String, stdout: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "未找到 Mole CLI（mo），请先通过 Homebrew 安装：brew install mole"
        case .blockedUnsafeArguments(let args):
            return "安全拦截：禁止对外部卷或受保护目标执行危险参数（\(args.joined(separator: " "))）"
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
    func run(
        arguments: [String],
        onOutput: (@Sendable (String) -> Void)?
    ) async throws -> MoleCommandResult
}

public extension MoleRunning {
    func run(arguments: [String]) async throws -> MoleCommandResult {
        try await run(arguments: arguments, onOutput: nil)
    }
}

/// Thread-safe accumulator used by Process readability handlers.
private final class LockedOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func appendStdout(_ data: Data) {
        lock.lock()
        stdoutData.append(data)
        lock.unlock()
    }

    func appendStderr(_ data: Data) {
        lock.lock()
        stderrData.append(data)
        lock.unlock()
    }

    func snapshot() -> (stdout: String, stderr: String) {
        lock.lock()
        let out = String(decoding: stdoutData, as: UTF8.self)
        let err = String(decoding: stderrData, as: UTF8.self)
        lock.unlock()
        return (out, err)
    }
}

/// Box holding a reference to a running Process so Swift Task cancellation can terminate it safely.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var didCancel = false

    func set(_ process: Process) {
        lock.lock()
        self.process = process
        let shouldTerminate = didCancel
        lock.unlock()
        if shouldTerminate && process.isRunning {
            process.terminate()
        }
    }

    func cancel() {
        lock.lock()
        didCancel = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    var isCancelled: Bool {
        lock.lock()
        let val = didCancel
        lock.unlock()
        return val
    }
}

public final class LiveMoleRunner: MoleRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var customBinaryPath: String?

    public init(customBinaryPath: String? = nil) {
        self.customBinaryPath = customBinaryPath
    }

    public func setCustomBinaryPath(_ path: String?) {
        lock.lock()
        customBinaryPath = path
        lock.unlock()
    }

    public func binaryPath() -> String? {
        lock.lock()
        let preferred = customBinaryPath
        lock.unlock()
        return MoleBinaryLocator.locate(preferredPath: preferred)
    }

    public func run(
        arguments: [String],
        onOutput: (@Sendable (String) -> Void)?
    ) async throws -> MoleCommandResult {
        guard PathSafety.validateArguments(arguments) else {
            throw MoleRunnerError.blockedUnsafeArguments(arguments)
        }
        guard let executablePath = binaryPath() else {
            throw MoleRunnerError.binaryNotFound
        }

        let box = ProcessBox()
        let buffer = LockedOutputBuffer()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executablePath)
                process.arguments = arguments

                var env = ProcessInfo.processInfo.environment
                let currentPATH = env["PATH"] ?? ""
                env["PATH"] = MoleBinaryLocator.defaultSearchPATH + (currentPATH.isEmpty ? "" : ":\(currentPATH)")
                env["NO_COLOR"] = "1"
                env["TERM"] = "dumb"
                env["CLICOLOR"] = "0"
                process.environment = env

                // Non-interactive stdin so Mole never blocks waiting for TTY input.
                process.standardInput = FileHandle.nullDevice

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    buffer.appendStdout(data)
                    if let onOutput, let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty {
                        onOutput(ANSIStripper.clean(chunk))
                    }
                }

                stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    buffer.appendStderr(data)
                    if let onOutput, let chunk = String(data: data, encoding: .utf8), !chunk.isEmpty {
                        onOutput(ANSIStripper.clean(chunk))
                    }
                }

                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingOut.isEmpty {
                        buffer.appendStdout(remainingOut)
                    }
                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    if !remainingErr.isEmpty {
                        buffer.appendStderr(remainingErr)
                    }

                    let snap = buffer.snapshot()
                    if box.isCancelled {
                        continuation.resume(throwing: MoleRunnerError.cancelled)
                    } else {
                        continuation.resume(
                            returning: MoleCommandResult(
                                exitCode: proc.terminationStatus,
                                stdout: snap.stdout,
                                stderr: snap.stderr
                            )
                        )
                    }
                }

                box.set(process)
                do {
                    try process.run()
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: MoleRunnerError.launchFailed(error.localizedDescription))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
