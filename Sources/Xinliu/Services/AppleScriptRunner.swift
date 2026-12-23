import Foundation

enum AppleScriptError: LocalizedError {
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .executionFailed(let message):
            return message
        }
    }
}

/// Runs AppleScript inside our own app process (so macOS Automation TCC grants apply to 心流.app)
/// on a dedicated serial queue to keep the UI completely responsive.
final class AppleScriptRunner: @unchecked Sendable {
    static let shared = AppleScriptRunner()
    private let queue = DispatchQueue(label: "com.xinliu.applescript", qos: .userInitiated)

    private init() {}

    func run(_ source: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var errorDict: NSDictionary?
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(throwing: AppleScriptError.executionFailed("无法初始化 AppleScript"))
                    return
                }
                let result = script.executeAndReturnError(&errorDict)
                if let errorDict = errorDict {
                    let message = (errorDict[NSAppleScript.errorMessage] as? String)
                        ?? (errorDict[NSAppleScript.errorBriefMessage] as? String)
                        ?? "AppleScript 执行失败"
                    continuation.resume(throwing: AppleScriptError.executionFailed(message))
                } else {
                    continuation.resume(returning: result.stringValue ?? "")
                }
            }
        }
    }

    /// Escapes a Swift string for safe embedding inside an AppleScript double-quoted string literal.
    static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

/// Lightweight shell helper for read-only local process inspection (ps / lsof).
enum ShellInspector {
    static func run(executable: String, arguments: [String]) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments

                let outPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = Pipe()

                do {
                    try process.run()
                    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let output = String(data: data, encoding: .utf8) ?? ""
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(returning: "")
                }
            }
        }
    }

    /// Resolves the foreground command name and working directory for a given Terminal.app TTY (e.g. "/dev/ttys004").
    static func inspectTTY(_ ttyPath: String) async -> (cwd: String?, foregroundProcess: String?) {
        let shortTty = ttyPath.replacingOccurrences(of: "/dev/", with: "")
        guard !shortTty.isEmpty else { return (nil, nil) }

        let psOut = await run(executable: "/bin/ps", arguments: ["-t", shortTty, "-o", "pid=,comm="])
        let lines = psOut
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        var candidatePids: [(pid: String, comm: String)] = []
        for line in lines {
            let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard parts.count == 2 else { continue }
            let pid = String(parts[0])
            let comm = (String(parts[1]) as NSString).lastPathComponent
            if comm == "login" || comm == "-login" { continue }
            candidatePids.append((pid, comm))
        }

        // Prefer the deepest/latest process for foreground name, and inspect its cwd (fallback to shell cwd).
        let fgProcess = candidatePids.last?.comm.replacingOccurrences(of: "^-", with: "", options: .regularExpression)
        for item in candidatePids.reversed() {
            let lsofOut = await run(executable: "/usr/sbin/lsof", arguments: ["-a", "-p", item.pid, "-d", "cwd", "-Fn"])
            for line in lsofOut.split(separator: "\n") {
                if line.hasPrefix("n/") {
                    let path = String(line.dropFirst())
                    return (path, fgProcess)
                }
            }
        }
        return (nil, fgProcess)
    }
}
