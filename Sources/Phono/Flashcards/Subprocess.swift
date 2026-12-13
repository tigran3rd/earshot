import Foundation

/// Runs a command-line tool (whisper-cli, claude) and collects its output.
enum Subprocess {
    struct Result {
        let status: Int32
        let stdout: Data
        let stderr: String
        let timedOut: Bool
    }

    /// GUI apps don't get the shell's PATH, so look in the usual Homebrew and user locations.
    static func find(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.claude/local", "/usr/bin"] {
            let path = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(home)/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["HOME"] = home
        return env
    }

    static func run(_ executable: URL, _ arguments: [String], environment extra: [String: String] = [:],
                    directory: URL? = nil, input: Data? = nil, timeout: TimeInterval = 3600,
                    onErrorLine: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment.merging(extra) { _, new in new }
        if let directory { process.currentDirectoryURL = directory }

        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = input == nil ? FileHandle.nullDevice : inPipe

        let collector = Collector(onErrorLine: onErrorLine)
        outPipe.fileHandleForReading.readabilityHandler = { h in collector.addOut(h.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { h in collector.addErr(h.availableData) }

        return try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { p in
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                collector.addOut(outPipe.fileHandleForReading.readDataToEndOfFile())
                collector.addErr(errPipe.fileHandleForReading.readDataToEndOfFile())
                let (out, err, timedOut) = collector.finish()
                cont.resume(returning: Result(status: p.terminationStatus, stdout: out, stderr: err, timedOut: timedOut))
            }
            do {
                try process.run()
            } catch {
                cont.resume(throwing: error)
                return
            }
            if let input {
                DispatchQueue.global().async {
                    try? inPipe.fileHandleForWriting.write(contentsOf: input)
                    try? inPipe.fileHandleForWriting.close()
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    collector.markTimedOut()
                    process.terminate()
                }
            }
        }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private var pendingLine = Data()
        private var timedOut = false
        private let onErrorLine: (@Sendable (String) -> Void)?

        init(onErrorLine: (@Sendable (String) -> Void)?) { self.onErrorLine = onErrorLine }

        func addOut(_ d: Data) { lock.lock(); out.append(d); lock.unlock() }

        func addErr(_ d: Data) {
            guard !d.isEmpty else { return }
            lock.lock()
            err.append(d)
            pendingLine.append(d)
            var lines: [String] = []
            while let i = pendingLine.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                lines.append(String(decoding: pendingLine[pendingLine.startIndex..<i], as: UTF8.self))
                pendingLine.removeSubrange(pendingLine.startIndex...i)
            }
            lock.unlock()
            if let onErrorLine { lines.forEach(onErrorLine) }
        }

        func markTimedOut() { lock.lock(); timedOut = true; lock.unlock() }

        func finish() -> (Data, String, Bool) {
            lock.lock(); defer { lock.unlock() }
            return (out, String(decoding: err, as: UTF8.self), timedOut)
        }
    }
}
