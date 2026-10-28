import Foundation
import Darwin

@main
enum SubprocessInputWriterRegression {
    static func main() throws {
        if CommandLine.arguments.contains("--worker") {
            signal(SIGPIPE, SIG_DFL)
            try checkClosedPipe()
            try checkReaderExitsDuringWrite()
            try checkSuccessfulWrite()
            return
        }
        // An unprotected write would kill this worker with SIGPIPE, regardless
        // of the signal handling inherited by the test harness.
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        worker.arguments = ["--worker"]
        try worker.run()
        worker.waitUntilExit()
        try require(worker.terminationReason == .exit && worker.terminationStatus == 0,
                    "writer must survive with default SIGPIPE handling")
        print("PASS: closed pipe, reader exiting during a large write, complete payload and EOF")
    }

    static func checkClosedPipe() throws {
        let pipe = Pipe()
        try pipe.fileHandleForReading.close()
        try require(!SubprocessInputWriter.write(Data("script".utf8), to: pipe.fileHandleForWriting),
                    "closed reader must report failure")
    }

    static func checkReaderExitsDuringWrite() throws {
        let pipe = Pipe()
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/dd")
        reader.arguments = ["bs=1", "count=1"]
        reader.standardInput = pipe.fileHandleForReading
        reader.standardOutput = FileHandle.nullDevice
        reader.standardError = FileHandle.nullDevice
        try reader.run()
        try pipe.fileHandleForReading.close()
        let succeeded = SubprocessInputWriter.write(Data(repeating: 65, count: 1_048_576),
                                                    to: pipe.fileHandleForWriting)
        reader.waitUntilExit()
        try require(!succeeded, "reader exiting during a write must report failure")
    }

    static func checkSuccessfulWrite() throws {
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
        }
        let pipe = Pipe()
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/cat")
        reader.standardInput = pipe.fileHandleForReading
        reader.standardOutput = output
        reader.standardError = FileHandle.nullDevice
        try reader.run()
        try pipe.fileHandleForReading.close()
        let payload = Data(repeating: 66, count: 262_144)
        let succeeded = SubprocessInputWriter.write(payload, to: pipe.fileHandleForWriting)
        reader.waitUntilExit()
        try require(succeeded && reader.terminationStatus == 0, "reader must receive EOF")
        try require(try Data(contentsOf: outputURL) == payload, "full payload must reach reader")
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition {
            throw NSError(domain: "SubprocessInputWriterRegression", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
