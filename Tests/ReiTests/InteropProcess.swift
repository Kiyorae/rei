import Darwin
import Foundation

struct InteropProcessResult: Sendable {
    let status: Int32
    let standardOutput: String
    let standardError: String
}

func launchInteropProcess(_ process: Process) throws -> @Sendable () -> Void {
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    return {
        guard process.isRunning else { return }
        process.terminate()
        if exited.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 2)
        }
    }
}

func runInteropProcess(_ process: Process, timeout: Duration = .seconds(30)) async throws -> InteropProcessResult {
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let deadline = ContinuousClock.now + timeout
    while process.isRunning, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(50))
    }
    if process.isRunning {
        process.terminate()
        for _ in 0..<40 where process.isRunning {
            try await Task.sleep(for: .milliseconds(50))
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            for _ in 0..<40 where process.isRunning {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    let stdout = output.fileHandleForReading.readDataToEndOfFile()
    let stderr = errors.fileHandleForReading.readDataToEndOfFile()
    return InteropProcessResult(
        status: process.terminationStatus,
        standardOutput: String(decoding: stdout, as: UTF8.self),
        standardError: String(decoding: stderr, as: UTF8.self))
}
