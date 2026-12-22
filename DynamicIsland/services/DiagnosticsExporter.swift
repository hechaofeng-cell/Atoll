import Foundation

enum DiagnosticsExporter {
    /// Called from a utility task. Send logs directly to disk so the child
    /// never blocks on a full pipe while its parent is waiting for exit.
    static func run(_ process: Process, output: URL? = nil) throws {
        var handle: FileHandle?
        if let output {
            try Data().write(to: output)
            handle = try FileHandle(forWritingTo: output)
        }
        defer { try? handle?.close() }
        process.standardOutput = handle ?? FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120, execute: timeout)
        defer { timeout.cancel() }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw NSError(domain: "Atoll.Diagnostics", code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(process.executableURL?.lastPathComponent ?? "Export") exited with status \(process.terminationStatus)"])
        }
    }

    static func export(to url: URL) throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        defer { try? FileManager.default.removeItem(at: tempDir) }
        let logsFile = tempDir.appendingPathComponent("app_logs.txt")
        let logProcess = Process()
        logProcess.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        logProcess.arguments = ["show", "--predicate", "subsystem == 'com.Ebullioscopic.Atoll' OR subsystem == 'com.Ebullioscopic.Atoll.dev'", "--info", "--debug", "--last", "2d"]

        try run(logProcess, output: logsFile)

        let diagDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/DiagnosticReports")
        let allFiles = (try? FileManager.default.contentsOfDirectory(at: diagDir, includingPropertiesForKeys: nil)) ?? []
        for file in allFiles where file.lastPathComponent.contains("Atoll") {
            try? FileManager.default.copyItem(at: file, to: tempDir.appendingPathComponent(file.lastPathComponent))
        }

        let sysDiagDir = URL(fileURLWithPath: "/Library/Logs/DiagnosticReports")
        let sysFiles = (try? FileManager.default.contentsOfDirectory(at: sysDiagDir, includingPropertiesForKeys: nil)) ?? []
        for file in sysFiles where file.lastPathComponent.contains("Atoll") {
            try? FileManager.default.copyItem(at: file, to: tempDir.appendingPathComponent(file.lastPathComponent))
        }

        let zipProcess = Process()
        zipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipProcess.currentDirectoryURL = tempDir
        let items = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        let archive = tempDir.appendingPathComponent("diagnostics.zip")
        zipProcess.arguments = ["-q", "-r", archive.path] + items
        try run(zipProcess)
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try data.write(to: url, options: .atomic)
    }
}
