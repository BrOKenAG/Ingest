import Foundation

struct ProcessResult {
    let stdout: String
    let stderr: String
    let code: Int32
}

private func readOutput(_ pipe: Pipe, onLine: ((String) -> Void)?) async -> String {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            var output = Data()
            var lineStart = 0
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                let offset = output.endIndex
                output.append(chunk)
                // A pipe read may contain several lines or split a UTF-8 sequence.
                if let onLine {
                    for end in offset..<output.endIndex where output[end] == 0x0A {
                        let trimCR = end > lineStart && output[end - 1] == 0x0D
                        onLine(String(decoding: output[lineStart..<(trimCR ? end - 1 : end)], as: UTF8.self))
                        lineStart = end + 1
                    }
                }
            }
            if lineStart < output.endIndex {
                onLine?(String(decoding: output[lineStart...], as: UTF8.self))
            }
            continuation.resume(returning: String(decoding: output, as: UTF8.self))
        }
    }
}

func runProcess(
    executable: URL, arguments: [String], currentDirectory: URL? = nil,
    input: String? = nil, outputFile: FileHandle? = nil, onLine: ((String) -> Void)? = nil
) async throws -> ProcessResult {
    try Task.checkCancellation()
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = currentDirectory
    let output = Pipe()
    let errors = Pipe()
    let stdin = Pipe()
    if let outputFile { process.standardOutput = outputFile }
    else { process.standardOutput = output }
    process.standardError = errors
    process.standardInput = input == nil ? FileHandle.nullDevice : stdin
    try process.run()
    return try await withTaskCancellationHandler {
        async let stdout = outputFile == nil ? readOutput(output, onLine: onLine) : ""
        async let stderr = readOutput(errors, onLine: onLine)
        if let input {
            try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try stdin.fileHandleForWriting.close()
        }
        let result = await ProcessResult(stdout: stdout, stderr: stderr, code: await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus)
            }
        })
        try Task.checkCancellation()
        return result
    } onCancel: {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        // Foundation starts the subprocess in its own process group on macOS.
        if getpgid(pid) == pid { killpg(pid, SIGTERM) }
        else { process.terminate() }
    }
}
